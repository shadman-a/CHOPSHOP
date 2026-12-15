import Foundation

struct StereoPCM: Sendable {
    static let rate: Double = 44_100
    var left: [Float]
    var right: [Float]
    var count: Int { left.count }
    static func silence(_ frames: Int) -> Self {
        Self(left: Array(repeating: 0, count: frames), right: Array(repeating: 0, count: frames))
    }
}

enum AudioMath {
    static func loopFrames(bpm: Double) -> Int {
        Int((StereoPCM.rate * 240 / min(240, max(40, bpm))).rounded())
    }
    static func stepFrame(_ step: Int, bpm: Double) -> Int {
        Int((Double(step) * StereoPCM.rate * 15 / min(240, max(40, bpm))).rounded())
    }
    // Sampler-style varispeed: semitones alter both pitch and duration.
    static func process(_ input: StereoPCM, pitch: Double, reversed: Bool) -> StereoPCM {
        guard input.count > 0 else { return .silence(0) }
        let ratio = pow(2, min(24, max(-24, pitch)) / 12)
        let count = max(1, Int(Double(input.count) / ratio))
        var output = StereoPCM.silence(count)
        for i in 0..<count {
            let position = min(Double(input.count - 1), Double(i) * ratio)
            let a = Int(position), b = min(input.count - 1, a + 1)
            let f = Float(position - Double(a))
            let ia = reversed ? input.count - 1 - a : a
            let ib = reversed ? input.count - 1 - b : b
            // A short fade removes discontinuities at sample boundaries.
            let fade = min(1, Float(min(i, count - 1 - i)) / 64)
            output.left[i] = (input.left[ia] * (1 - f) + input.left[ib] * f) * fade
            output.right[i] = (input.right[ia] * (1 - f) + input.right[ib] * f) * fade
        }
        return output
    }
    static func mix(pads: [Pad], clips: [StereoPCM?], bpm: Double) -> StereoPCM {
        let frames = loopFrames(bpm: bpm)
        var result = StereoPCM.silence(frames)
        for (track, pad) in pads.enumerated() where !pad.muted {
            guard track < clips.count, let clip = clips[track], clip.count > 0 else { continue }
            for step in 0..<min(16, pad.steps.count) where pad.steps[step] {
                let offset = stepFrame(step, bpm: bpm)
                // Loop-mode notes sustain until the next note, or the end of the bar.
                let next = ((step + 1)..<16).first { pad.steps[$0] } ?? 16
                let length = pad.loop ? stepFrame(next, bpm: bpm) - offset : clip.count
                for j in 0..<length {
                    let dest = (offset + j) % frames, src = j % clip.count
                    result.left[dest] += clip.left[src] * pad.volume
                    result.right[dest] += clip.right[src] * pad.volume
                }
            }
        }
        // Fixed headroom and saturation are shared by live transport and export.
        for i in 0..<frames {
            result.left[i] = max(-1, min(1, result.left[i] * 0.5))
            result.right[i] = max(-1, min(1, result.right[i] * 0.5))
        }
        return result
    }
}
