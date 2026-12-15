import AVFoundation
import Accelerate

struct AudioFailure: LocalizedError, Sendable {
    var message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum AudioFiles {
    static var format: AVAudioFormat { AVAudioFormat(standardFormatWithSampleRate: StereoPCM.rate, channels: 2)! }
    static var canonicalSettings: [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: StereoPCM.rate, AVNumberOfChannelsKey: 2,
         AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false]
    }
    static let maximumDuration: Double = 1800
    static let maximumPadFrames: Int64 = 30 * 44_100

    static func buffer(_ pcm: StereoPCM) throws -> AVAudioPCMBuffer {
        guard pcm.count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count)),
              let channels = buffer.floatChannelData else { throw AudioFailure("The sample is empty.") }
        buffer.frameLength = buffer.frameCapacity
        pcm.left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: pcm.count) }
        pcm.right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress!, count: pcm.count) }
        return buffer
    }
    static func read(_ url: URL, region: FrameRegion? = nil) throws -> StereoPCM {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate == StereoPCM.rate, file.processingFormat.channelCount == 2 else {
            throw AudioFailure("Audio must first be converted to 44.1 kHz stereo.")
        }
        let range = (region ?? FrameRegion(start: 0, end: file.length)).clamped(to: file.length)
        guard range.count > 0, range.count <= Int64(StereoPCM.rate * maximumDuration) else { throw AudioFailure("Invalid audio region.") }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(range.count))!
        file.framePosition = range.start
        try file.read(into: buffer)
        guard let channels = buffer.floatChannelData else { throw AudioFailure("Cannot decode PCM audio.") }
        let count = Int(buffer.frameLength)
        return StereoPCM(left: Array(UnsafeBufferPointer(start: channels[0], count: count)),
                         right: Array(UnsafeBufferPointer(start: channels[1], count: count)))
    }
    static func settings(aac: Bool) -> [String: Any] {
        aac
        ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: StereoPCM.rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000]
        : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: StereoPCM.rate, AVNumberOfChannelsKey: 2,
           AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
    }
    static func write(_ pcm: StereoPCM, to url: URL, aac: Bool = false) throws {
        let file = try AVAudioFile(forWriting: url, settings: settings(aac: aac), commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer(pcm))
    }
    static func copyRegion(from input: URL, region: FrameRegion?, to output: URL, aac: Bool) throws {
        let source = try AVAudioFile(forReading: input)
        let range = (region ?? FrameRegion(start: 0, end: source.length)).clamped(to: source.length)
        guard range.count > 0 else { throw AudioFailure("Select a nonempty audio region.") }
        let destination = try AVAudioFile(forWriting: output, settings: settings(aac: aac), commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 8192)!
        source.framePosition = range.start
        while source.framePosition < range.end {
            try Task.checkCancellation()
            try source.read(into: buffer, frameCount: AVAudioFrameCount(min(8192, range.end - source.framePosition)))
            guard buffer.frameLength > 0 else { throw AudioFailure("The source ended before the selected region.") }
            try destination.write(from: buffer)
        }
    }

}

actor AudioImportService {
    func importFile(_ input: URL, directory: URL) throws -> (String, Int64) {
        let access = input.startAccessingSecurityScopedResource()
        defer { if access { input.stopAccessingSecurityScopedResource() } }
        let source = try AVAudioFile(forReading: input)
        guard source.length > 0, Double(source.length) / source.processingFormat.sampleRate <= AudioFiles.maximumDuration else {
            throw AudioFailure("Import a nonempty recording up to 30 minutes long.")
        }
        guard let converter = AVAudioConverter(from: source.processingFormat, to: AudioFiles.format) else {
            throw AudioFailure("This recording cannot be converted to stereo PCM.")
        }
        let name = "source-\(UUID().uuidString).wav"
        let output = directory.appendingPathComponent(name)
        do {
            let destination = try AVAudioFile(forWriting: output, settings: AudioFiles.canonicalSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
            var finished = false
            var writtenFrames: Int64 = 0
            let inputBuffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 8192)!
            let outputBuffer = AVAudioPCMBuffer(pcmFormat: AudioFiles.format, frameCapacity: 8192)!
            while !finished {
                try Task.checkCancellation()
                var failure: NSError?
                var readFailure: Error?
                let status = converter.convert(to: outputBuffer, error: &failure) { requested, state in
                    if source.framePosition >= source.length { state.pointee = .endOfStream; return nil }
                    do {
                        try source.read(into: inputBuffer, frameCount: min(requested, inputBuffer.frameCapacity))
                        state.pointee = .haveData
                        return inputBuffer
                    } catch { readFailure = error; state.pointee = .endOfStream; return nil }
                }
                if let readFailure { throw readFailure }
                if let failure { throw failure }
                if outputBuffer.frameLength > 0 {
                    try destination.write(from: outputBuffer)
                    writtenFrames += Int64(outputBuffer.frameLength)
                }
                if status == .endOfStream { finished = true }
                if status == .error { throw AudioFailure("PCM conversion failed.") }
            }
            return (name, writtenFrames)
        } catch { try? FileManager.default.removeItem(at: output); throw error }
    }
}

actor WaveformService {
    func peaks(url: URL) throws -> [Float] {
        let cache = url.appendingPathExtension("peaks.json")
        if let data = try? Data(contentsOf: cache), let peaks = try? JSONDecoder().decode([Float].self, from: data) { return peaks }
        let file = try AVAudioFile(forReading: url)
        let block = max(1, Int(ceil(Double(file.length) / 8192)))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(block))!
        var peaks: [Float] = []
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(block))
            var peak: Float = 0
            if let channels = buffer.floatChannelData, buffer.frameLength > 0 {
                for channel in 0..<Int(file.processingFormat.channelCount) {
                    var value: Float = 0
                    vDSP_maxmgv(channels[channel], 1, &value, vDSP_Length(buffer.frameLength))
                    peak = max(peak, value)
                }
            }
            peaks.append(peak)
        }
        try JSONEncoder().encode(peaks).write(to: cache, options: .atomic)
        return peaks
    }
}
