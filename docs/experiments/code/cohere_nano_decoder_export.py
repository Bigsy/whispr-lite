"""Export Cohere Transcribe 2.0 Nano's decoder to Core ML.

Produces, from Cohere's Hugging Face weights:
  CrossKV_<p>.mlpackage   encoder output [1, T, 768] -> cross-attention keys/values [4, 8, T, 128]
                          (T enumerated: 63, 188, 438 encoder frames = 5, 15, 35 s windows)
  Prefill_<p>.mlpackage   6 prompt tokens in one call
  Step_<p>.mlpackage      one token per call, external self-attention cache [4, 4, 352, 128]
  StateStep_f16.mlpackage optional (--stateful): self cache and cross K/V kept in MLState
where <p> is f16 (exact on the Neural Engine and GPU) or f32 (needed for exact CPU output).

The encoder is not exported here; the FluidVoice 8-bit export's encoder pieces were used.
--check verifies the PyTorch reimplementation is token-identical to transformers' generate()
on the given WAV files (16 kHz mono) before converting.

Tested with Python 3.12, torch 2.15, transformers 5.27, coremltools 9.0 on macOS 26.
"""
import argparse
import os

import numpy as np
import soundfile as sf
import torch
import torch.nn as nn
from transformers import AutoProcessor, CohereAsrV2ForConditionalGeneration

parser = argparse.ArgumentParser()
parser.add_argument("--model-dir", required=True, help="local snapshot of CohereLabs/cohere-transcribe-2.0-nano")
parser.add_argument("--out", required=True)
parser.add_argument("--check", nargs="*", default=[], help="WAV files for the token-parity check")
parser.add_argument("--stateful", action="store_true")
parser.add_argument("--no-convert", action="store_true")
args = parser.parse_args()
os.makedirs(args.out, exist_ok=True)

S = 352  # self-attention cache slots
NEG = -1.0e4
PROMPT = [13764, 7, 4, 5, 221, 62]  # start, context, transcript, pnc, verbatim (222 = clean), en

model = CohereAsrV2ForConditionalGeneration.from_pretrained(args.model_dir, dtype=torch.float32).eval()
for prm in model.parameters():
    prm.requires_grad_(False)
dec = model.model.decoder
proj = model.model.multi_modal_projector.linear
lm = model.proj_out


def rms(x, w):
    # Scale by max|x| before squaring: residuals reach |x| ~ 900, past fp16's square range.
    s = x.abs().amax(-1, keepdim=True).clamp(min=1e-4)
    y = x / s
    return w * (y * torch.rsqrt((y * y).mean(-1, keepdim=True).clamp(min=1e-7)))


inv = dec.rotary_emb.inv_freq.float()
angles = torch.arange(S + 8).float()[:, None] * inv[None]
emb = torch.cat([angles, angles], -1)
COS, SIN = emb.cos(), emb.sin()  # gathered by position, never computed in fp16


def rot(x):
    return torch.cat([-x[..., 64:], x[..., :64]], -1)  # constant slice: shape-derived ints break tracing


class CrossKV(nn.Module):
    def forward(self, enc):
        h = proj(enc)[0]
        ks, vs = [], []
        for layer in dec.layers:
            a = layer.encoder_attn
            ks.append(rms(a.k_proj(h).view(-1, 8, 128), a.k_norm.weight).transpose(0, 1))
            vs.append(a.v_proj(h).view(-1, 8, 128).transpose(0, 1))
        return torch.stack(ks), torch.stack(vs)


class Step(nn.Module):
    def __init__(self, n):
        super().__init__()
        self.n = n
        self.register_buffer("cos", COS.clone())
        self.register_buffer("sin", SIN.clone())
        self.register_buffer("slots", torch.arange(S, dtype=torch.int32))
        self.register_buffer("causal", torch.triu(torch.full((n, n), NEG), 1))

    def forward(self, tokens, position, self_k, self_v, cross_k, cross_v, cross_mask):
        n = self.n
        x = torch.nn.functional.embedding(tokens, dec.embed_tokens.weight)[0]
        p = position + torch.arange(n, dtype=torch.int32)
        c = torch.index_select(self.cos, 0, p)[None]
        s = torch.index_select(self.sin, 0, p)[None]
        cache_mask = torch.where(self.slots[None, :] < position[:, None], 0.0, NEG).expand(n, S)
        mask = torch.cat([cache_mask, self.causal], -1)
        cbias = (1.0 - cross_mask) * NEG
        nks, nvs = [], []
        for i, layer in enumerate(dec.layers):
            a = layer.self_attn
            h = rms(x, layer.input_layernorm.weight)
            q = rms(a.q_proj(h).view(n, 8, 128), a.q_norm.weight).transpose(0, 1)
            k = rms(a.k_proj(h).view(n, 4, 128), a.k_norm.weight).transpose(0, 1)
            v = a.v_proj(h).view(n, 4, 128).transpose(0, 1)
            q = q * c + rot(q) * s
            k = k * c + rot(k) * s
            nks.append(k)
            nvs.append(v)
            kk = torch.cat([self_k[i], k], 1)[:, None].expand(4, 2, S + n, 128).reshape(8, S + n, 128)
            vv = torch.cat([self_v[i], v], 1)[:, None].expand(4, 2, S + n, 128).reshape(8, S + n, 128)
            w = torch.softmax(q @ kk.transpose(1, 2) * (128 ** -0.5) + mask, -1)
            x = x + a.o_proj((w @ vv).transpose(0, 1).reshape(n, 1024))
            ca = layer.encoder_attn
            h = rms(x, layer.post_attention_layernorm.weight)
            q = rms(ca.q_proj(h).view(n, 8, 128), ca.q_norm.weight).transpose(0, 1)
            w = torch.softmax(q @ cross_k[i].transpose(1, 2) * (128 ** -0.5) + cbias, -1)
            x = x + ca.o_proj((w @ cross_v[i]).transpose(0, 1).reshape(n, 1024))
            x = x + layer.mlp(rms(x, layer.final_layernorm.weight))
        return lm(rms(x[-1:], dec.norm.weight)), torch.stack(nks), torch.stack(nvs)


