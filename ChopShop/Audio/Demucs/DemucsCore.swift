import Foundation
import CoreML

/// Exact host contract of TrevorJS/htdemucs-CoreML FP32. Owned by a background actor.
final class DemucsCore {
    static let sourceNames = ["drums", "bass", "other", "vocals"]
    let model: MLModel
    init(url: URL, computeUnits: MLComputeUnits = .cpuAndGPU) throws {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits // Explicitly excludes the Neural Engine.
        model = try MLModel(contentsOf: url, configuration: config)
        for (name, shape) in ["mix": [1, 2, 343980], "spec": [1, 4, 2048, 336]] {
            guard let constraint = model.modelDescription.inputDescriptionsByName[name]?.multiArrayConstraint,
                  constraint.shape.map(\.intValue) == shape, constraint.dataType == .float32 else {
                throw AudioFailure("The bundled stem model has an incompatible \(name) input.")
            }
        }
        for (name, shape) in ["time": [1, 8, 343980], "freq": [1, 16, 2048, 336]] {
            guard let constraint = model.modelDescription.outputDescriptionsByName[name]?.multiArrayConstraint,
                  constraint.shape.map(\.intValue) == shape, constraint.dataType == .float32 else {
                throw AudioFailure("The bundled stem model has an incompatible \(name) output.")
            }
        }
    }
    func predict(_ audio: StereoPCM) throws -> [StereoPCM] {
        let n = StemDSP.segmentSamples
        guard audio.count == n, audio.right.count == n else { throw AudioFailure("Invalid separation chunk length.") }
        let mix = try MLMultiArray(shape: [1, 2, NSNumber(value: n)], dataType: .float32)
        let mixPointer = mix.dataPointer.assumingMemoryBound(to: Float.self)
        audio.left.withUnsafeBufferPointer { mixPointer.update(from: $0.baseAddress!, count: n) }
        audio.right.withUnsafeBufferPointer { (mixPointer + n).update(from: $0.baseAddress!, count: n) }
        let planes = StemDSP.bins * StemDSP.frames
        let spec = try MLMultiArray(shape: [1, 4, 2048, 336], dataType: .float32)
        let specPointer = spec.dataPointer.assumingMemoryBound(to: Float.self)
        for (c, channel) in [audio.left, audio.right].enumerated() {
            let (real, imaginary) = StemDSP.stft(channel)
            real.withUnsafeBufferPointer { (specPointer + c * 2 * planes).update(from: $0.baseAddress!, count: planes) }
            imaginary.withUnsafeBufferPointer { (specPointer + (c * 2 + 1) * planes).update(from: $0.baseAddress!, count: planes) }
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["mix": MLFeatureValue(multiArray: mix), "spec": MLFeatureValue(multiArray: spec)])
        let result = try model.prediction(from: input)
        guard let time = result.featureValue(for: "time")?.multiArrayValue,
              let freq = result.featureValue(for: "freq")?.multiArrayValue else { throw AudioFailure("The stem model returned missing outputs.") }
        var stems: [StereoPCM] = []
        for source in 0..<4 {
            var channels: [[Float]] = []
            for c in 0..<2 {
                let real = try Self.plane(freq, channel: source * 4 + c * 2, rows: 2048, columns: 336)
                let imaginary = try Self.plane(freq, channel: source * 4 + c * 2 + 1, rows: 2048, columns: 336)
                var wave = StemDSP.istft(re: real, im: imaginary)
                let temporal = try Self.plane(time, channel: source * 2 + c, rows: 1, columns: n)
                for i in 0..<n {
                    wave[i] += temporal[i]
                    guard wave[i].isFinite else { throw AudioFailure("The stem model returned nonfinite audio. Separation was stopped.") }
                }
                channels.append(wave)
            }
            stems.append(StereoPCM(left: channels[0], right: channels[1]))
        }
        return stems
    }
    // Core ML may return strided output tensors. Never assume contiguous model outputs.
    private static func plane(_ array: MLMultiArray, channel: Int, rows: Int, columns: Int) throws -> [Float] {
        guard array.dataType == .float32 else { throw AudioFailure("Unexpected stem model output precision.") }
        let strides = array.strides.map(\.intValue)
        let pointer = array.dataPointer.assumingMemoryBound(to: Float.self) + channel * strides[1]
        let columnStride = strides.last!
        let rowStride = rows == 1 ? columns * columnStride : strides[strides.count - 2]
        if columnStride == 1 && (rows == 1 || rowStride == columns) {
            return Array(UnsafeBufferPointer(start: pointer, count: rows * columns))
        }
        var output = [Float](repeating: 0, count: rows * columns)
        for row in 0..<rows {
            for col in 0..<columns { output[row * columns + col] = pointer[row * rowStride + col * columnStride] }
        }
        return output
    }
}
