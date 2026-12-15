import Foundation

@main
struct WireCheck {
    static func main() throws {
        func read() -> Data { Data(base64Encoded: readLine()!)! }
        func send(_ data: Data) {
            FileHandle.standardOutput.write(Data((data.base64EncodedString() + "\n").utf8))
        }
        let code = String(repeating: "ae", count: 16)
        let pair = Pairing("VSL3|192.168.1.3|" + code)!
        precondition(pair.host == "192.168.1.3" && pair.key == code)
        for ip in ["127.0.0.1", "8.8.8.8", "10.0.0.1:80", "::1", "172.32.0.1"] {
            precondition(Pairing("VSL3|" + ip + "|" + code) == nil)
        }
        precondition(Pairing("VSL3|10.1.2.3|" + code + "|extra") == nil)
        precondition(Pairing("VSL3|10.1.2.3|bad") == nil)
        var wire = try Wire(hex: pair.key)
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
