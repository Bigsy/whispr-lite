"""Export IBM Granite Speech 5.0 470M TurboCTC (encoder + CTC head) to Core ML.

  --mode enumerated  one model accepting 512/1024/1536/2048 stacked frames (10.24 to 40.96 s);
                     the weights load once. Input lengths must be multiples of 512 frames.
  --mode windows     one model per fixed window (--windows, any lengths); shorter windows are
                     faster but each loaded model holds its own copy of the weights on the GPU.
  --quantize         none | int8 (per channel) | int4 (blocks of 32)
  --assets           also write mel_filters.bin ([257][80] float32), vocab.json (pieces by id)
                     and granite.json for the Swift front end and decoder.

Inputs: "feats" [1, T, 320] fp16 (80 log-mel + 80 deltas, two frames stacked, 50 per second)
and "mask" [1, T] int32. Output: "logits" [1, T / 4, 16384] (80 ms frames, blank id 0).

Hugging Face's implementation needs three patches to trace and convert: block attention without
shape-derived integers, reshape+mean instead of unfold, and float masks instead of boolean ones.
The script checks the patched graph against the original before converting.

Core ML only ran this model on the GPU: the Neural Engine compiler rejected every variant with
windows of 10 s or less, and the enumerated model. Tested with Python 3.12, torch 2.15,
torchaudio 2.11, transformers 5.27, coremltools 9.0 on macOS 26.
"""
import argparse
import json
import os

import numpy as np
import torch
import transformers.models.granite_speech5.modeling_granite_speech5 as gm
from transformers import AutoModelForCTC

parser = argparse.ArgumentParser()
parser.add_argument("--model-dir", required=True, help="local snapshot of ibm-granite/granite-speech-5.0-470m-turboctc")
parser.add_argument("--out", required=True)
parser.add_argument("--mode", choices=["enumerated", "windows"], default="enumerated")
parser.add_argument("--windows", type=int, nargs="*", default=[256, 768, 1792])
parser.add_argument("--quantize", choices=["none", "int8", "int4"], default="none")
parser.add_argument("--assets", action="store_true")
args = parser.parse_args()
os.makedirs(args.out, exist_ok=True)

model = AutoModelForCTC.from_pretrained(args.model_dir, dtype=torch.float32).eval()
for prm in model.parameters():
    prm.requires_grad_(False)
HIDDEN = model.config.encoder_config.hidden_size
Att = gm.GraniteSpeech5EncoderAttention
Sub = gm.GraniteSpeech5EncoderSubsamplingBlock
Conv = gm.GraniteSpeech5EncoderConvolutionModule
originals = (Att.forward, Sub.forward, Conv.forward)


def attention(self, hidden_states, position_embeddings, attention_mask=None, **kw):
    """Block attention over 128-frame blocks. With --mode windows each module carries its
    static input length in _L and pads to whole blocks; otherwise lengths must already be whole blocks."""
    C, H, hd = self.context_size, self.config.num_attention_heads, self.head_dim
    L = getattr(self, "_L", None)
    pad = (-L) % C if L is not None else 0
    hs = torch.nn.functional.pad(hidden_states, (0, 0, 0, pad)) if pad else hidden_states
    am = torch.nn.functional.pad(attention_mask, (0, pad), value=0.0) if pad and attention_mask is not None else attention_mask
    q = self.q_proj(hs).reshape(-1, C, H, hd).transpose(1, 2)
    k = self.k_proj(hs).reshape(-1, C, H, hd).transpose(1, 2)
    v = self.v_proj(hs).reshape(-1, C, H, hd).transpose(1, 2)
    rel = self.rel_pos_emb(position_embeddings) * self.scaling
    bias = (q.permute(2, 0, 1, 3).reshape(C, -1, hd) @ rel.transpose(1, 2)).reshape(C, -1, H, C).permute(1, 2, 0, 3)
    if am is not None:
        bias = bias + (1.0 - am.reshape(-1, C)[:, None, None, :]) * -1e4
    w = torch.softmax(q @ k.transpose(2, 3) * self.scaling + bias, -1)
    out = (w @ v).transpose(1, 2).reshape(1, -1, H * hd)
    return self.o_proj(out[:, :L] if L is not None else out), None


def subsampling(self, hidden_states, attention_mask=None, position_embeddings=None, **kw):
    hidden_states = hidden_states + 0.5 * self.feed_forward1(self.norm_feed_forward1(hidden_states))
    attn, _ = self.self_attn(hidden_states=self.norm_self_att(hidden_states), attention_mask=attention_mask,
                             position_embeddings=position_embeddings)
    hidden_states = hidden_states + attn
    conv = self.conv(self.norm_conv(hidden_states), attention_mask=attention_mask)
    hidden_states = hidden_states.reshape(1, -1, 2, HIDDEN).mean(2) + conv  # constant: shape-derived ints break conversion
    hidden_states = hidden_states + 0.5 * self.feed_forward2(self.norm_feed_forward2(hidden_states))
    return self.norm_out(hidden_states)


def convolution(self, hidden_states, attention_mask=None):
    hidden_states = torch.nn.functional.glu(self.pointwise_lin1(hidden_states), dim=-1)
    if attention_mask is not None:
        hidden_states = hidden_states * attention_mask[..., None]
    hidden_states = self.depthwise_conv(hidden_states.transpose(1, 2))
    return self.pointwise_lin2(torch.nn.functional.silu(self.norm(hidden_states)).transpose(1, 2))


