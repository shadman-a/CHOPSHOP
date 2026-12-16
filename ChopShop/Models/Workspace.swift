import SwiftUI
import SwiftData
import UIKit
import AVFoundation
@preconcurrency import BackgroundTasks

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
    private var backgroundJobID: String?
    private var backgroundTask: BGContinuedProcessingTask?
    private var backgroundExpired = false
    private var jobToken: UUID?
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
        if phase != .active { persist() }
        if phase == .background, splitting, backgroundTask == nil, backgroundJobID == nil {
            operation?.cancel()
            status = "iOS couldn’t run this split in the background. Tap Separate stems to retry."
        }
        UIApplication.shared.isIdleTimerDisabled = (splitting || downloading) && phase == .active && backgroundJobID == nil
    }

    /// Register the unique request in response to a tap. iOS supplies the Live Activity
    /// and the time allowance; a Live Activity by itself cannot keep work running.
    private func beginJob(title: String, subtitle: String,
                          work: @escaping @MainActor @Sendable (Bool, UUID) async throws -> Void) {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.shadmanahmed.ChopShop"
        let token = UUID()
        let id = "\(bundleID).job.\(token.uuidString)"
        jobToken = token
        backgroundExpired = false
        backgroundJobID = id
        let scheduler = BGTaskScheduler.shared
        let registered = scheduler.register(forTaskWithIdentifier: id, using: .main) { @Sendable [weak self] task in
            // The handler is delivered on the main queue declared above.
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask, self.backgroundJobID == id else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.backgroundTask = task
                task.progress.totalUnitCount = 100
                task.expirationHandler = { @Sendable [weak self] in
                    Task { @MainActor in
                        guard let self, self.backgroundJobID == id else { return }
                        self.backgroundExpired = true
                        self.operation?.cancel()
                    }
                }
                self.runJob(work, continuous: true, token: token)
            }
        }
        if registered {
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
            // Don't let the job queue invisibly behind another app's work.
            request.strategy = .fail
            do {
                try scheduler.submit(request)
                return
            } catch {
                // A simulator, a constrained phone, or a disabled background facility
                // should still be able to use the original foreground path.
            }
        }
        backgroundJobID = nil
        status = "Background time unavailable. Keep CHOPSHOP open for this job."
        UIApplication.shared.isIdleTimerDisabled = true
        runJob(work, continuous: false, token: token)
    }

    private func runJob(_ work: @escaping @MainActor @Sendable (Bool, UUID) async throws -> Void, continuous: Bool, token: UUID) {
        operation = Task(priority: .utility) {
            var success = false
            defer {
                if let task = backgroundTask {
                    task.expirationHandler = nil
                    if success { task.progress.completedUnitCount = 100 }
                    task.setTaskCompleted(success: success)
                }
                backgroundTask = nil; backgroundJobID = nil; jobToken = nil
                busy = nil; progress = nil; splitting = false; downloading = false; operation = nil
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do {
                try Task.checkCancellation()
                try await work(continuous, token)
                success = true
            } catch {
                if backgroundExpired {
                    status = "iOS stopped the background job. Start it again to retry."
                } else if !Task.isCancelled {
                    fail(error)
                }
            }
        }
    }

    private func updateJob(_ token: UUID, stage: String? = nil, fraction: Double? = nil, range: ClosedRange<Int64>? = nil) {
        guard jobToken == token, !Task.isCancelled else { return }
        if let stage {
            busy = stage
            if let task = backgroundTask, task.subtitle != stage {
                task.updateTitle(task.title, subtitle: stage)
            }
        }
        if let range {
            progress = fraction
            if let fraction, fraction.isFinite, let task = backgroundTask {
                let unit = range.lowerBound + Int64(Double(range.upperBound - range.lowerBound) * min(1, max(0, fraction)))
                task.progress.completedUnitCount = max(task.progress.completedUnitCount, unit)
            }
        }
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
    func cancel() {
        if let id = backgroundJobID, backgroundTask == nil {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
            backgroundJobID = nil; jobToken = nil; busy = nil; progress = nil; splitting = false; downloading = false
        } else {
            operation?.cancel()
        }
        status = "Canceled"
    }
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
        downloading = true
        let videoID = video.id, title = video.title
        beginJob(title: "Downloading audio", subtitle: "Connecting to YouTube") { _, token in
            let url = try await self.youtubeImporter.download(videoID: videoID, status: { stage in
                await self.updateJob(token, stage: stage)
            }) { fraction in
                await self.updateJob(token, fraction: fraction, range: 0...92)
            }
            defer { try? FileManager.default.removeItem(at: url) }
            try Task.checkCancellation()
            self.updateJob(token, stage: "Adding track", fraction: nil, range: 92...99)
            try await self.performImport(url, title: title, sourceURL: "https://www.youtube.com/watch?v=\(videoID)")
        }
    }

    func splitStems() {
        guard busy == nil, let source = project.source else { return }
        guard let modelURL = Bundle.main.url(forResource: "htdemucs_fp32", withExtension: "mlmodelc") else {
            error = "The stem model is missing from this installation."; return
        }
        player.pause(); busy = "Loading stem model"; progress = nil
        splitting = true
        let url = directory.appendingPathComponent(source)
        beginJob(title: "Separating stems", subtitle: "Loading stem model") { continuous, token in
            do {
                // Core ML GPU work requires a distinct iOS entitlement in the background.
                // Use CPU for continuous jobs; preserve the existing GPU path for foreground fallback.
                let files = try await self.separator.separate(source: url, modelURL: modelURL,
                                                               allowGPU: !continuous) { fraction in
                    await self.updateJob(token, stage: "Separating stems", fraction: fraction, range: 0...96)
                }
                try Task.checkCancellation()
                self.updateJob(token, stage: "Preparing stem mixer")
                var updated = self.project
                updated.stems = files
                if updated.stemMix == nil { updated.stemMix = [:] }
                let tracks = try await self.renderer.trackFiles(project: updated, directory: self.directory)
                try Task.checkCancellation()
                updated.modified = Date()
                try self.store.save(updated)
                self.project = updated
                self.records = (try? self.store.projects()) ?? self.records
                self.player.load(tracks, project: updated)
                self.status = "Four stems ready"
                await self.separator.unload()
            } catch {
                await self.separator.unload()
                throw error
            }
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
