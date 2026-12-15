import SwiftUI
import SwiftData
import UIKit
import AVFoundation

@MainActor @Observable final class Workspace {
    var project = Project()
    let store: ProjectStore
    let player = TrackPlayer()
    private let importer = AudioImportService()
    private let separator = StemSeparationService()
    private let waveform = WaveformService()
    private let renderer = AudioRenderService()
    let discovery = YouTubeDiscoveryService()
    let youtubeImporter = YouTubeAudioImportService()
    var peaks: [Float] = []
    var busy: String?
    var progress: Double?
    var error: String?
    var status = "Your music, pulled apart."
    private(set) var splitting = false
    private var downloading = false
    var records: [ProjectRecord] = []
    private var operation: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var downloadID: UUID?
    init() throws { store = try ProjectStore(); records = try store.projects() }
    var directory: URL { store.root.appendingPathComponent(project.id.uuidString) }
    func restoreMostRecent() async {
        guard let saved = records.compactMap({ try? JSONDecoder().decode(Project.self, from: $0.payload) }).first(where: { $0.source != nil }) else { return }
        do { try await load(saved); persist() } catch { fail(error) }
    }
    private func load(_ track: Project) async throws {
        let directory = store.root.appendingPathComponent(track.id.uuidString)
        let nextPeaks = try await waveform.peaks(url: directory.appendingPathComponent(track.source ?? ""))
        let files = try await renderer.trackFiles(project: track, directory: directory)
        try Task.checkCancellation()
        var restored = track
        restored.sourceFrames = files.first?.file.length ?? track.sourceFrames
        player.clear(); project = restored; peaks = nextPeaks
        player.load(files, project: restored); status = restored.stems.count == 4 ? "Four stems ready" : "Ready to play"
    }
    func fail(_ error: Error) {
        guard !(error is CancellationError), (error as NSError).code != NSURLErrorCancelled else { return }
        self.error = error.localizedDescription
        let ns = error as NSError
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        StemDiagnostics(directory: directory).record("error", fields: ["domain": ns.domain, "code": ns.code, "message": ns.localizedDescription])
    }
    func sceneChanged(_ phase: ScenePhase) {
        if phase != .active {
            persist()
            if splitting {
                operation?.cancel()
                status = "Split paused. Keep CHOPSHOP open and tap Separate stems to retry."
                StemDiagnostics(directory: directory).record("scene_inactive_cancel")
            }
        }
        UIApplication.shared.isIdleTimerDisabled = (splitting || downloading) && phase == .active
    }
    func persist() {
        guard project.source != nil else { return }
        do { project.modified = Date(); try store.save(project); records = try store.projects() } catch { fail(error) }
    }
    func changed() {
        player.rename(project.title)
        saveTask?.cancel()
        saveTask = Task { do { try await Task.sleep(for: .milliseconds(300)); persist() } catch { } }
    }
    func setEffects(pitch: Double? = nil, rate: Double? = nil) {
        if let pitch { project.pitchSemitones = pitch }
        if let rate { project.playbackRate = rate }
        player.setEffects(pitch: project.pitchSemitones ?? 0, rate: project.playbackRate ?? 1); changed()
    }
    func togglePlayback() { do { if player.isPlaying { player.pause() } else { try player.play() } } catch { fail(error) } }
    func seek(_ seconds: Double) { do { try player.seek(seconds) } catch { fail(error) } }
    func cancel() { operation?.cancel() }
    func importFile(_ url: URL) {
        guard busy == nil else { return }
        busy = "Adding track"
        operation = Task {
            defer { busy = nil; progress = nil }
            do { try await performImport(url, title: url.deletingPathExtension().lastPathComponent, sourceURL: nil) } catch { fail(error) }
        }
    }
    /// New imports commit as new tracks only after decoding succeeds; failed downloads never replace a song.
    private func performImport(_ url: URL, title: String, sourceURL: String?) async throws {
        var track = Project(); track.title = title; track.sourceURL = sourceURL
        let dir = try store.directory(track.id)
        do {
            let (name, frames) = try await importer.importFile(url, directory: dir)
            track.source = name; track.sourceFrames = frames; track.selection = FrameRegion(start: 0, end: frames)
            let newPeaks = try await waveform.peaks(url: dir.appendingPathComponent(name))
            let files = try await renderer.trackFiles(project: track, directory: dir)
            try Task.checkCancellation()
            persist(); track.modified = Date(); try store.save(track)
            player.clear(); project = track; peaks = newPeaks
            player.load(files, project: track); records = (try? store.projects()) ?? records; status = "Track added"
        } catch { try? FileManager.default.removeItem(at: dir); throw error }
    }
    func importYouTube(_ video: Video) {
        guard busy == nil else { return }
        busy = "Finding YouTube audio"
        let token = UUID(); downloadID = token
        downloading = true; UIApplication.shared.isIdleTimerDisabled = true
        operation = Task {
            defer {
                busy = nil; progress = nil; downloadID = nil; downloading = false
                UIApplication.shared.isIdleTimerDisabled = splitting
            }
            do {
                let url = try await youtubeImporter.download(videoID: video.id, status: { stage in
                    await MainActor.run { if self.downloadID == token { self.busy = stage } }
                }) { fraction in
                    await MainActor.run {
                        guard self.downloadID == token else { return }
                        self.progress = fraction
                    }
                }
                downloadID = nil
                defer { try? FileManager.default.removeItem(at: url) }
                try Task.checkCancellation(); busy = "Adding track"
                try await performImport(url, title: video.title, sourceURL: "https://www.youtube.com/watch?v=\(video.id)")
            } catch { fail(error) }
        }
    }
    func splitStems() {
        guard busy == nil, let source = project.source else { return }
        guard let modelURL = Bundle.main.url(forResource: "htdemucs_fp32", withExtension: "mlmodelc") else {
            error = "The stem model is missing from this installation."; return
        }
        player.pause(); busy = "Loading stem model"; progress = nil
        splitting = true; UIApplication.shared.isIdleTimerDisabled = true
        let url = directory.appendingPathComponent(source)
        operation = Task(priority: .utility) {
            defer { busy = nil; progress = nil; splitting = false; UIApplication.shared.isIdleTimerDisabled = false }
            do {
                let files = try await separator.separate(source: url, modelURL: modelURL) { fraction in
                    await MainActor.run { self.busy = "Separating stems"; self.progress = fraction }
                }
                try Task.checkCancellation(); project.stems = files
                if project.stemMix == nil { project.stemMix = [:] }
                persist(); await separator.unload()
                let tracks = try await renderer.trackFiles(project: project, directory: directory)
                player.load(tracks, project: project); status = "Four stems ready"
            } catch { await separator.unload(); if !Task.isCancelled { fail(error) } }
        }
    }
    func stemSetting(_ name: String) -> StemChannelSettings { project.stemMix?[name] ?? StemChannelSettings() }
    func setStemSetting(_ name: String, _ setting: StemChannelSettings) {
        if project.stemMix == nil { project.stemMix = [:] }
        project.stemMix?[name] = setting; player.setMix(project.stemMix); changed()
    }
    func open(_ record: ProjectRecord) {
        guard busy == nil else { return }
        busy = "Opening track"
        operation = Task {
            defer { busy = nil }
            do { persist(); let loaded = try JSONDecoder().decode(Project.self, from: record.payload); try await load(loaded); persist() } catch { fail(error) }
        }
    }
    func delete(_ record: ProjectRecord) {
        guard busy == nil else { return }
        do {
            let current = record.id == project.id
            if current { player.clear(); project = Project(); peaks = [] }
            try store.delete(record); records = try store.projects()
            if current { operation = Task { await restoreMostRecent() } }
        } catch { fail(error) }
    }
}