class Wrapper(torch.nn.Module):
    def forward(self, feats, mask):
        enc = model.encoder
        m = mask.float()
        h = enc.input_linear(feats) * m[..., None]
        n = enc.config.num_hidden_layers
        for i, layer in enumerate(enc.layers):
            h = layer(h, attention_mask=m, position_embeddings=enc.attention_dists)
            if i in enc.config.subsample_layers:
                m = m.reshape(1, -1, 2).amin(2)
            if i + 1 == n // 2:  # self-conditioned CTC
                h = h + enc.out_mid(torch.softmax(enc.out(h), -1))
        return model.ctc_head(h)


def patch(on):
    Att.forward, Sub.forward, Conv.forward = (attention, subsampling, convolution) if on else originals


def set_static_lengths(T):
    seen = []
    hooks = [mod.register_forward_pre_hook(lambda mod, a, kw: seen.append((mod, (kw.get("hidden_states") if "hidden_states" in kw else a[0]).shape[1])), with_kwargs=True)
             for mod in model.modules() if isinstance(mod, Att)]
    patch(False)
    with torch.no_grad():
        model(input_features=torch.zeros(1, T, 320), attention_mask=torch.ones(1, T, dtype=torch.int32))
    for h in hooks:
        h.remove()
    for mod, L in seen:
        mod._L = int(L)


def clear_static_lengths():
    for mod in model.modules():
        if isinstance(mod, Att) and hasattr(mod, "_L"):
            del mod._L


def check(T):
    with torch.no_grad():
        f = torch.randn(1, T, 320)
        m = torch.ones(1, T, dtype=torch.int32)
        valid = T * 3 // 5
        m[:, valid:] = 0
        patch(False)
        ref = model(input_features=f, attention_mask=m).logits
        patch(True)
        got = Wrapper()(f, m)
    diff = float((ref - got)[:, : valid // 4].abs().max())
    print(f"patched graph max difference at T={T}: {diff:.2e}")
    assert diff < 1e-3


import coremltools as ct
import coremltools.optimize.coreml as cto


def compress(m):
    if args.quantize == "int8":
        cfg = cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel")
    elif args.quantize == "int4":
        cfg = cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int4", granularity="per_block", block_size=32)
    else:
        return m
    return cto.linear_quantize_weights(m, cto.OptimizationConfig(global_config=cfg))


suffix = "" if args.quantize == "none" else "_" + args.quantize
if args.mode == "enumerated":
    clear_static_lengths()
    patch(True)
    check(1024)
    with torch.no_grad():
        traced = torch.jit.trace(Wrapper(), (torch.zeros(1, 512, 320), torch.ones(1, 512, dtype=torch.int32)))
    lengths = [512, 1024, 1536, 2048]
    inputs = [ct.TensorType("feats", shape=ct.EnumeratedShapes([(1, t, 320) for t in lengths], default=(1, 512, 320)), dtype=np.float16),
              ct.TensorType("mask", shape=ct.EnumeratedShapes([(1, t) for t in lengths], default=(1, 512)), dtype=np.int32)]
    m = ct.convert(traced, inputs=inputs, outputs=[ct.TensorType("logits", dtype=np.float16)],
                   minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16, convert_to="mlprogram")
    compress(m).save(os.path.join(args.out, f"Granite{suffix}.mlpackage"))
    config_windows, prefix = lengths, ""
else:
    for T in args.windows:
        set_static_lengths(T)
        patch(True)
        check(T)
        with torch.no_grad():
            traced = torch.jit.trace(Wrapper(), (torch.zeros(1, T, 320), torch.ones(1, T, dtype=torch.int32)))
        m = ct.convert(traced, inputs=[ct.TensorType("feats", shape=(1, T, 320), dtype=np.float16), ct.TensorType("mask", shape=(1, T), dtype=np.int32)],
                       outputs=[ct.TensorType("logits", dtype=np.float16)], minimum_deployment_target=ct.target.macOS15,
                       compute_precision=ct.precision.FLOAT16, convert_to="mlprogram")
        compress(m).save(os.path.join(args.out, f"Granite_{T}{suffix}.mlpackage"))
    config_windows, prefix = sorted(args.windows), "w"
print("saved model(s)")

if args.assets:
    import torchaudio

    fb = torchaudio.functional.melscale_fbanks(257, 0.0, 8000.0, 80, 16000, norm=None, mel_scale="htk")
    fb.numpy().astype("<f4").tofile(os.path.join(args.out, "mel_filters.bin"))
    tok = json.load(open(os.path.join(args.model_dir, "tokenizer.json")))
    vocab = tok["model"]["vocab"]
    pieces = [""] * (max(vocab.values()) + 1)
    for piece, i in vocab.items():
        pieces[i] = piece
    for t in tok["added_tokens"]:
        pieces[t["id"]] = t["content"]
    json.dump(pieces, open(os.path.join(args.out, "vocab.json"), "w"), ensure_ascii=False)
    skip = sorted(t["id"] for t in tok["added_tokens"] if t.get("special") and t["id"] != 0)
    json.dump({"windows": config_windows, "function_prefix": prefix, "subsampling": 4, "blank_id": 0,
               "skip_ids": skip, "compute_units": "cpuAndGPU"}, open(os.path.join(args.out, "granite.json"), "w"), indent=1)
    print("saved assets")
