import Foundation
import CoreML

@main
struct ToneCheck {
    static func main() throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let compiled = try MLModel.compileModel(at: source)
        let control = try ToneControl(compiledURL: compiled)
        let silence = try control.gains(Array(repeating: 0, count: 4800), rate: 48000, style: 1)
        precondition(silence == nil)
        let signal = (0..<4800).map { Float(0.3 * sin(Double($0) * 0.04)) }
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<25 {
            let bright = try control.gains(signal, rate: 48000, style: 1)!
            let warm = try control.gains(signal, rate: 48000, style: -1)!
            precondition(bright[1] < warm[1] && bright[6] > warm[6])
            precondition((bright+warm).allSatisfy { (-4...3.5).contains($0) })
        }
        print("Core ML + features, mean ms on runner:", (ProcessInfo.processInfo.systemUptime-start)*20)
    }
}
