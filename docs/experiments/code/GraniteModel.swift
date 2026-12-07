import Accelerate
import CoreML
import Foundation

/// IBM Granite Speech 5.0 TurboCTC: a 16-block Conformer encoder with a CTC head, exported to
/// Core ML as one multifunction model (one function per fixed input window, shared weights).
/// Everything here is internal; the public surface is `ModelChoice.granite`.
enum GraniteAssets {
    static let folderName = "granite-speech-5.0-470m-turboctc-coreml"
    static let modelFile = "Granite.mlmodelc"
    static let configFile = "granite.json"
    static let filtersFile = "mel_filters.bin"
    static let vocabularyFile = "vocab.json"
    static let requiredFiles = [modelFile, configFile, filtersFile, vocabularyFile]

    struct Config: Decodable, Sendable {
        /// Encoder input windows in stacked feature frames (50 per second), ascending.
        let windows: [Int]
        let functionPrefix: String
        let subsampling: Int
        let blankID: Int
        let skipIDs: [Int]
        let computeUnits: String
        enum CodingKeys: String, CodingKey {
            case windows, subsampling
            case functionPrefix = "function_prefix", blankID = "blank_id", skipIDs = "skip_ids", computeUnits = "compute_units"
        }
    }
}

/// Granite's front end, matching `GraniteSpeech5FeatureExtractor`: an 80-band HTK mel power
/// spectrogram (512-point FFT, 400-sample periodic Hann window, 160-sample hop, centred with
/// reflection), log10 floored 8 below the utterance maximum and mapped by x / 4 + 1, deltas
/// over 3 frames, and pairs of consecutive frames stacked into 320-value encoder frames.
struct GraniteFrontEnd: Sendable {
    static let fftSize = 512, windowLength = 400, hop = 160, mels = 80, bins = 257
    static let featureSize = 4 * mels
    let filters: [Float] // [bins][mels], row-major
    let window: [Float]

    init(filters: [Float]) throws {
        guard filters.count == Self.bins * Self.mels else { throw ParakeetError.preparationFailed }
        self.filters = filters
        var window = [Float](repeating: 0, count: Self.fftSize)
        let left = (Self.fftSize - Self.windowLength) / 2
        for n in 0..<Self.windowLength {
            window[left + n] = 0.5 - 0.5 * cos(2 * Float.pi * Float(n) / Float(Self.windowLength))
        }
        self.window = window
    }

    /// Returns stacked features (frames x 320, row-major) and the encoder frame count.
    func features(_ input: [Float]) -> (values: [Float], frames: Int) {
        let melFrames = input.count / Self.hop
        guard melFrames > 0 else { return ([], 0) }
        let frames = 2 * ((melFrames + 1) / 2)
        var audio = input
        let needed = (frames - 1) * Self.hop + 1
        if audio.count < needed { audio += [Float](repeating: 0, count: needed - audio.count) }
        if audio.count < Self.fftSize / 2 + 1 { audio += [Float](repeating: 0, count: Self.fftSize / 2 + 1 - audio.count) }
        // torch.stft(center=True, pad_mode="reflect")
        let pad = Self.fftSize / 2, n = audio.count
        var padded = [Float](repeating: 0, count: n + 2 * pad)
        for i in 0..<pad { padded[i] = audio[pad - i] }
        padded.replaceSubrange(pad..<(pad + n), with: audio)
        for j in 0..<pad { padded[pad + n + j] = audio[n - 2 - j] }

        let power = powerSpectrum(padded, frames: frames)
        var mel = [Float](repeating: 0, count: frames * Self.mels)
        vDSP_mmul(power, 1, filters, 1, &mel, 1, vDSP_Length(frames), vDSP_Length(Self.mels), vDSP_Length(Self.bins))
        var peak = -Float.infinity
        for i in mel.indices {
            let value = log10(max(mel[i], 1e-10))
            mel[i] = value
            peak = max(peak, value)
        }
        let floor = peak - 8
        for i in mel.indices { mel[i] = max(mel[i], floor) / 4 + 1 }

        var out = [Float](repeating: 0, count: frames / 2 * Self.featureSize)
        for t in 0..<frames {
            let previous = max(t - 1, 0), next = min(t + 1, frames - 1)
            let base = (t / 2) * Self.featureSize + (t % 2) * 2 * Self.mels
            for m in 0..<Self.mels {
                out[base + m] = mel[t * Self.mels + m]
                out[base + Self.mels + m] = (mel[next * Self.mels + m] - mel[previous * Self.mels + m]) / 2
            }
        }
        return (out, frames / 2)
    }

