import Foundation
import CryptoKit

// VSL3 uses a fresh server challenge, client random and directional counters.
// Frame sizes are fixed after negotiation so the peer cannot request a large allocation.
struct Wire {
    enum Failure: Error { case invalid }
    private let key: SymmetricKey
    private var context = Data()
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private(set) var frames = 0
    private(set) var label = ""

    init(hex: String) throws {
        let bytes = Array(hex.utf8)
        guard bytes.count == 32 else { throw Failure.invalid }
        var binary = Data()
        for i in stride(from: 0, to: 32, by: 2) {
            let pair = String(decoding: bytes[i...(i+1)], as: UTF8.self)
            guard pair.allSatisfy({ $0.isHexDigit }), let value = UInt8(pair, radix: 16)
            else { throw Failure.invalid }
            binary.append(value)
        }
        key = SymmetricKey(data: binary)
    }

    private func seal(_ data: Data, _ aad: Data) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, authenticating: aad)
        guard let full = box.combined else { throw Failure.invalid }
        return full
    }

    private func open(_ data: Data, _ aad: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: aad)
    }

    mutating func response(_ challenge: Data) throws -> Data {
        guard challenge.count == 20, challenge.prefix(4) == Data("VSL3".utf8),
              context.isEmpty else { throw Failure.invalid }
        let random = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        context = challenge + random
        return try seal(random, challenge + Data("C".utf8))
    }

    mutating func accept(_ hello: Data) throws {
        guard context.count == 36, frames == 0 else { throw Failure.invalid }
        let data = try open(hello, context + Data("S".utf8))
        guard data.count == 65, let duration = data.first, [20,60,100,160].contains(Int(duration))
        else { throw Failure.invalid }
        frames = Int(duration) * 48
        label = String(decoding: data.dropFirst().prefix { $0 != 0 }, as: UTF8.self)
    }

    private func aad(_ direction: String, _ index: UInt64) -> Data {
        context + Data(direction.utf8) + withUnsafeBytes(of: index.bigEndian) { Data($0) }
    }

    mutating func encode(_ pcm: Data, pitch: Int) throws -> Data {
        guard frames > 0, pcm.count == frames*2, (-12...12).contains(pitch) else { throw Failure.invalid }
        let packet = try seal(Data([UInt8(pitch+12)]) + pcm, aad("I", sent))
        sent += 1
        return packet
    }

    mutating func decode(_ packet: Data) throws -> (Data, Double) {
        guard received < sent, packet.count == frames*2 + 32 else { throw Failure.invalid }
        let data = try open(packet, aad("O", received))
        received += 1
        let micros = data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return (Data(data.dropFirst(4)), Double(micros)/1000)
    }
}

struct Pairing {
    let host: String
    let key: String

    static func isPrivate(_ host: String) -> Bool {
        let parts = host.components(separatedBy: ".")
        let ip = parts.compactMap { UInt8($0) }
        return ip.count == 4 && ip.map({String($0)}) == parts &&
            (ip[0] == 10 || (ip[0] == 192 && ip[1] == 168) ||
              (ip[0] == 172 && (16...31).contains(ip[1])))
    }

    init?(_ text: String) {
        let values = text.components(separatedBy: "|")
        guard values.count == 3, values[0] == "VSL3", Self.isPrivate(values[1]),
              values[2].utf8.count == 32, values[2].allSatisfy({ $0.isHexDigit }) else { return nil }
        host = values[1]
        key = values[2]
    }
}
