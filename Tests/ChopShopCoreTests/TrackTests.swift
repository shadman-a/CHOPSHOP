import Testing
import Foundation
import AVFoundation
@testable import ChopShopCore

@Test func trackSettingsReopenAndLegacySettingsRemainOptional() throws {
    var track = Project(); track.pitchSemitones = -5; track.playbackRate = 0.75
    let encoded = try JSONEncoder().encode(track)
    let restored = try JSONDecoder().decode(Project.self, from: encoded)
    #expect(restored.pitchSemitones == -5)
    #expect(restored.playbackRate == 0.75)
    var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    legacy.removeValue(forKey: "pitchSemitones"); legacy.removeValue(forKey: "playbackRate")
    let old = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(old.pitchSemitones == nil); #expect(old.playbackRate == nil)
}

@Test func independentPitchAndSpeedProduceExpectedAudio() throws {
    for (pitch, rate, frequency) in [(0.0, 0.5, 440.0), (0.0, 2.0, 440.0), (12.0, 1.0, 880.0), (-12.0, 1.5, 220.0)] {
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), effects = AVAudioUnitTimePitch()
        engine.attach(player); engine.attach(effects)
        engine.connect(player, to: effects, format: AudioFiles.format)
        engine.connect(effects, to: engine.mainMixerNode, format: AudioFiles.format)
        TrackEffects(pitch: pitch, rate: rate).apply(to: effects)
        try engine.enableManualRenderingMode(.offline, format: AudioFiles.format, maximumFrameCount: 1024)
        let input = try #require(AVAudioPCMBuffer(pcmFormat: AudioFiles.format, frameCapacity: 88_200))
        input.frameLength = input.frameCapacity
        for i in 0..<88_200 { for c in 0..<2 { input.floatChannelData![c][i] = Float(sin(Double(i) * 2 * .pi * 440 / 44_100)) * 0.25 } }
        player.scheduleBuffer(input); try engine.start(); player.play()
        defer { engine.stop() }
        let output = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 1024))
        var samples: [Float] = []
        for _ in 0..<260 {
            let status = try engine.renderOffline(1024, to: output)
            if status == .success { samples.append(contentsOf: UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))) }
        }
        let window = Array(samples[22_050..<35_280])
        let crossings = zip(window, window.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        let actualFrequency = Double(crossings) / (Double(window.count) / 44_100)
        #expect(abs(actualFrequency - frequency) < 12)
        // Detect the end of audible output, allowing the time pitch unit's analysis tail.
        let lastActive = samples.lastIndex(where: { abs($0) > 0.02 }) ?? 0
        let audibleDuration = Double(lastActive) / 44_100
        #expect(abs(audibleDuration - 2 / rate) < 0.2)
    }
}

@Test func importsCountWrittenFramesAndRecoverOldBufferedLength() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = directory.appendingPathComponent("input.wav")
    try AudioFiles.write(StereoPCM(left: Array(repeating: 0.2, count: 200_003), right: Array(repeating: -0.2, count: 200_003)), to: input)
    let (name, frames) = try await AudioImportService().importFile(input, directory: directory)
    let actual = try AVAudioFile(forReading: directory.appendingPathComponent(name))
    #expect(frames == actual.length)
    var track = Project(); track.source = name; track.sourceFrames = frames - 4096
    for stem in DemucsCore.sourceNames { track.stems[stem] = name }
    let files = try await AudioRenderService().trackFiles(project: track, directory: directory)
    #expect(files.count == 5)
    #expect(files.allSatisfy { $0.file.length == frames })
}