#if DEBUG && targetEnvironment(simulator)
extension Workspace {
    func installUIFixture() async {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("CHOPSHOP-UI-tone.wav")
            var pcm = StereoPCM.silence(2_646_000)
            let leftStep: Double = 2 * Double.pi * 220 / 44_100
            let rightStep: Double = 2 * Double.pi * 330 / 44_100
            for i in 0..<pcm.count {
                pcm.left[i] = Float(sin(Double(i) * leftStep)) * 0.2
                pcm.right[i] = Float(sin(Double(i) * rightStep)) * 0.2
            }
            try AudioFiles.write(pcm, to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            try await performImport(url, title: "After Hours · Playback Check", sourceURL: nil)
            for name in DemucsCore.sourceNames {
                let file = "fixture-\(name).wav"
                try FileManager.default.copyItem(at: directory.appendingPathComponent(project.source!), to: directory.appendingPathComponent(file))
                project.stems[name] = file
            }
            let tracks = try await renderer.trackFiles(project: project, directory: directory)
            for name in DemucsCore.sourceNames { project.stemMix = project.stemMix ?? [:]; project.stemMix?[name] = StemChannelSettings(volume: 0.2) }
            player.load(tracks, project: project)
            status = "Synthetic audio for UI verification"; persist()
        } catch { fail(error) }
    }
}
#endif