cross, pre, step = CrossKV().eval(), Step(6).eval(), Step(1).eval()


def greedy(enc, maxn=250):
    with torch.no_grad():
        ck, cv = cross(enc)
        cm = torch.ones(1, ck.shape[2])
        sk = torch.zeros(4, 4, S, 128)
        sv = torch.zeros_like(sk)
        lg, nk, nv = pre(torch.tensor([PROMPT], dtype=torch.int32), torch.tensor([0], dtype=torch.int32), sk, sv, ck, cv, cm)
        sk[:, :, :6], sv[:, :, :6] = nk, nv
        out, nxt, p = [], int(lg.argmax()), 6
        while nxt != 3 and len(out) < maxn:
            out.append(nxt)
            lg, nk, nv = step(torch.tensor([[nxt]], dtype=torch.int32), torch.tensor([p], dtype=torch.int32), sk, sv, ck, cv, cm)
            sk[:, :, p:p + 1], sv[:, :, p:p + 1] = nk, nv
            p += 1
            nxt = int(lg.argmax())
    return out


if args.check:
    proc = AutoProcessor.from_pretrained(args.model_dir)
    for wav in args.check:
        audio, sr = sf.read(wav, dtype="float32")
        inp = proc(audio=audio, sampling_rate=sr, return_tensors="pt")
        with torch.no_grad():
            enc = model.model.encoder(input_features=inp["input_features"], attention_mask=inp["attention_mask"]).last_hidden_state
            ref = model.generate(**inp, decoder_input_ids=torch.tensor([PROMPT]), max_new_tokens=250)
        ref = (ref.sequences if hasattr(ref, "sequences") else ref)[0].tolist()[6:]
        ref = [t for t in ref if t not in (2, 3)]
        print("token parity", os.path.basename(wav), greedy(enc) == ref)

if args.no_convert:
    raise SystemExit

import coremltools as ct


def convert(module, example, inputs, outputs, name, precision):
    with torch.no_grad():
        traced = torch.jit.trace(module, example)
    m = ct.convert(traced, inputs=inputs, outputs=outputs, minimum_deployment_target=ct.target.macOS15,
                   compute_precision=precision, convert_to="mlprogram")
    m.save(os.path.join(args.out, f"{name}.mlpackage"))
    print("saved", name)


for precision, tag, fd in [(ct.precision.FLOAT16, "f16", np.float16), (ct.precision.FLOAT32, "f32", np.float32)]:
    convert(cross, (torch.zeros(1, 438, 768),),
            [ct.TensorType("encoder_hidden", shape=ct.EnumeratedShapes([(1, n, 768) for n in (63, 188, 438)], default=(1, 438, 768)), dtype=fd)],
            [ct.TensorType("cross_keys", dtype=fd), ct.TensorType("cross_values", dtype=fd)], f"CrossKV_{tag}", precision)
    for n, module, name in [(6, pre, "Prefill"), (1, step, "Step")]:
        example = (torch.zeros(1, n, dtype=torch.int32), torch.zeros(1, dtype=torch.int32), torch.zeros(4, 4, S, 128),
                   torch.zeros(4, 4, S, 128), torch.zeros(4, 8, 438, 128), torch.zeros(4, 8, 438, 128), torch.ones(1, 438))
        inputs = [ct.TensorType("tokens", shape=(1, n), dtype=np.int32), ct.TensorType("position", shape=(1,), dtype=np.int32),
                  ct.TensorType("self_keys", shape=(4, 4, S, 128), dtype=fd), ct.TensorType("self_values", shape=(4, 4, S, 128), dtype=fd),
                  ct.TensorType("cross_keys", shape=(4, 8, 438, 128), dtype=fd), ct.TensorType("cross_values", shape=(4, 8, 438, 128), dtype=fd),
                  ct.TensorType("cross_mask", shape=(1, 438), dtype=np.float32)]
        outputs = [ct.TensorType("logits", dtype=np.float32), ct.TensorType("new_keys", dtype=fd), ct.TensorType("new_values", dtype=fd)]
        convert(module, example, inputs, outputs, f"{name}_{tag}", precision)

