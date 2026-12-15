import Foundation

@main
struct WireCheck {
    static func main() throws {
        func read() -> Data { Data(base64Encoded: readLine()!)! }
        func send(_ data: Data) {
            FileHandle.standardOutput.write(Data((data.base64EncodedString() + "\n").utf8))
        }
        var wire = try Wire(hex: String(repeating: "ae", count: 16))
        send(try wire.response(read()))
        try wire.accept(read())
        precondition(wire.label == "DSP" && wire.frames == 960)
        for i in 0..<5 {
            let tone = (0..<wire.frames).map { j in
                Int16(10000 * sin(2 * Double.pi * 220 * Double(i * 960 + j) / 48000))
            }
            let bytes = tone.withUnsafeBytes { Data($0) }
            send(try wire.encode(bytes, pitch: i == 0 ? 0 : 5))
            let (out, _) = try wire.decode(read())
            precondition(out.count == bytes.count)
            if i == 0 {
                precondition(out[2] != 0)
            } else {
                precondition(out != bytes)
            }
        }
    }
}
