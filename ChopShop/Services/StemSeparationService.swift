import AVFoundation
import CoreML
import Foundation

actor StemSeparationService {
    static let modelVersion = "htdemucs-fp32-f46494c3-v1"
    private var model: DemucsCore?
    private var modelURL: URL?
    private var modelUsesGPU: Bool?
    struct Manifest: Codable {
        var version: String
        var frames: Int64
        var files: [String: String]
    }
    func separate(source: URL, modelURL: URL, allowGPU: Bool = true, progress: @Sendable (Double) async -> Void) async throws -> [String: String] {
        let log = StemDiagnostics(directory: source.deletingLastPathComponent())
        log.record("start", fields: ["model": Self.modelVersion])
        var completed = false
        defer { if !completed { log.record("interrupted", fields: ["canceled": Task.isCancelled]) } }
        let input = try AVAudioFile(forReading: source)
        guard input.length > 0, input.processingFormat.sampleRate == 44_100, input.processingFormat.channelCount == 2 else {
            throw AudioFailure("Import the source as 44.1 kHz stereo before splitting it.")
        }
        let folder = "stems-\(source.deletingPathExtension().lastPathComponent)-\(Self.modelVersion)"
        let parent = source.deletingLastPathComponent()
        let target = parent.appendingPathComponent(folder, isDirectory: true)
        let manifestURL = target.appendingPathComponent("complete.json")
        if let data = try? Data(contentsOf: manifestURL), let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
           manifest.version == Self.modelVersion, manifest.frames == input.length,
           manifest.files.count == 4, manifest.files.values.allSatisfy({ file in
               guard let wav = try? AVAudioFile(forReading: target.appendingPathComponent(file)) else { return false }
               return wav.length == input.length && wav.processingFormat.channelCount == 2 && wav.processingFormat.sampleRate == 44_100
           }) {
            log.record("cache_hit"); completed = true
            await progress(1)
            return manifest.files.mapValues { folder + "/" + $0 }
        }
        try Task.checkCancellation()
        if model == nil || self.modelURL != modelURL || modelUsesGPU != allowGPU {
            model = try DemucsCore(url: modelURL, computeUnits: allowGPU ? .cpuAndGPU : .cpuOnly)
            self.modelURL = modelURL
            modelUsesGPU = allowGPU
        }
        log.record("model_loaded")
        guard let model else { throw AudioFailure("Unable to load the stem model.") }
        let scratch = parent.appendingPathComponent(".split-\(UUID().uuidString)", isDirectory: true)
        // Only abandoned staging directories from earlier terminated runs live under this prefix.
        for item in try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) where item.lastPathComponent.hasPrefix(".split-") {
            try? FileManager.default.removeItem(at: item)
        }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let n = StemDSP.segmentSamples, step = OverlapAdd.stride()
        let total = Int(input.length), offsets = OverlapAdd.offsets(totalSamples: total)
        let weights = OverlapAdd.triangleWeights(n)
        // Fixed-size rolling buffers keep RAM independent of song duration.
        var rolling = (0..<4).map { _ in StereoPCM.silence(n) }
        var weightSum = [Float](repeating: 0, count: n)
        var cursor = 0
        var writers: [AVAudioFile] = []
        for name in DemucsCore.sourceNames {
            writers.append(try AVAudioFile(forWriting: scratch.appendingPathComponent(name + ".wav"), settings: AudioFiles.canonicalSettings, commonFormat: .pcmFormatFloat32, interleaved: false))
        }
        await progress(0)
        for (chunkIndex, offset) in offsets.enumerated() {
            try Task.checkCancellation()
            log.record("chunk_start", fields: ["chunk": chunkIndex + 1, "chunks": offsets.count])
            try autoreleasepool {
            let count = min(n, total - offset), trim = (n - count) / 2
            // Same centered short-chunk padding as Demucs TensorChunk.padded.
            let start = offset - trim, from = max(0, start), to = min(total, start + n)
            let available = try AudioFiles.read(source, region: FrameRegion(start: Int64(from), end: Int64(to)))
            var chunk = StereoPCM.silence(n)
            chunk.left.replaceSubrange((from - start)..<(to - start), with: available.left)
            chunk.right.replaceSubrange((from - start)..<(to - start), with: available.right)
            let separated = try model.predict(chunk)
            try Task.checkCancellation()
            for i in 0..<count {
                let slot = (cursor + i) % n
                weightSum[slot] += weights[i]
                for s in 0..<4 {
                    rolling[s].left[slot] += separated[s].left[trim + i] * weights[i]
                    rolling[s].right[slot] += separated[s].right[trim + i] * weights[i]
                }
            }
            let flush = min(step, total - offset)
            for s in 0..<4 {
                var block = StereoPCM.silence(flush)
                for i in 0..<flush {
                    let slot = (cursor + i) % n, divisor = max(Float.leastNormalMagnitude, weightSum[slot])
                    block.left[i] = rolling[s].left[slot] / divisor
                    block.right[i] = rolling[s].right[slot] / divisor
                    rolling[s].left[slot] = 0; rolling[s].right[slot] = 0
                }
                try writers[s].write(from: AudioFiles.buffer(block))
            }
            for i in 0..<flush { weightSum[(cursor + i) % n] = 0 }
            cursor = (cursor + flush) % n
            }
            log.record("chunk_finished", fields: ["chunk": chunkIndex + 1, "chunks": offsets.count])
            await progress(Double(chunkIndex + 1) / Double(offsets.count))
        }
        writers.removeAll() // Close headers before validating or marking completion.
        try Task.checkCancellation()
        let files = Dictionary(uniqueKeysWithValues: DemucsCore.sourceNames.map { ($0, $0 + ".wav") })
        for file in files.values {
            let result = try AVAudioFile(forReading: scratch.appendingPathComponent(file))
            guard result.length == input.length else { throw AudioFailure("Stem lengths failed alignment validation.") }
        }
        let manifest = Manifest(version: Self.modelVersion, frames: input.length, files: files)
        try JSONEncoder().encode(manifest).write(to: scratch.appendingPathComponent("complete.json"), options: .atomic)
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: scratch, to: target)
        completed = true; log.record("completed", fields: ["frames": input.length])
        return files.mapValues { folder + "/" + $0 }
    }
    func unload() { model = nil; modelURL = nil; modelUsesGPU = nil }
}
