import AVFAudio
import Foundation
import Combine
import Network
import SwiftUI
import UIKit

// A render callback must never wait for encryption, networking, UI or memory allocation.
// When the consumer falls behind, discard old input instead of building up latency.
private final class CaptureRing: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity = 4800
    private let data = UnsafeMutablePointer<Float>.allocate(capacity: 4800)
    private var count = 0
    private var overflows = 0

    deinit { data.deallocate() }

    func write(_ source: UnsafePointer<Float>, _ n: Int) {
        guard n > 0, lock.try() else { return }
        defer { lock.unlock() }
        if count + n > capacity {
            count = 0
            overflows += 1
        }
        guard n <= capacity else { return }
        data.advanced(by: count).update(from: source, count: n)
        count += n
    }

    func drain() -> ([Float], Int) {
        lock.lock()
        defer { lock.unlock() }
        let result = (Array(UnsafeBufferPointer(start: data, count: count)), overflows)
        count = 0
        overflows = 0
        return result
    }
}

private let traceFile = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-stage.txt")

private func checkAudio(_ failure: String?) throws {
    if let failure {
        throw NSError(domain: "VoiceShift.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
    }
}

// Render callbacks run outside the main actor. Only touch the capture ring.
private func toneCapture(_ ring: CaptureRing) -> AVAudioNodeTapBlock {
    { buffer, _ in
        let n = Int(buffer.frameLength)
        if n > 0, let ptr = buffer.floatChannelData?[0] {
            let take = min(n, 4096)
            ring.write(ptr.advanced(by: n - take), take)
        }
    }
}

@MainActor
final class Studio: ObservableObject {
    @Published var remote = false
    @Published var style = 0
    @Published private(set) var mixing = false
    @Published private(set) var remaining = 0
    @Published private(set) var toneUpdates = 0
    private weak var calls: CallAudio?
    private var deadline: Task<Void, Never>?
    private var toneTask: Task<Void, Never>?
    private var toneTap = false
    @Published var host = ""
    @Published var code = ""
    @Published var pitch = 5 {
        didSet { shifter?.pitch = Float(pitch * 100) }
    }
    @Published var gain = 0.2 {
        didSet { mixer?.outputVolume = Float(gain) }
    }
    @Published private(set) var active = false
    @Published private(set) var status = "等待开始"
    @Published private(set) var drops = 0
    @Published private(set) var stats = ""
    private let audio = AVAudioSession.sharedInstance()
    let previousStage = try? String(contentsOf: traceFile, encoding: .utf8)
    private var mixer: AVAudioMixerNode?
    private var details = ""
    private func stage(_ step: String) {
        let mode = remote ? "电脑" : "本地 \(style)"
        let line = "iOS \(UIDevice.current.systemVersion) · \(mode) · \(step) \(details)"
        try? line.write(to: traceFile, atomically: true, encoding: .utf8)
    }

    private var engine: AVAudioEngine?
    private var ownsAudio = false
    private var player: AVAudioPlayerNode?
    private var shifter: AVAudioUnitTimePitch?
    private var link: NWConnection?
    private var wire: Wire?
    private var epoch = UUID()
    private var samples = Data()
    private var pending: [Double] = []
    private var queued = 0
    private var lastReply = 0.0
    private var recent = [Double]()
    private var jitter = 0.0
    private var feeder: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func start(_ calls: CallAudio, inject: Bool) async {
        guard !active else { return }
        let id = UUID()
        epoch = id
        active = true
        self.calls = calls
        toneUpdates = 0
        if inject {
            calls.refresh()
            guard calls.available else { stop("当前通话无法混入，请先用主页对照测试"); return }
            await calls.enable()
            guard id == epoch else {
                calls.stopAll()
                return
            }
            mixing = calls.enabled
            guard mixing, calls.available else { stop("未取得通话混入权限"); return }
        }
        status = "检查麦克风权限…"
        stats = ""
        drops = 0
        details = ""
        stage("麦克风授权")
        guard let usage = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String,
              !usage.isEmpty else { stop("安装包缺少麦克风权限说明，请重新安装"); return }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard id == epoch else { return }
        for _ in 0..<15 {
            guard allowed, id == epoch, UIApplication.shared.applicationState == .inactive else { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard id == epoch else { return }
        guard allowed, UIApplication.shared.applicationState == .active else {
            stop("需要麦克风权限并保持应用在前台"); return
        }
        if !remote { beginAudio(id); return }
        guard Pairing.isPrivate(host) else {
            stop("请输入电脑的局域网 IPv4 地址"); return
        }
        do { wire = try Wire(hex: code.trimmingCharacters(in: .whitespacesAndNewlines)) }
        catch { stop("配对码应为 32 位十六进制字符"); return }
        status = "连接电脑并验证配对码…"
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 49322,
                                      using: NWParameters(tls: nil, tcp: tcp))
        link = connection
        connection.start(queue: .main)
        lastReply = now
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self, self.epoch == id else { return }
                if self.now - self.lastReply > (self.engine == nil ? 10 : 2) {
                    self.stop("连接超时，检查防火墙和电脑最新配对码")
                    return
                }
            }
        }
        read(20, id) { studio, challenge in
            guard let answer = try studio.wire?.response(challenge) else { return }
            studio.send(answer, id)
            studio.read(93, id) { studio, hello in
                try studio.wire?.accept(hello)
                studio.code = ""
                studio.lastReply = studio.now
                studio.beginAudio(id)
                if studio.epoch == id { studio.readAudio(id) }
            }
        }
    }

    private func read(_ n: Int, _ id: UUID, _ consume: @escaping @MainActor (Studio, Data) throws -> Void) {
        link?.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self, id == self.epoch else { return }
                guard error == nil, let data, data.count == n else {
                    self.stop("电脑连接中断，请检查地址与最新配对码"); return
                }
                do { try consume(self, data) }
                catch { self.stop("配对或音频校验失败，已停止") }
            }
        }
    }

    private func send(_ data: Data, _ id: UUID) {
        link?.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil {
                Task { @MainActor in
                    if let self, self.epoch == id { self.stop("发送失败，已停止") }
                }
            }
        })
    }

    private func beginAudio(_ id: UUID) {
        do {
            guard UIApplication.shared.applicationState == .active else {
                stop("请在前台完成启动"); return
            }
            stage("配置会话")
            try audio.setCategory(.playAndRecord, mode: .default, options: mixing ? [.mixWithOthers] : [])
            try? audio.setPreferredSampleRate(48000)
            try? audio.setPreferredIOBufferDuration(0.01)
            stage("激活会话")
            try audio.setActive(true)
            ownsAudio = true
            if mixing {
                guard audio.isMicrophoneInjectionAvailable, calls?.enabled == true else {
                    stop("激活麦克风后系统不再允许混入"); return
                }
                try audio.setPreferredMicrophoneInjectionMode(.spokenAudio)
            } else {
                if audio.preferredMicrophoneInjectionMode != .none {
                    try audio.setPreferredMicrophoneInjectionMode(.none)
                }
            }
            guard audio.currentRoute.outputs.contains(where: { [.headphones, .usbAudio].contains($0.portType) })
            else { stop("请连接有线耳机或带耳机的 USB 音频接口，避免回授"); return }
            details = audio.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
            stage("读取硬件格式")
            guard audio.isInputAvailable, audio.inputNumberOfChannels > 0,
                  audio.outputNumberOfChannels > 0, audio.sampleRate > 0 else {
                stop("音频设备未就绪，请检查耳机和麦克风后重试"); return
            }
            let graph = AVAudioEngine()
            engine = graph
            let input = graph.inputNode
            let hardware = input.inputFormat(forBus: 0)
            let format = input.outputFormat(forBus: 0)
            let output = graph.outputNode.outputFormat(forBus: 0)
            details += " \(format.sampleRate)Hz×\(format.channelCount) → \(output.sampleRate)Hz×\(output.channelCount)"
            guard [hardware, format, output].allSatisfy({
                (8000...192000).contains($0.sampleRate) && $0.channelCount > 0
            }), hardware.sampleRate == format.sampleRate,
                format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
                stop("设备音频格式不可用 · " + details); return
            }
            stage("创建混音器")
            mixer = graph.mainMixerNode
            mixer?.outputVolume = Float(gain)
            if let wire {
                guard format.sampleRate == 48000, format.commonFormat == .pcmFormatFloat32,
                      !format.isInterleaved, let mono = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)
                else { stop("电脑模式需要 48 kHz 输入，请更换音频设备"); return }
                let node = AVAudioPlayerNode()
                player = node
                graph.attach(node)
                try checkAudio(VSConnect(graph, node, graph.mainMixerNode, mono))
                let ring = CaptureRing()
                let sink = AVAudioSinkNode { _, frames, list in
                    let buffer = list.pointee.mBuffers
                    if let source = buffer.mData, buffer.mDataByteSize / 4 >= frames {
                        ring.write(source.assumingMemoryBound(to: Float.self), Int(frames))
                    }
                    return 0
                }
                graph.attach(sink)
                try checkAudio(VSConnect(graph, input, sink, format))
                feeder = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 5_000_000) } catch { return }
                        guard let self, self.epoch == id else { return }
                        let (chunk, lost) = ring.drain()
                        if lost > 0 {
                            self.samples.removeAll()
                            self.drops += lost
                        }
                        if !chunk.isEmpty { self.push(chunk, id) }
                    }
                }
                status = "电脑 · " + wire.label + " · \(wire.frames / 48) ms 分块"
            } else {
                // Convert microphone channels/rate at a mixer boundary before time pitch.
                guard let fx = AVAudioFormat(standardFormatWithSampleRate: output.sampleRate, channels: 2)
                else { stop("无法建立变调格式"); return }
                stage("创建变调器")
                let adapter = AVAudioMixerNode()
                graph.attach(adapter)
                let unit = AVAudioUnitTimePitch()
                shifter = unit
                unit.pitch = Float(pitch * 100)
                graph.attach(unit)
                stage("连接麦克风")
                try checkAudio(VSConnect(graph, input, adapter, format))
                stage("连接变调器")
                try checkAudio(VSConnect(graph, adapter, unit, fx))
                if style == 0 {
                    try checkAudio(VSConnect(graph, unit, graph.mainMixerNode, fx))
                } else {
                    try attachTone(graph, input, unit, format, fx, id)
                }
                status = "本地变调 · \(Int(format.sampleRate)) Hz"
            }
            stage("启动音频引擎")
            try checkAudio(VSStart(graph, player))
            stage("监听运行中")
            if mixing {
                remaining = 20
                let end = now + 20
                calls?.log("混入实验开始 · " + (remote ? "电脑" : "本地") + " · 音高 \(pitch) · 风格 \(style)")
                deadline = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
                        guard let self, self.epoch == id else { return }
                        guard self.audio.isMicrophoneInjectionAvailable, self.calls?.enabled == true,
                              self.audio.preferredMicrophoneInjectionMode == .spokenAudio else {
                            self.stop("通话混入已不可用"); return
                        }
                        let left = Int(ceil(end-self.now))
                        if left <= 0 { self.stop("20 秒实验结束，请记录对方反馈"); return }
                        if self.remaining != left { self.remaining = left }
                    }
                }
            }
        } catch { stop("音频启动失败 · " + error.localizedDescription) }
    }

    private func attachTone(_ graph: AVAudioEngine, _ input: AVAudioInputNode,
                            _ unit: AVAudioUnitTimePitch, _ format: AVAudioFormat, _ fx: AVAudioFormat, _ id: UUID) throws {
        guard format.sampleRate >= 22050, format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved, let url = Bundle.main.url(forResource: "Tone", withExtension: "mlmodelc")
        else { throw CocoaError(.fileReadUnsupportedScheme) }
        let model = try ToneControl(compiledURL: url)
        let eq = AVAudioUnitEQ(numberOfBands: 8)
        eq.globalGain = -4
        for (i, band) in eq.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = Float(ToneControl.centers[i])
            band.bandwidth = 1
            band.gain = 0
            band.bypass = false
        }
        graph.attach(eq)
        try checkAudio(VSConnect(graph, unit, eq, fx))
        try checkAudio(VSConnect(graph, eq, graph.mainMixerNode, fx))
        let ring = CaptureRing()
        try checkAudio(VSInstallTap(input, toneCapture(ring)))
        toneTap = true
        let rate = format.sampleRate
        toneTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                guard let self, self.epoch == id else { return }
                let (x, _) = ring.drain()
                do {
                    if let gains = try model.gains(x, rate: rate, style: self.style) {
                        for (band, gain) in zip(eq.bands, gains) {
                            band.gain = band.gain * 0.75 + gain * 0.25
                        }
                        self.toneUpdates += 1
                    }
                } catch { self.stop("Core ML 推理失败，已停止"); return }
            }
        }
    }

    private func push(_ chunk: [Float], _ id: UUID) {
        guard let n = wire?.frames, n > 0 else { return }
        let ints = chunk.map { Int16(max(-1, min(1, $0.isFinite ? $0 : 0)) * 32767).littleEndian }
        ints.withUnsafeBytes { samples.append(contentsOf: $0) }
        while samples.count >= n * 2 {
            let pcm = Data(samples.prefix(n*2))
            samples.removeFirst(n*2)
            guard pending.count < 3 else { drops += 1; continue }
            do {
                guard let packet = try wire?.encode(pcm, pitch: pitch) else { return }
                pending.append(now)
                send(packet, id)
            } catch { stop("音频封装失败"); return }
        }
    }

    private func readAudio(_ id: UUID) {
        guard let n = wire?.frames else { return }
        read(n*2 + 32, id) { studio, packet in
            guard !studio.pending.isEmpty, let (pcm, compute) = try studio.wire?.decode(packet)
            else { throw Wire.Failure.invalid }
            let t = studio.now
            let rtt = (t - studio.pending.removeFirst()) * 1000
            studio.lastReply = t
            if let prev = studio.recent.last {
                studio.jitter += (abs(prev - rtt) - studio.jitter) / 8
            }
            studio.recent.append(rtt)
            if studio.recent.count > 50 { studio.recent.removeFirst() }
            let sorted = studio.recent.sorted()
            let p95 = sorted[(sorted.count*95-1)/100]
            studio.stats = String(format:"往返 %.0f ms · P95 %.0f ms\n计算 %.1f ms · 抖动 %.1f ms", rtt, p95, compute, studio.jitter)
            if rtt > max(150, Double(n)/16) || studio.queued >= 3 {
                studio.drops += 1
            } else { studio.play(pcm, n, id) }
            studio.readAudio(id)
        }
    }

    private func play(_ pcm: Data, _ n: Int, _ id: UUID) {
        guard let player, let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1),
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
              let out = b.floatChannelData?[0] else { return }
        b.frameLength = AVAudioFrameCount(n)
        pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<n {
                let s = raw.loadUnaligned(fromByteOffset: i*2, as: Int16.self)
                out[i] = Float(Int16(littleEndian: s)) / 32768
            }
        }
        queued += 1
        player.scheduleBuffer(b, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                if let self, self.epoch == id { self.queued -= 1 }
            }
        }
    }

    func stop(_ message: String = "监听已停止") {
        guard active else { return }
        active = false
        epoch = UUID()
        watchdog?.cancel()
        watchdog = nil
        link?.cancel()
        link = nil
        mixer?.outputVolume = 0
        deadline?.cancel()
        deadline = nil
        toneTask?.cancel()
        toneTask = nil
        mixer = nil
        if mixing {
            calls?.stopAll()
            calls?.log("混入实验停止 · \(message) · 丢弃 \(drops) · EQ 更新 \(toneUpdates)")
        }
        mixing = false
        remaining = 0
        feeder?.cancel()
        feeder = nil
        if let engine { VSDiscard(engine, toneTap) }
        toneTap = false
        engine = nil
        player = nil
        shifter = nil
        wire = nil
        queued = 0
        samples = Data()
        pending = []
        recent = []
        jitter = 0
        if ownsAudio {
            ownsAudio = false
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        }
        status = message
        try? FileManager.default.removeItem(at: traceFile)
    }
}

