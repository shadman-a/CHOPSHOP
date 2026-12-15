import Foundation
import Testing
import CoreML
import AVFoundation
@testable import ChopShopCore

private func floats(_ url: URL) throws -> [Float] {
    let data = try Data(contentsOf: url)
    return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}

@Test func demucsSpectralRoundtripMatchesReferenceConvention() {
    let n = StemDSP.segmentSamples
    let signal = (0..<n).map { i in Float(0.05 + sin(2 * Double.pi * 440 * Double(i) / 44100)) }
    let spectrum = StemDSP.stft(signal)
    #expect(abs(spectrum.re[100] - 1.6) < 0.002)
    let reconstructed = StemDSP.istft(re: spectrum.re, im: spectrum.im)
    #expect((4096..<(n-4096)).allSatisfy { abs(reconstructed[$0] - signal[$0]) < 0.0001 })
    let weights = OverlapAdd.triangleWeights(n)
    #expect(weights.count == n && weights.allSatisfy { $0 > 0 })
    #expect(OverlapAdd.stride() == 257985)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CHOPSHOP_STEM_GOLDEN"] != nil))
func actualCoreMLStemsMatchOriginalPyTorch() throws {
    let environment = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: environment["CHOPSHOP_STEM_GOLDEN"]!)
    let modelURL = URL(fileURLWithPath: environment["CHOPSHOP_STEM_MODEL"]!)
    let input = try floats(root.appendingPathComponent("input.f32"))
    let expectedSpec = try floats(root.appendingPathComponent("spec.f32"))
    let expected = try floats(root.appendingPathComponent("stems.f32"))
    let n = StemDSP.segmentSamples
    #expect(input.count == 2*n && expected.count == 8*n)
    let audio = StereoPCM(left: Array(input[0..<n]), right: Array(input[n..<(2*n)]))
    let planes = StemDSP.bins * StemDSP.frames
    var spectrum: [Float] = []
    for channel in [audio.left, audio.right] { let s = StemDSP.stft(channel); spectrum += s.re; spectrum += s.im }
    #expect(spectrum.count == 4*planes)
    let spectralError = zip(spectrum, expectedSpec).map { abs($0 - $1) }.max()!
    #expect(spectralError < 0.0001)
    print("STFT max error vs PyTorch:", spectralError)
    for units in [MLComputeUnits.cpuOnly, .cpuAndGPU] {
        try autoreleasepool {
            let start = Date()
            let core = try DemucsCore(url: modelURL, computeUnits: units)
            let outputs = try core.predict(audio)
            var scores: [Double] = []
            for s in 0..<4 {
                var energy = 0.0, error = 0.0
                for c in 0..<2 {
                    let actual = c == 0 ? outputs[s].left : outputs[s].right
                    for i in 0..<n {
                        let reference = Double(expected[(s*2+c)*n+i])
                        energy += reference*reference
                        let difference = Double(actual[i])-reference
                        error += difference*difference
                    }
                }
                let score = 10*log10(energy/max(1e-30,error)); scores.append(score)
                #expect(score > 50, "\(DemucsCore.sourceNames[s]) SDR against reference: \(score)")
            }
            print("Core ML \(units) SDR dB:",scores,"wall seconds:",Date().timeIntervalSince(start))
        }
    }
}

private actor StemProgressRecorder {
    var values: [Double] = []
    func append(_ value: Double) { values.append(value) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CHOPSHOP_STEM_GOLDEN"] != nil))
func realSeparationWritesAlignedStemsReusesCacheAndCancels() async throws {
    let env = ProcessInfo.processInfo.environment
    let golden = URL(fileURLWithPath: env["CHOPSHOP_STEM_GOLDEN"]!)
    let model = URL(fileURLWithPath: env["CHOPSHOP_STEM_MODEL"]!)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let n = StemDSP.segmentSamples, raw = try floats(golden.appendingPathComponent("input.f32"))
    let pcm = StereoPCM(left: Array(raw[0..<n]), right: Array(raw[n..<2*n]))
    let source = root.appendingPathComponent("source.wav")
    try AudioFiles.write(pcm, to: source)
    let recorder = StemProgressRecorder(), service = StemSeparationService()
    let result = try await service.separate(source: source, modelURL: model) { await recorder.append($0) }
    #expect(Set(result.keys) == Set(DemucsCore.sourceNames))
    var sourceData: [String: Data] = [:]
    for (name, path) in result {
        let url = root.appendingPathComponent(path)
        #expect(try AVAudioFile(forReading: url).length == Int64(n))
        sourceData[name] = try Data(contentsOf: url)
        let data = try AudioFiles.read(url)
        #expect(data.left.allSatisfy { $0.isFinite })
    }
    let cached = try await service.separate(source: source, modelURL: model) { _ in }
    #expect(cached == result)
    for (name, path) in cached { #expect(try Data(contentsOf: root.appendingPathComponent(path)) == sourceData[name]) }
    let progress = await recorder.values
    #expect(progress == [0, 0.5, 1])
    let uncachedSource = root.appendingPathComponent("canceled.wav")
    try FileManager.default.copyItem(at: source, to: uncachedSource)
    let task = Task { try await service.separate(source: uncachedSource, modelURL: model) { _ in } }
    task.cancel()
    do { _ = try await task.value; Issue.record("Canceled separation unexpectedly succeeded") }
    catch is CancellationError { }
    let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
    #expect(!remaining.contains { $0.hasPrefix(".split-") || $0.hasPrefix("stems-canceled-") })
    await service.unload()
}

@Test func existingProjectsDecodeWithoutStemMixerSettings() throws {
    let encoded = try JSONEncoder().encode(Project())
    var object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    object.removeValue(forKey: "stemMix")
    let restored = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(restored.stemMix == nil && restored.pads.count == 8)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CHOPSHOP_CRASH_INPUT"] != nil))
func reproduceReportedStemCrash() async throws {
    let env = ProcessInfo.processInfo.environment
    let input = URL(fileURLWithPath: env["CHOPSHOP_CRASH_INPUT"]!)
    let model = URL(fileURLWithPath: env["CHOPSHOP_STEM_MODEL"]!)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CHOPSHOP-long-check-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.wav")
    try FileManager.default.copyItem(at: input, to: source)
    let expected = try AVAudioFile(forReading: source).length
    let service = StemSeparationService()
    let result = try await service.separate(source: source, modelURL: model) { fraction in
        var info = rusage(); getrusage(RUSAGE_SELF, &info)
        print("LONG SPLIT \(fraction): max RSS MiB \(Double(info.ru_maxrss)/1048576)")
        fflush(nil)
    }
    #expect(result.count == 4)
    for path in result.values { #expect(try AVAudioFile(forReading: root.appendingPathComponent(path)).length == expected) }
    await service.unload()
}
