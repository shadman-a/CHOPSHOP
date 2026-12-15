#if DEBUG
import Foundation
import CoreML
import AVFoundation
import Darwin

/// Opt-in physical-device check. Uses only explicitly transferred fixtures in Documents/StemCheck.
/// It never opens or changes the user's sessions.
actor StemDeviceCheck {
    func runLong() async {
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("StemCheck")
        let log = StemDiagnostics(directory: root)
        var report: [String: Any] = ["passed": false]
        do {
            guard let modelURL = Bundle.main.url(forResource: "htdemucs_fp32", withExtension: "mlmodelc") else { throw AudioFailure("Bundled model missing") }
            let source = root.appendingPathComponent("long-input.wav")
            let expected = try AVAudioFile(forReading: source).length
            let service = StemSeparationService(), start = Date()
            let files = try await service.separate(source: source, modelURL: modelURL) { fraction in
                log.record("long_check_progress", fields: ["progress": fraction])
            }
            var frames: [String: Int64] = [:]
            for (name, path) in files { frames[name] = try AVAudioFile(forReading: root.appendingPathComponent(path)).length }
            guard frames.count == 4, frames.values.allSatisfy({ $0 == expected }) else { throw AudioFailure("Long recording stems are misaligned") }
            report["frames"] = frames; report["seconds"] = Date().timeIntervalSince(start)
            report["sourceSeconds"] = Double(expected)/44100
            report["memoryAtCompletion"] = StemDiagnostics.memory
            await service.unload()
            report["passed"] = true
        } catch { report["error"] = error.localizedDescription }
        do {
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys]).write(to: root.appendingPathComponent("long-report.json"), options: .atomic)
        } catch { print("Long verification report error",error) }
    }
    func run() async {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let root = documents.appendingPathComponent("StemCheck", isDirectory: true)
        var report: [String: Any] = ["passed": false]
        do {
            guard let modelURL = Bundle.main.url(forResource: "htdemucs_fp32", withExtension: "mlmodelc") else { throw AudioFailure("Bundled model missing") }
            let source = root.appendingPathComponent("input.wav")
            let input = try AudioFiles.read(source)
            let data = try Data(contentsOf: root.appendingPathComponent("stems.f32"))
            let expected = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let n = StemDSP.segmentSamples
            guard input.count == n, expected.count == 8*n else { throw AudioFailure("Invalid verification fixture") }
            let numericalStart = Date()
            let scores: [Double] = try autoreleasepool {
                let model = try DemucsCore(url: modelURL, computeUnits: .cpuAndGPU)
                let stems = try model.predict(input)
                return (0..<4).map { s in
                    var energy = 0.0, error = 0.0
                    for c in 0..<2 {
                        let actual = c == 0 ? stems[s].left : stems[s].right
                        for i in 0..<n {
                            let ref = Double(expected[(s*2+c)*n+i]), diff = Double(actual[i])-ref
                            energy += ref*ref; error += diff*diff
                        }
                    }
                    return 10*log10(energy/max(1e-30,error))
                }
            }
            report["referenceSDRDecibels"] = scores
            report["referencePredictionSeconds"] = Date().timeIntervalSince(numericalStart)
            guard scores.allSatisfy({ $0 > 50 }) else { throw AudioFailure("Device output failed the PyTorch reference gate") }
            let separator = StemSeparationService()
            let pipelineStart = Date()
            let files = try await separator.separate(source: source, modelURL: modelURL) { progress in
                print("CHOPSHOP STEM CHECK progress \(progress)")
            }
            report["pipelineSeconds"] = Date().timeIntervalSince(pipelineStart)
            var lengths: [String: Int64] = [:]
            for (name, path) in files { lengths[name] = try AVAudioFile(forReading: root.appendingPathComponent(path)).length }
            guard lengths.count == 4, lengths.values.allSatisfy({ $0 == Int64(n) }) else { throw AudioFailure("Device stem alignment failed") }
            report["frames"] = lengths
            let cacheStart = Date()
            let cached = try await separator.separate(source: source, modelURL: modelURL) { _ in }
            report["cacheLookupSeconds"] = Date().timeIntervalSince(cacheStart)
            guard cached == files else { throw AudioFailure("Cache returned different stem files") }
            await separator.unload()
            let tracks = try DemucsCore.sourceNames.map { name in
                PreparedStemTrack(name: name, file: try AVAudioFile(forReading: root.appendingPathComponent(files[name]!)))
            }
            let graph = await MainActor.run { SamplerEngine() }
            let muted = Dictionary(uniqueKeysWithValues: DemucsCore.sourceNames.map { ($0, StemChannelSettings(volume: 0, muted: true, solo: false)) })
            try await graph.playStems(tracks, region: FrameRegion(start: 0, end: Int64(n)), settings: muted)
            try await Task.sleep(for: .milliseconds(350))
            let clocks = await graph.verificationStemFrames()
            await graph.stopAll()
            report["stemPlayerClockFrames"] = clocks
            guard clocks.count == 4, let minClock = clocks.min(), let maxClock = clocks.max(), minClock > 0, maxClock-minClock <= 1 else {
                throw AudioFailure("Four stem players failed the common-clock check")
            }
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            report["peakResidentMemoryMiB"] = Double(usage.ru_maxrss)/1_048_576
            report["computeUnits"] = "cpuAndGPU; Neural Engine excluded"
            report["passed"] = true
        } catch { report["error"] = error.localizedDescription }
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: root.appendingPathComponent("report.json"), options: .atomic)
            print("CHOPSHOP STEM CHECK", String(data: data, encoding: .utf8) ?? "")
        } catch { print("CHOPSHOP STEM CHECK report error:", error) }
    }
}
#endif