struct StudioView: View {
    @ObservedObject var calls: CallAudio
    @StateObject private var studio = Studio()
    @State private var scan = false
    @State private var confirm = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        List {
            Section {
                Picker("处理设备", selection: $studio.remote) {
                    Text("iPhone 本地").tag(false)
                    Text("Windows 电脑").tag(true)
                }.pickerStyle(.segmented).disabled(studio.active)
                if studio.remote {
                    Button("扫描电脑配对码", systemImage: "qrcode.viewfinder") { scan = true }
                        .disabled(studio.active)
                    TextField("电脑 IPv4 地址", text: $studio.host)
                        .keyboardType(.decimalPad).disabled(studio.active)
                    SecureField("本次配对码", text: $studio.code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(studio.active)
                }
                if !studio.remote {
                    Picker("本地音色", selection: $studio.style) {
                        Text("仅调音高").tag(0)
                        Text("明亮 · Core ML").tag(1)
                        Text("温暖 · Core ML").tag(-1)
                    }.disabled(studio.active)
                    if studio.style != 0 {
                        Text("自适应均衡已更新 \(studio.toneUpdates) 次").font(.caption)
                    }
                }
                Text(studio.status).font(.headline)
                if let previous = studio.previousStage {
                    Text("上次监听未正常结束 · \(previous)").font(.caption).textSelection(.enabled)
                }
                if !studio.stats.isEmpty {
                    Text(studio.stats).font(.footnote.monospacedDigit())
                    Text("主动丢弃 \(studio.drops) 块").font(.caption)
                }
                Button(studio.active ? "停止所有音频" : "开始耳机监听") {
                    if studio.active { studio.stop() }
                    else { Task { await studio.start(calls, inject: false) } }
                }.foregroundStyle(studio.active ? Color.red : Color.blue)
            } header: { Text("实时监听") } footer: {
                Text(studio.remote ? "配对成功后将麦克风音频加密发送至电脑，音色模型由电脑端选择。往返含计算，不含采集和播放。" : "本地使用系统变调，不联网。请戴有线耳机，先调低音量。")
            }
            Section {
                LabeledContent("目标场景", value: calls.target)
                if studio.mixing && studio.remaining == 0 {
                    Text("正在准备混入…")
                } else if studio.mixing {
                    Text("正在尝试通话混入 · 剩余 \(studio.remaining) 秒").foregroundStyle(.orange)
                } else {
                    Button("尝试混入变声 · 20 秒") { confirm = true }
                        .disabled(studio.active || !calls.available || calls.enabled || calls.requesting)
                }
                if !calls.available { Text("系统未报告可用通话，请先在主页验证。").font(.caption) }
            } header: { Text("通话实验") } footer: {
                Text("请告知对方并戴耳机。系统可能同时发送原声，或中断通话。可在实验开始后切回游戏。")
            }
            Section("预设与音高") {
                Picker("预设", selection: $studio.pitch) {
                    ForEach([-7,-4,0,4,5,7,9], id: \.self) { n in
                        Text(n == 0 ? "不移调" : String(format: "%+d 半音", n)).tag(n)
                    }
                }
                LabeledContent("监听音量", value: "\(Int(studio.gain*100))%")
                Slider(value: $studio.gain, in: 0...0.6)
            }
            Section {
                Text("普通监听仅在前台运行。通话实验需单独确认，目标场景只是日志标签。").font(.footnote)
            }
        }
        .navigationTitle("实时变声")
        .sheet(isPresented: $scan) {
            PairSheet { result in studio.host = result.host; studio.code = result.key }
        }
        .confirmationDialog("对方可能同时听见原声和变声。仅在知情同伴的通话中测试。", isPresented: $confirm, titleVisibility: .visible) {
            Button("开始 20 秒通话实验", role: .destructive) {
                Task { await studio.start(calls, inject: true) }
            }
            Button("取消", role: .cancel) {}
        }
        .scrollDismissesKeyboard(.interactively)
        .onDisappear { studio.stop() }
        .onChange(of: phase) { _, p in
            if p == .background && studio.active {
                if studio.mixing && studio.remaining > 0 { calls.log("变声实验切入后台") }
                else { studio.stop("已进入后台，停止监听") }
            }
        }
        .onChange(of: calls.available) { _, available in
            if studio.mixing && !available { studio.stop("当前通话已失去混入能力") }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { note in
            let route = AVAudioSession.sharedInstance().currentRoute.outputs
            let stillWired = route.contains { [.headphones, .usbAudio].contains($0.portType) }
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if studio.active && (!stillWired || reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue) {
                studio.stop("音频设备已断开")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { _ in
            if studio.active { studio.stop("音频会话已中断") }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification).receive(on: DispatchQueue.main)) { _ in
            if studio.active { studio.stop("音频服务已重置") }
        }
    }
}
