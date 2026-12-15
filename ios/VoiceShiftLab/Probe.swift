import Foundation
import Network

// A fixed frame of silence only. No microphone data enters this probe.
@MainActor
final class Probe: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var result = "未测试"
    private var connection: NWConnection?
    private var sequence = 0
    private var times = [Double]()
    private var done: ((String) -> Void)?

    func start(host: String, completion: @escaping (String) -> Void) {
        guard !running else { return }
        let parts = host.components(separatedBy: ".")
        let ip = parts.compactMap { UInt8($0) }
        guard ip.count == 4, ip.map({String($0)}) == parts,
              ip[0] == 10 || (ip[0] == 192 && ip[1] == 168) ||
              (ip[0] == 172 && (16...31).contains(ip[1])) else {
            result = "请填写电脑的局域网 IPv4 地址"; return
        }
        running = true
        result = "正在连接…"
        sequence = 0
        times = []
        done = completion
        let c = NWConnection(host: NWEndpoint.Host(host), port: 49321, using: .udp)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            Task { @MainActor in
                guard let self, let c, self.connection === c else { return }
                switch state {
                case .ready: self.step(c)
                case .failed: self.finish("连接失败，请检查电脑服务和本地网络权限")
                default: break
                }
            }
        }
        c.start(queue: .main)
        Task { [weak self, weak c] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if let self, let c, self.connection === c {
                self.finish("超时 · 收到 \(self.times.count)/20 帧")
            }
        }
    }

    private func step(_ c: NWConnection) {
        guard connection === c else { return }
        if sequence == 20 {
            let sorted = times.sorted()
            finish(String(format: "20 帧往返 · 中位 %.1f ms · P95 %.1f ms",
                          (sorted[9]+sorted[10])/2, sorted[18]))
            return
        }
        sequence += 1
        let frame = Data("VSL1".utf8) + Data([UInt8(sequence)]) + Data(count: 960)
        let start = DispatchTime.now().uptimeNanoseconds
        c.send(content: frame, completion: .idempotent)
        c.receiveMessage { [weak self, weak c] data, _, _, error in
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            Task { @MainActor in
                guard let self, let c, self.connection === c else { return }
                guard error == nil, data == frame else { self.finish("响应异常"); return }
                self.times.append(Double(elapsed)/1_000_000)
                try? await Task.sleep(nanoseconds: 20_000_000)
                self.step(c)
            }
        }
    }

    private func finish(_ value: String) {
        connection?.cancel()
        connection = nil
        running = false
        result = value
        done?(value)
        done = nil
    }
}