    private func powerSpectrum(_ padded: [Float], frames: Int) -> [Float] {
        let half = Self.fftSize / 2
        guard let fft = vDSP.FFT(log2n: 9, radix: .radix2, ofType: DSPSplitComplex.self) else { return [] }
        var power = [Float](repeating: 0, count: frames * Self.bins)
        var segment = [Float](repeating: 0, count: Self.fftSize)
        var realIn = [Float](repeating: 0, count: half), imagIn = [Float](repeating: 0, count: half)
        var realOut = [Float](repeating: 0, count: half), imagOut = [Float](repeating: 0, count: half)
        for t in 0..<frames {
            let start = t * Self.hop
            padded.withUnsafeBufferPointer { source in
                vDSP.multiply(UnsafeBufferPointer(rebasing: source[start..<(start + Self.fftSize)]), window, result: &segment)
            }
            realIn.withUnsafeMutableBufferPointer { re in
                imagIn.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    segment.withUnsafeBytes { bytes in
                        vDSP_ctoz(bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                    }
                }
            }
            realIn.withUnsafeMutableBufferPointer { reIn in
                imagIn.withUnsafeMutableBufferPointer { imIn in
                    realOut.withUnsafeMutableBufferPointer { reOut in
                        imagOut.withUnsafeMutableBufferPointer { imOut in
                            let input = DSPSplitComplex(realp: reIn.baseAddress!, imagp: imIn.baseAddress!)
                            var output = DSPSplitComplex(realp: reOut.baseAddress!, imagp: imOut.baseAddress!)
                            fft.forward(input: input, output: &output)
                        }
                    }
                }
            }
            // vDSP's packed real FFT is scaled by 2: DC in realp[0], Nyquist in imagp[0].
            let row = t * Self.bins
            power[row] = (realOut[0] / 2) * (realOut[0] / 2)
            power[row + half] = (imagOut[0] / 2) * (imagOut[0] / 2)
            for k in 1..<half {
                let re = realOut[k] / 2, im = imagOut[k] / 2
                power[row + k] = re * re + im * im
            }
        }
        return power
    }
}

/// Greedy CTC over per-frame argmax ids: repeats collapse, blank and control tokens drop,
/// SentencePiece pieces join with byte fallback.
struct GraniteDecoder: Sendable {
    let pieces: [String]
    let blankID: Int
    let skip: Set<Int>

    func decode(_ frames: [(id: Int, probability: Float)], frameSeconds: Double) -> (text: String, words: [TimedWord]) {
        var emitted: [(id: Int, frame: Int, probability: Float)] = []
        var previous = -1
        for (index, frame) in frames.enumerated() {
            defer { previous = frame.id }
            guard frame.id != previous, frame.id != blankID, !skip.contains(frame.id), frame.id < pieces.count else { continue }
            emitted.append((frame.id, index, frame.probability))
        }
        var bytes: [UInt8] = []
        var timed: [(text: String, start: Double, end: Double, confidence: Float)] = []
        for token in emitted {
            let piece = pieces[token.id]
            let text: String
            var isByte = false
            if piece.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">"), let byte = UInt8(piece.dropFirst(3).dropLast(), radix: 16) {
                bytes.append(byte)
                text = String(decoding: [byte], as: UTF8.self)
                isByte = true
            } else {
                text = piece.replacingOccurrences(of: "\u{2581}", with: " ")
                bytes.append(contentsOf: Array(text.utf8))
            }
            timed.append((isByte ? text : piece, Double(token.frame) * frameSeconds, Double(token.frame + 1) * frameSeconds, token.probability))
        }
        var text = String(decoding: bytes, as: UTF8.self)
        if text.hasPrefix(" ") { text.removeFirst() }
        return (text, TimedWord.words(pieces: timed))
    }
}

/// Core ML models are not `Sendable`. The engine runs one job at a time and MLModel
/// prediction is thread-safe, so sharing the loaded windows is sound.
final class GraniteWindows: @unchecked Sendable {
    let all: [(frames: Int, model: MLModel)]
    init(_ all: [(frames: Int, model: MLModel)]) { self.all = all }
}

@available(macOS 15, *)
struct GraniteModel: SpeechModel {
    let id: String
    let frontEnd: GraniteFrontEnd
    let decoder: GraniteDecoder
    let encoders: GraniteWindows
    var windows: [(frames: Int, model: MLModel)] { encoders.all }
    let subsampling: Int
    static let frameSeconds = 0.08

