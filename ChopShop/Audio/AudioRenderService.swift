import AVFoundation
import Foundation

// Transferred once from the preparation actor; only the audio owner uses these handles afterwards.
struct PreparedPreview: @unchecked Sendable {
    let file: AVAudioFile
    let region: FrameRegion
    let loopBuffer: AVAudioPCMBuffer?
}

struct PreparedStemTrack: @unchecked Sendable {
    let name: String
    let file: AVAudioFile
}

struct PreparedAudio: Sendable {
    var clips: [StereoPCM?]
    var pattern: StereoPCM
}

actor AudioRenderService {
    func trackFiles(project: Project, directory: URL) throws -> [PreparedStemTrack] {
        guard let source = project.source else { return [] }
        let original = PreparedStemTrack(name: "source", file: try AVAudioFile(forReading: directory.appendingPathComponent(source)))
        var restored = project
        restored.sourceFrames = original.file.length
        return [original] + (restored.stems.count == 4 ? try stemTracks(project: restored, directory: directory) : [])
    }
    private struct ClipKey: Hashable {
        var path: String
        var start: Int64
        var end: Int64
        var pitch: Double
        var reversed: Bool
    }
    private var cache: [ClipKey: StereoPCM] = [:]
    func stemTracks(project: Project, directory: URL) throws -> [PreparedStemTrack] {
        try DemucsCore.sourceNames.map { name in
            guard let path = project.stems[name] else { throw AudioFailure("Split all four stems first.") }
            let file = try AVAudioFile(forReading: directory.appendingPathComponent(path))
            guard file.length == project.sourceFrames else { throw AudioFailure("The stem files are no longer aligned with the source.") }
            return PreparedStemTrack(name: name, file: file)
        }
    }
    func preview(url: URL, region: FrameRegion, loop: Bool) throws -> PreparedPreview {
        let file = try AVAudioFile(forReading: url)
        let range = region.clamped(to: file.length)
        guard range.count > 0 else { throw AudioFailure("Select a nonempty region.") }
        var buffer: AVAudioPCMBuffer?
        if loop {
            guard range.count <= AudioFiles.maximumPadFrames else { throw AudioFailure("Loop previews are limited to 30 seconds. Trim the selection first.") }
            let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(range.count))!
            file.framePosition = range.start
            try file.read(into: pcm)
            buffer = pcm
        }
        return PreparedPreview(file: file, region: range, loopBuffer: buffer)
    }
    func prepare(project: Project, directory: URL) throws -> PreparedAudio {
        var clips: [StereoPCM?] = []
        var nextCache: [ClipKey: StereoPCM] = [:]
        for pad in project.pads {
            try Task.checkCancellation()
            guard let file = pad.file, pad.region.count > 0 else { clips.append(nil); continue }
            guard pad.region.count <= AudioFiles.maximumPadFrames else { throw AudioFailure("Each pad can hold up to 30 seconds. Trim the region before assigning it.") }
            let url = directory.appendingPathComponent(file)
            let key = ClipKey(path: url.path, start: pad.region.start, end: pad.region.end, pitch: pad.pitch, reversed: pad.reversed)
            guard Double(pad.region.count) / pow(2, pad.pitch / 12) <= Double(AudioFiles.maximumPadFrames) else {
                throw AudioFailure("The pitched sample exceeds 30 seconds. Shorten its region or raise the pitch.")
            }
            let processed: StereoPCM
            if let existing = cache[key] { processed = existing }
            else {
                let pcm = try AudioFiles.read(url, region: pad.region)
                processed = AudioMath.process(pcm, pitch: pad.pitch, reversed: pad.reversed)
            }
            nextCache[key] = processed
            clips.append(processed)
        }
        cache = nextCache
        return PreparedAudio(clips: clips, pattern: AudioMath.mix(pads: project.pads, clips: clips, bpm: project.bpm))
    }
    func export(project: Project, directory: URL, kind: String, pad: Int, repetitions: Int, aac: Bool) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("CHOPSHOP-\(UUID().uuidString).\(aac ? "m4a" : "wav")")
        do {
            if kind == "Pattern" {
                let prepared = try prepare(project: project, directory: directory)
                let fileSettings = AudioFiles.settings(aac: aac)
                let output = try AVAudioFile(forWriting: url, settings: fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
                let buffer = try AudioFiles.buffer(prepared.pattern)
                for _ in 0..<max(1, min(16, repetitions)) { try Task.checkCancellation(); try output.write(from: buffer) }
            } else if kind == "Pad" {
                let selected = project.pads[pad]
                guard selected.region.count <= AudioFiles.maximumPadFrames, Double(selected.region.count) / pow(2, selected.pitch / 12) <= Double(AudioFiles.maximumPadFrames) else { throw AudioFailure("The processed pad exceeds 30 seconds.") }
                guard let name = selected.file else { throw AudioFailure("Assign audio to the selected pad first.") }
                var pcm = AudioMath.process(try AudioFiles.read(directory.appendingPathComponent(name), region: selected.region), pitch: selected.pitch, reversed: selected.reversed)
                for i in 0..<pcm.count { pcm.left[i] *= selected.volume; pcm.right[i] *= selected.volume }
                try AudioFiles.write(pcm, to: url, aac: aac)
            } else {
                guard let name = project.activeFile else { throw AudioFailure("Import audio first.") }
                try AudioFiles.copyRegion(from: directory.appendingPathComponent(name), region: kind == "Selection" ? project.selection : nil, to: url, aac: aac)
            }
            return url
        } catch { try? FileManager.default.removeItem(at: url); throw error }
    }
}
