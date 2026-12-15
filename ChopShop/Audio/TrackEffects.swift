import AVFoundation

struct TrackEffects: Equatable, Sendable {
    let pitch: Double
    let rate: Double
    init(pitch: Double, rate: Double) {
        self.pitch = pitch.isFinite ? min(12, max(-12, pitch)) : 0
        self.rate = rate.isFinite ? min(2, max(0.5, rate)) : 1
    }
    func apply(to unit: AVAudioUnitTimePitch) {
        unit.pitch = Float(pitch * 100)
        unit.rate = Float(rate)
    }
}
