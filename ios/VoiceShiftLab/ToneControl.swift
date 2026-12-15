import Foundation
import CoreML

/// Runs off the render thread. The network predicts gains, never PCM or speech.
final class ToneControl {
    static let centers: [Double] = [80,160,320,640,1280,2560,5120,8800]
    private let model: MLModel

    init(compiledURL: URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        model = try MLModel(contentsOf: compiledURL, configuration: config)
    }

    func gains(_ x: [Float], rate: Double, style: Int) throws -> [Float]? {
        guard rate >= 22050, x.count >= 256, style == 1 || style == -1,
              x.allSatisfy({ $0.isFinite }), x.contains(where: { abs($0) > 0.002 }) else { return nil }
        let levels = Self.centers.map { frequency -> Double in
            let omega = 2 * Double.pi * frequency / rate
            let alpha = sin(omega) / 2.8
            let b = alpha / (1 + alpha)
            let a1 = -2 * cos(omega) / (1 + alpha)
            let a2 = (1 - alpha) / (1 + alpha)
            var z1 = 0.0, z2 = 0.0, power = 0.0
            for sample in x {
                let t = b * Double(sample)
                let y = t + z1
                z1 = z2 - a1 * y
                z2 = -t - a2 * y
                power += y*y
            }
            return 10 * log10(1e-10 + power / Double(x.count))
        }
        let features = try MLMultiArray(shape: [9], dataType: .double)
        let mean = levels.reduce(0,+) / 8
        for i in levels.indices {
            features[i] = NSNumber(value: max(-1, min(1, (levels[i]-mean)/24)))
        }
        features[8] = NSNumber(value: style)
        let input = try MLDictionaryFeatureProvider(dictionary: ["features": features])
        let prediction = try model.prediction(from: input)
        guard let y = prediction.featureValue(for: "gains")?.multiArrayValue, y.count == 8 else {
            throw CocoaError(.coderReadCorrupt)
        }
        return try (0..<8).map { index in
            let value = y[index].floatValue
            guard value.isFinite else { throw CocoaError(.coderReadCorrupt) }
            return min(3.5,max(-4,value))
        }
    }
}