    static func load(id: String, directory: URL) throws -> GraniteModel {
        let config = try JSONDecoder().decode(GraniteAssets.Config.self,
                                              from: Data(contentsOf: directory.appendingPathComponent(GraniteAssets.configFile)))
        let filterData = try Data(contentsOf: directory.appendingPathComponent(GraniteAssets.filtersFile))
        let filters = filterData.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self))) }
        }
        let pieces = try JSONDecoder().decode([String].self, from: Data(contentsOf: directory.appendingPathComponent(GraniteAssets.vocabularyFile)))
        let url = directory.appendingPathComponent(GraniteAssets.modelFile)
        let units: MLComputeUnits = switch config.computeUnits {
        case "cpuAndNeuralEngine": .cpuAndNeuralEngine
        case "all": .all
        case "cpuOnly": .cpuOnly
        default: .cpuAndGPU
        }
        guard !config.windows.isEmpty, config.windows == config.windows.sorted(), config.subsampling > 0,
              config.windows.allSatisfy({ $0 % config.subsampling == 0 }) else { throw ParakeetError.preparationFailed }
        let windows: [(frames: Int, model: MLModel)]
        if config.functionPrefix.isEmpty {
            // One function with enumerated input lengths: the weights load once.
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            let model = try MLModel(contentsOf: url, configuration: configuration)
            windows = config.windows.map { ($0, model) }
        } else {
            windows = try config.windows.map { frames -> (frames: Int, model: MLModel) in
                let configuration = MLModelConfiguration()
                configuration.computeUnits = units
                configuration.functionName = config.functionPrefix + String(frames)
                return (frames, try MLModel(contentsOf: url, configuration: configuration))
            }
        }
        return GraniteModel(id: id, frontEnd: try GraniteFrontEnd(filters: filters),
                            decoder: GraniteDecoder(pieces: pieces, blankID: config.blankID, skip: Set(config.skipIDs)),
                            encoders: GraniteWindows(windows), subsampling: config.subsampling)
    }

    func transcribe(_ samples: [Float]) async throws -> String { try await transcribeWithWords(samples).text }

    func transcribeWithWords(_ samples: [Float]) async throws -> (text: String, words: [TimedWord]?) {
        let features = frontEnd.features(samples)
        guard features.frames > 0 else { return ("", []) }
        let frames = try GraniteModel.plan(frames: features.frames, windows: windows.map(\.frames), subsampling: subsampling)
            .flatMap { span -> [(id: Int, probability: Float)] in
                try Task.checkCancellation()
                return try run(features.values, span: span)
            }
        let result = decoder.decode(frames, frameSeconds: Self.frameSeconds)
        return (result.text, result.words)
    }

    /// One encoder call: `input` frames from `start` padded into `window`; returns the output
    /// frames from `keepFrom` to `keepTo` (output-frame indices relative to the window).
    struct Span: Equatable { let start: Int, count: Int, window: Int, keepFrom: Int, keepTo: Int }

    /// Short audio uses the smallest window that fits. Longer audio uses the largest window with
    /// overlapping hops; each overlap is split at its middle so every output frame is kept once.
    static func plan(frames: Int, windows: [Int], subsampling: Int) throws -> [Span] {
        guard let largest = windows.last else { throw ParakeetError.inferenceFailed }
        if let window = windows.first(where: { $0 >= frames }) {
            return [Span(start: 0, count: frames, window: window, keepFrom: 0, keepTo: frames / subsampling)]
        }
        let overlap = largest / 7 / subsampling * subsampling
        let hop = largest - overlap
        var spans: [Span] = []
        var start = 0
        while true {
            let count = min(largest, frames - start)
            let last = start + count >= frames
            let keepFrom = start == 0 ? 0 : overlap / 2 / subsampling
            let keepTo = last ? count / subsampling : (largest - overlap / 2) / subsampling
            spans.append(Span(start: start, count: count, window: largest, keepFrom: keepFrom, keepTo: keepTo))
            if last { return spans }
            start += hop
        }
    }

    private func run(_ values: [Float], span: Span) throws -> [(id: Int, probability: Float)] {
        guard let model = windows.first(where: { $0.frames == span.window })?.model else { throw ParakeetError.inferenceFailed }
        let size = GraniteFrontEnd.featureSize
        let features = try MLMultiArray(shape: [1, NSNumber(value: span.window), NSNumber(value: size)], dataType: .float16)
        let mask = try MLMultiArray(shape: [1, NSNumber(value: span.window)], dataType: .int32)
        features.withUnsafeMutableBytes { raw, strides in
            let pointer = raw.bindMemory(to: Float16.self).baseAddress!
            for t in 0..<span.window {
                for k in 0..<size {
                    pointer[t * strides[1] + k * strides[2]] = t < span.count ? Float16(values[(span.start + t) * size + k]) : 0
                }
            }
        }
        mask.withUnsafeMutableBytes { raw, strides in
            let pointer = raw.bindMemory(to: Int32.self).baseAddress!
            for t in 0..<span.window { pointer[t * strides[1]] = t < span.count ? 1 : 0 }
        }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["feats": features, "mask": mask]))
        guard let logits = output.featureValue(for: "logits")?.multiArrayValue, logits.shape.count == 3 else {
            throw ParakeetError.inferenceFailed
        }
        let available = logits.shape[1].intValue, vocabulary = logits.shape[2].intValue
        let upper = min(span.keepTo, available)
        guard span.keepFrom < upper else { return [] }
        return logits.withUnsafeBytes { raw in
            let strides = logits.strides.map(\.intValue)
            let isHalf = logits.dataType == .float16
            let half = raw.bindMemory(to: Float16.self).baseAddress!
            let single = raw.bindMemory(to: Float.self).baseAddress!
            return (span.keepFrom..<upper).map { frame in
                var best = 0, bestValue = -Float.infinity
                var row = [Float](repeating: 0, count: vocabulary)
                for v in 0..<vocabulary {
                    let index = frame * strides[1] + v * strides[2]
                    let value = isHalf ? Float(half[index]) : single[index]
                    row[v] = value
                    if value > bestValue { bestValue = value; best = v }
                }
                var sum: Float = 0
                for value in row { sum += exp(value - bestValue) }
                return (best, 1 / sum)
            }
        }
    }
}
