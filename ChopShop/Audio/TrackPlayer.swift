import AVFoundation
import MediaPlayer
import Observation

/// Streams the original and four aligned stems from disk through one shared pitch/rate unit.
@MainActor @Observable final class TrackPlayer {
    private let engine = AVAudioEngine()
    private let mixer = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let nodes = (0..<5).map { _ in AVAudioPlayerNode() }
    private var files: [PreparedStemTrack] = []
    private var generation = 0
    private var startFrame: Int64 = 0
    private var pausedFrame: Int64 = 0
    private var observers: [NSObjectProtocol] = []
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var title = "CHOPSHOP"
    private var settings: [String: StemChannelSettings]?
    private(set) var isPlaying = false
    private(set) var duration: Double = 0
    private(set) var hasStems = false
    private(set) var loadedID: UUID?
    var usesStems = false { didSet { updateVolumes() } }
    private(set) var pitch: Double = 0
    private(set) var rate: Double = 1
    var position: Double {
        guard isPlaying, let node = nodes.first, let time = node.lastRenderTime,
              let player = node.playerTime(forNodeTime: time) else { return Double(pausedFrame) / StereoPCM.rate }
        return min(duration, Double(startFrame + max(0, player.sampleTime)) / StereoPCM.rate)
    }
    init() {
        engine.attach(mixer); engine.attach(timePitch)
        for node in nodes { engine.attach(node); engine.connect(node, to: mixer, format: AudioFiles.format) }
        engine.connect(mixer, to: timePitch, format: AudioFiles.format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: AudioFiles.format)
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if type == AVAudioSession.InterruptionType.began.rawValue { Task { @MainActor in self?.pause() } }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                Task { @MainActor in self?.pause() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.engine.isRunning else { return }
                self.pause()
            }
        })
        let commands = MPRemoteCommandCenter.shared()
        bind(commands.playCommand) { try? $0.play() }
        bind(commands.pauseCommand) { $0.pause() }
        bind(commands.togglePlayPauseCommand) { if $0.isPlaying { $0.pause() } else { try? $0.play() } }
        let seek = commands.changePlaybackPositionCommand
        let target = seek.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor in try? self?.seek(seconds) }; return .success
        }
        remoteTargets.append((seek, target))
    }
    private func bind(_ command: MPRemoteCommand, action: @MainActor @escaping (TrackPlayer) -> Void) {
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor in if let self { action(self) } }; return .success
        }
        remoteTargets.append((command, target))
    }
    func load(_ tracks: [PreparedStemTrack], project: Project) {
        clear()
        files = tracks; loadedID = project.id; title = project.title
        duration = Double(tracks.first?.file.length ?? 0) / StereoPCM.rate
        hasStems = tracks.count == 5; usesStems = hasStems
        settings = project.stemMix
        setEffects(pitch: project.pitchSemitones ?? 0, rate: project.playbackRate ?? 1)
        updateVolumes()
    }
    func setEffects(pitch: Double, rate: Double) {
        let effects = TrackEffects(pitch: pitch, rate: rate)
        self.pitch = effects.pitch; self.rate = effects.rate
        effects.apply(to: timePitch)
        publish()
    }
    func setMix(_ settings: [String: StemChannelSettings]?) { self.settings = settings; updateVolumes() }
    private func updateVolumes() {
        nodes[0].volume = usesStems && hasStems ? 0 : 0.85
        let solo = settings?.values.contains(where: \.solo) ?? false
        for i in 1..<5 {
            let setting = settings?[DemucsCore.sourceNames[i - 1]] ?? StemChannelSettings()
            nodes[i].volume = usesStems && hasStems && !setting.muted && (!solo || setting.solo) ? setting.volume * 0.85 : 0
        }
    }
    func play() throws {
        guard !files.isEmpty, !isPlaying else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        if !engine.isRunning { engine.prepare(); try engine.start() }
        if Double(pausedFrame) / StereoPCM.rate >= duration - 0.01 { pausedFrame = 0 }
        schedule(from: pausedFrame)
    }
    private func schedule(from frame: Int64) {
        generation += 1; let token = generation
        for node in nodes { node.stop() }
        startFrame = max(0, frame); pausedFrame = startFrame
        let host = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.08))
        for (index, track) in files.enumerated() {
            let count = max(0, track.file.length - startFrame)
            guard count > 0 else { continue }
            nodes[index].scheduleSegment(track.file, startingFrame: startFrame, frameCount: AVAudioFrameCount(count), at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard index == 0 else { return }
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.pause(); self.pausedFrame = Int64(self.duration * StereoPCM.rate); self.publish()
                }
            }
        }
        for node in nodes.prefix(files.count) { node.play(at: host) }
        isPlaying = true; publish()
    }
    func pause() {
        let frame = Int64(position * StereoPCM.rate)
        generation += 1
        for node in nodes { node.stop() }
        pausedFrame = frame; isPlaying = false; publish()
    }
    func seek(_ seconds: Double) throws {
        guard seconds.isFinite else { return }
        let playing = isPlaying
        pause(); pausedFrame = Int64(min(duration, max(0, seconds)) * StereoPCM.rate)
        if playing { try play() } else { publish() }
    }
    func clear() {
        pause(); files = []; loadedID = nil; duration = 0; pausedFrame = 0; startFrame = 0; hasStems = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    func rename(_ name: String) { title = name; publish() }
    private func publish() {
        guard loadedID != nil else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "CHOPSHOP",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: rate
        ]
    }
}