if args.stateful:
    class StateStep(nn.Module):
        """One token per call; caches live in MLState. Write cross K/V into the state once per
        clip with MLState.withMultiArray(for:), zero the self caches, then feed tokens."""

        def __init__(self):
            super().__init__()
            self.register_buffer("cos", COS[:S].clone())
            self.register_buffer("sin", SIN[:S].clone())
            self.register_buffer("slots", torch.arange(S, dtype=torch.int32))
            self.register_buffer("self_keys", torch.zeros(4, 4, S, 128, dtype=torch.float16))
            self.register_buffer("self_values", torch.zeros(4, 4, S, 128, dtype=torch.float16))
            self.register_buffer("cross_keys", torch.zeros(4, 8, 438, 128, dtype=torch.float16))
            self.register_buffer("cross_values", torch.zeros(4, 8, 438, 128, dtype=torch.float16))

        def forward(self, tokens, position, cross_mask):
            x = torch.nn.functional.embedding(tokens, dec.embed_tokens.weight)[0]
            c = torch.index_select(self.cos, 0, position)[None]
            s = torch.index_select(self.sin, 0, position)[None]
            onehot = (self.slots == position).float()[None, :, None]
            keep = 1.0 - onehot
            mask = torch.where(self.slots <= position, 0.0, NEG)[None, :]
            cbias = (1.0 - cross_mask) * NEG
            sk, sv = self.self_keys.float(), self.self_values.float()
            ck, cv = self.cross_keys.float(), self.cross_values.float()
            nks, nvs = [], []
            for i, layer in enumerate(dec.layers):
                a = layer.self_attn
                h = rms(x, layer.input_layernorm.weight)
                q = rms(a.q_proj(h).view(1, 8, 128), a.q_norm.weight).transpose(0, 1)
                k = rms(a.k_proj(h).view(1, 4, 128), a.k_norm.weight).transpose(0, 1)
                v = a.v_proj(h).view(1, 4, 128).transpose(0, 1)
                q = q * c + rot(q) * s
                k = k * c + rot(k) * s
                kk = sk[i] * keep + k * onehot
                vv = sv[i] * keep + v * onehot
                nks.append(kk)
                nvs.append(vv)
                k8 = kk[:, None].expand(4, 2, S, 128).reshape(8, S, 128)
                v8 = vv[:, None].expand(4, 2, S, 128).reshape(8, S, 128)
                w = torch.softmax(q @ k8.transpose(1, 2) * (128 ** -0.5) + mask, -1)
                x = x + a.o_proj((w @ v8).transpose(0, 1).reshape(1, 1024))
                ca = layer.encoder_attn
                h = rms(x, layer.post_attention_layernorm.weight)
                q = rms(ca.q_proj(h).view(1, 8, 128), ca.q_norm.weight).transpose(0, 1)
                w = torch.softmax(q @ ck[i].transpose(1, 2) * (128 ** -0.5) + cbias, -1)
                x = x + ca.o_proj((w @ cv[i]).transpose(0, 1).reshape(1, 1024))
                x = x + layer.mlp(rms(x, layer.final_layernorm.weight))
            self.self_keys[:] = torch.stack(nks).half()
            self.self_values[:] = torch.stack(nvs).half()
            return lm(rms(x, dec.norm.weight))

    with torch.no_grad():
        traced = torch.jit.trace(StateStep().eval(), (torch.zeros(1, 1, dtype=torch.int32), torch.zeros(1, dtype=torch.int32), torch.ones(1, 438)))
    state = lambda name, shape: ct.StateType(wrapped_type=ct.TensorType(shape=shape, dtype=np.float16), name=name)
    m = ct.convert(traced,
                   inputs=[ct.TensorType("tokens", shape=(1, 1), dtype=np.int32), ct.TensorType("position", shape=(1,), dtype=np.int32),
                           ct.TensorType("cross_mask", shape=(1, 438), dtype=np.float32)],
                   outputs=[ct.TensorType("logits", dtype=np.float32)],
                   states=[state("self_keys", (4, 4, S, 128)), state("self_values", (4, 4, S, 128)),
                           state("cross_keys", (4, 8, 438, 128)), state("cross_values", (4, 8, 438, 128))],
                   minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16, convert_to="mlprogram")
    m.save(os.path.join(args.out, "StateStep_f16.mlpackage"))
    print("saved StateStep_f16")
