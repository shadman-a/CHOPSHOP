import AVFoundation
import Foundation

/// Owns the graph on the main actor. Audio callbacks never touch UI, files, or inference.
/// All sequencing is baked into an exact-frame buffer, looped by the engine's clock.
@MainActor @Observable final class SamplerEngine {
    private let engine = AVAudioEngine()
    private let patternNode = AVAudioPlayerNode()
    private let previewNode = AVAudioPlayerNode()
    private let stemNodes = (0..<4).map { _ in AVAudioPlayerNode() }
    private var stemFiles: [AVAudioFile] = []
    private var stemGeneration = 0
    private(set) var stemsPlaying = false
    private var pads = (0..<8).map { _ in AVAudioPlayerNode() }
    private var padBuffers: [AVAudioPCMBuffer?] = Array(repeating: nil, count: 8)
    private var patternBuffer: AVAudioPCMBuffer?
    private var previewFile: AVAudioFile?
    private var previewBuffer: AVAudioPCMBuffer?
    private var observers: [NSObjectProtocol] = []
    private var previewStart: Int64 = 0
    private var previewEnd: Int64 = 0
    private var previewLoop = false
    private var previewGeneration = 0
    private(set) var playing = false
    private(set) var previewing = false
    private(set) var transportHost: UInt64 = 0
    private(set) var bpm: Double = 90
    var interruptionMessage: String?
    init() {
        for node in pads + stemNodes + [patternNode, previewNode] {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: AudioFiles.format)
        }
        engine.mainMixerNode.outputVolume = 0.8
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stopAll(); self?.interruptionMessage = "Audio was interrupted. Tap play to resume." }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                Task { @MainActor in self?.stopAll() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stopAll() }
        })
    }
    private func startEngine() throws {
        if engine.isRunning { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setPreferredSampleRate(StereoPCM.rate)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
        engine.prepare()
        try engine.start()
    }
    func install(_ audio: PreparedAudio, project: Project) throws {
        // PCM preparation happens off-main; the small graph mutation is serialized here.
        let newPads = try audio.clips.map { try $0.map(AudioFiles.buffer) }
        let newPattern = try AudioFiles.buffer(audio.pattern)
        let wasPlaying = playing
        // Preserve the musical phase on tempo/pattern changes, rather than drifting with UI updates.
        let phase = currentPhase()
        patternNode.stop()
        for pad in pads { pad.stop() }
        padBuffers = newPads; patternBuffer = newPattern; bpm = project.bpm
        for i in 0..<8 { pads[i].volume = project.pads[i].muted ? 0 : project.pads[i].volume * 0.5 }
        if wasPlaying { try playPattern(phase: phase) }
    }
    func trigger(_ index: Int, loop: Bool) throws {
        guard padBuffers.indices.contains(index), let buffer = padBuffers[index] else { return }
        try startEngine()
        let node = pads[index]
        if loop && node.isPlaying { node.stop(); return }
        node.stop()
        node.scheduleBuffer(buffer, at: nil, options: loop ? [.loops] : [])
        node.play()
    }
    private func currentPhase() -> Double {
        guard playing, transportHost > 0 else { return 0 }
        let now = mach_absolute_time()
        guard now > transportHost else { return 0 }
        return (AVAudioTime.seconds(forHostTime: now - transportHost) / (240 / bpm)).truncatingRemainder(dividingBy: 1)
    }
    func currentStep() -> Int? { playing ? min(15, Int(currentPhase() * 16)) : nil }
    func playPattern(phase: Double = 0) throws {
        guard let buffer = patternBuffer else { throw AudioFailure("Chop and assign audio first.") }
        try startEngine()
        patternNode.stop()
        let start = Int(Double(buffer.frameLength) * phase)
        let host = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.03)
        if start > 0, start < Int(buffer.frameLength), let tail = AVAudioPCMBuffer(pcmFormat: AudioFiles.format, frameCapacity: buffer.frameLength - AVAudioFrameCount(start)) {
            tail.frameLength = tail.frameCapacity
            for c in 0..<2 { tail.floatChannelData![c].update(from: buffer.floatChannelData![c] + start, count: Int(tail.frameLength)) }
            patternNode.scheduleBuffer(tail)
        }
        patternNode.scheduleBuffer(buffer, at: nil, options: [.loops])
        transportHost = host - AVAudioTime.hostTime(forSeconds: phase * 240 / bpm)
        patternNode.play(at: AVAudioTime(hostTime: host))
        playing = true
    }
    func stopPattern() { patternNode.stop(); playing = false; transportHost = 0 }
    func updateStemMix(_ settings: [String: StemChannelSettings]?) {
        let anySolo = settings?.values.contains(where: \.solo) ?? false
        for (i, name) in DemucsCore.sourceNames.enumerated() {
            let channel = settings?[name] ?? StemChannelSettings()
            stemNodes[i].volume = channel.muted || (anySolo && !channel.solo) ? 0 : channel.volume
        }
    }
    func playStems(_ tracks: [PreparedStemTrack], region: FrameRegion, settings: [String: StemChannelSettings]?) throws {
        stopPreview(); stopStems()
        try startEngine()
        guard tracks.count == 4 else { throw AudioFailure("Four aligned stems are required.") }
        let host = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.08))
        stemFiles = tracks.map(\.file)
        let generation = stemGeneration
        for i in 0..<4 {
            let range = region.clamped(to: tracks[i].file.length)
            stemNodes[i].scheduleSegment(tracks[i].file, startingFrame: range.start, frameCount: AVAudioFrameCount(range.count), at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard i == 3 else { return }
                Task { @MainActor in
                    guard let self, self.stemGeneration == generation else { return }
                    self.stopStems()
                }
            }
        }
        updateStemMix(settings)
        for node in stemNodes { node.play(at: host) }
        stemsPlaying = true
    }
    #if DEBUG
    func verificationStemFrames() -> [Int64] {
        guard let renderTime = engine.mainMixerNode.lastRenderTime else { return [] }
        return stemNodes.compactMap { $0.playerTime(forNodeTime: renderTime)?.sampleTime }
    }
    #endif
    func stopStems() {
        stemGeneration += 1
        for node in stemNodes { node.stop() }
        stemsPlaying = false; stemFiles = []
    }
    func preview(_ asset: PreparedPreview) throws {
        stopPreview(); stopStems()
        try startEngine()
        let range = asset.region
        previewFile = asset.file; previewStart = range.start; previewEnd = range.end; previewLoop = asset.loopBuffer != nil
        if let buffer = asset.loopBuffer {
            previewBuffer = buffer
            previewNode.scheduleBuffer(buffer, at: nil, options: [.loops])
        } else {
            let generation = previewGeneration
            previewNode.scheduleSegment(asset.file, startingFrame: range.start, frameCount: AVAudioFrameCount(range.count), at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.previewGeneration == generation else { return }
                    self.stopPreview()
                }
            }
        }
        previewNode.play(); previewing = true
    }
    func previewFrame() -> Int64? {
        guard previewing, let time = previewNode.lastRenderTime, let playerTime = previewNode.playerTime(forNodeTime: time) else { return nil }
        let elapsed = Int64(playerTime.sampleTime)
        if !previewLoop && elapsed >= previewEnd - previewStart { return nil }
        return previewStart + (previewLoop ? elapsed % max(1, previewEnd - previewStart) : elapsed)
    }
    func stopPreview() { previewGeneration += 1; previewNode.stop(); previewing = false; previewFile = nil; previewBuffer = nil }
    func stopAll() { stopPattern(); stopPreview(); stopStems(); for node in pads { node.stop() } }
}
