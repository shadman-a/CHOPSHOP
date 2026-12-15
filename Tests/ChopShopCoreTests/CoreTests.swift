import Testing
import Foundation
import AVFoundation
import SwiftData
@testable import ChopShopCore

@Test func framePartitionHasNoGapsOrRoundingLoss() {
    let region = FrameRegion(start: 29, end: 100032)
    let chops = region.chops()
    #expect(chops.count == 8)
    #expect(chops.first?.start == 29)
    #expect(chops.last?.end == 100032)
    #expect(chops.map(\.count).reduce(0, +) == region.count)
    for i in 1..<8 { #expect(chops[i - 1].end == chops[i].start) }
    #expect(FrameRegion(start: 0, end: 7).chops().isEmpty)
}
@Test func sequencerPlacesImpulseAtExactFrameAndWrapsTail() {
    var pad = Pad(name: "Impulse"); pad.volume = 1; pad.steps[15] = true
    var clip = StereoPCM.silence(30_000); clip.left[0] = 1; clip.right[20_000] = 1
    let mixed = AudioMath.mix(pads: [pad], clips: [clip], bpm: 123)
    let offset = AudioMath.stepFrame(15, bpm: 123)
    #expect(mixed.count == AudioMath.loopFrames(bpm: 123))
    #expect(mixed.left[offset] == 0.5)
    #expect(mixed.right[(offset + 20_000) % mixed.count] == 0.5)
    #expect(mixed.left.filter { $0 != 0 }.count == 1)
    pad.muted = true
    #expect(AudioMath.mix(pads: [pad], clips: [clip], bpm: 123).left.allSatisfy { $0 == 0 })
}
@Test func samplerPitchAndReverse() {
    let input = StereoPCM(left: (0..<1024).map { Float($0) / 1024 }, right: Array(repeating: 0.2, count: 1024))
    let pitched = AudioMath.process(input, pitch: 12, reversed: false)
    #expect(pitched.count == 512)
    let reversed = AudioMath.process(input, pitch: 0, reversed: true)
    #expect(abs(reversed.left[128] - input.left[895]) < 0.0001)
}
@Test func pcmConversionAndWaveform() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let sourceURL = directory.appendingPathComponent("mono.caf")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    do {
        let file = try AVAudioFile(forWriting: sourceURL, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        for i in 0..<48_000 { buffer.floatChannelData![0][i] = sin(Float(i) * 2 * .pi * 440 / 48_000) * 0.5 }
        try file.write(from: buffer)
    }
    let (name, frames) = try await AudioImportService().importFile(sourceURL, directory: directory)
    #expect(abs(frames - 44_100) < 8)
    let converted = try AudioFiles.read(directory.appendingPathComponent(name), region: FrameRegion(start: 100, end: 200))
    #expect(converted.count == 100)
    #expect(zip(converted.left, converted.right).allSatisfy { abs($0 - $1) < 0.00001 })
    let peaks = try await WaveformService().peaks(url: directory.appendingPathComponent(name))
    #expect(peaks.max()! > 0.45)
    #expect(try await WaveformService().peaks(url: directory.appendingPathComponent(name)) == peaks)
}
@Test @MainActor func projectPayloadPreservesEdits() throws {
    var project = Project(); project.bpm = 137
    project.pads[2].file = "source.wav"; project.pads[2].pitch = -7
    project.pads[2].steps[15] = true; project.selection = FrameRegion(start: 123, end: 8888)
    project.stems = ["vocals": "vocals.wav"]
    let container = try ModelContainer(for: ProjectRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    container.mainContext.insert(try ProjectRecord(project: project)); try container.mainContext.save()
    let record = try container.mainContext.fetch(FetchDescriptor<ProjectRecord>()).first!
    let restored = try JSONDecoder().decode(Project.self, from: record.payload)
    #expect(restored.pads == project.pads)
    #expect(restored.stems == project.stems)
    #expect(restored.selection == project.selection)
    #expect(restored.bpm == 137)
}

@Test func exportsUsePreparedPatternAndPadSettings() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var pcm = StereoPCM.silence(4410)
    for i in 0..<pcm.count { pcm.left[i] = sin(Float(i) * 0.07) * 0.4; pcm.right[i] = pcm.left[i] }
    try AudioFiles.write(pcm, to: directory.appendingPathComponent("source.wav"))
    var project = Project(); project.source = "source.wav"; project.sourceFrames = 4410
    project.pads[0].file = "source.wav"; project.pads[0].region = FrameRegion(start: 0, end: 4410)
    project.pads[0].pitch = 12; project.pads[0].reversed = true; project.pads[0].volume = 0.3
    project.pads[0].steps[0] = true; project.pads[0].steps[7] = true; project.bpm = 97
    let renderer = AudioRenderService()
    let prepared = try await renderer.prepare(project: project, directory: directory)
    #expect(prepared.clips[0]?.count == 2205)
    let output = try await renderer.export(project: project, directory: directory, kind: "Pattern", pad: 0, repetitions: 3, aac: false)
    defer { try? FileManager.default.removeItem(at: output) }
    let file = try AVAudioFile(forReading: output)
    #expect(file.length == Int64(AudioMath.loopFrames(bpm: 97) * 3))
    let actual = try AudioFiles.read(output)
    let expected = prepared.pattern.left
    #expect((0..<expected.count).allSatisfy { abs(actual.left[$0] - expected[$0]) < 0.000001 })
    let padURL = try await renderer.export(project: project, directory: directory, kind: "Pad", pad: 0, repetitions: 1, aac: true)
    defer { try? FileManager.default.removeItem(at: padURL) }
    let compressed = try AVAudioFile(forReading: padURL)
    #expect(compressed.length > 0)
    #expect(compressed.processingFormat.channelCount == 2)
}

@Test @MainActor func projectReopensFromDiskWithPlayablePadFile() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("projects.store")
    var project = Project(); project.title = "Reopen test"; project.source = "source.wav"; project.sourceFrames = 4410
    project.pads[4].file = "source.wav"; project.pads[4].region = FrameRegion(start: 31, end: 4301)
    project.pads[4].steps[11] = true; project.pads[4].pitch = -3; project.pads[4].reversed = true
    var pcm = StereoPCM.silence(4410)
    for i in 0..<4410 { pcm.left[i] = sin(Float(i) / 10) * 0.3; pcm.right[i] = pcm.left[i] }
    try AudioFiles.write(pcm, to: directory.appendingPathComponent("source.wav"))
    do {
        let container = try ModelContainer(for: ProjectRecord.self, configurations: ModelConfiguration(url: database))
        container.mainContext.insert(try ProjectRecord(project: project)); try container.mainContext.save()
    }
    let reopened = try ModelContainer(for: ProjectRecord.self, configurations: ModelConfiguration(url: database))
    let record = try reopened.mainContext.fetch(FetchDescriptor<ProjectRecord>()).first!
    let restored = try JSONDecoder().decode(Project.self, from: record.payload)
    let audio = try await AudioRenderService().prepare(project: restored, directory: directory)
    #expect(restored.title == "Reopen test")
    #expect(restored.pads == project.pads)
    #expect(audio.clips[4]!.count > 0)
    #expect(audio.pattern.left.contains { abs($0) > 0.001 })
}

@Test func streamedRegionExportPreservesBoundaries() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var pcm = StereoPCM.silence(44_100)
    for i in 0..<pcm.count { pcm.left[i] = Float(i) / 100_000; pcm.right[i] = -pcm.left[i] }
    let source = directory.appendingPathComponent("source.wav")
    let output = directory.appendingPathComponent("trim.wav")
    try AudioFiles.write(pcm, to: source)
    let region = FrameRegion(start: 2001, end: 34_567)
    try AudioFiles.copyRegion(from: source, region: region, to: output, aac: false)
    let actual = try AudioFiles.read(output)
    #expect(actual.count == Int(region.count))
    for i in [0, 8191, 8192, 16384, actual.count - 1] {
        #expect(abs(actual.left[i] - pcm.left[i + 2001]) < 0.000001)
        #expect(abs(actual.right[i] - pcm.right[i + 2001]) < 0.000001)
    }
}
