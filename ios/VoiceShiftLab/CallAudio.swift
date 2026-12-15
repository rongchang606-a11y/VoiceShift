import AVFAudio
import SwiftUI
import UIKit

@MainActor
final class CallAudio: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var armed = false
    @Published private(set) var speaking = false
    @Published private(set) var playback = "未播放"
    private var scheduled: Task<Void, Never>?
    private var utterance: AVSpeechUtterance?
    private var trial = 0
    private var captureBlocks = 0
    private var backgroundBlocks = 0
    @Published var target = "FaceTime"
    @Published private(set) var permission = "未检查"
    @Published private(set) var available = false
    @Published private(set) var enabled = false
    @Published private(set) var capturing = false
    @Published private(set) var requesting = false
    @Published private(set) var peak = -100.0
    @Published private(set) var route = ""
    @Published private(set) var events: [String] = []
    private let session = AVAudioSession.sharedInstance()
    private var synth = AVSpeechSynthesizer()
    private var engine: AVAudioEngine?
    private var captureID = UUID()
    private var ownsSession = false
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        synth.delegate = self
        refresh()
        let names = [AVAudioSession.microphoneInjectionCapabilitiesChangeNotification,
                     AVAudioSession.routeChangeNotification, AVAudioSession.interruptionNotification,
                     AVAudioSession.mediaServicesWereResetNotification]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if name == AVAudioSession.interruptionNotification {
                        self.stopAll()
                        self.log("会话中断或恢复，需手动重试")
                    } else if name == AVAudioSession.mediaServicesWereResetNotification {
                        self.engine = nil
                        self.ownsSession = false
                        self.capturing = false
                        self.captureID = UUID()
                        self.enabled = false
                        self.cancelTrial()
                        self.synth = AVSpeechSynthesizer()
                        self.synth.delegate = self
                        self.log("媒体服务重置，请重新授权测试")
                    }
                    self.refresh()
                }
            })
        }
    }

    var report: String {
        (["幻声 V0.4.2 · iOS " + UIDevice.current.systemVersion] + events).joined(separator: "\n")
    }

    func log(_ text: String) {
        events.append("\(Date().ISO8601Format()) [\(target)] \(text)")
        if events.count > 300 { events.removeFirst(events.count - 300) }
    }

    func refresh() {
        let before = (permission, available, route)
        switch AVAudioApplication.shared.microphoneInjectionPermission {
        case .granted: permission = "已允许"
        case .denied: permission = "已拒绝"
        case .undetermined: permission = "待请求"
        case .serviceDisabled: permission = "系统服务未开启"
        @unknown default: permission = "未知"
        }
        available = session.isMicrophoneInjectionAvailable
        if !available || permission != "已允许" { cancelTrial() }
        let output = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ", ")
        route = output.isEmpty ? "无输出" : output
        if before != (permission, available, route) {
            log("授权 \(permission) · 注入可用 \(available) · 输出 \(route)")
        }
    }

    func enable() async {
        guard !requesting, !capturing else { return }
        requesting = true
        defer { requesting = false }
        if AVAudioApplication.shared.microphoneInjectionPermission == .undetermined {
            _ = await AVAudioApplication.requestMicrophoneInjectionPermission()
        }
        refresh()
        guard AVAudioApplication.shared.microphoneInjectionPermission == .granted else {
            log("请检查系统辅助功能中的通话音频权限")
            return
        }
        do {
            try session.setPreferredMicrophoneInjectionMode(.spokenAudio)
            enabled = true
            log("已请求混入语音，待对端确认")
            refresh()
        } catch { log("设置失败 · " + error.localizedDescription) }
    }

    func schedule() {
        refresh()
        guard enabled, available, !armed, !speaking else { return }
        armed = true
        playback = "5 秒内切回通话或游戏"
        log("预约后台测试 · 5 秒后尝试播放")
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        scheduled = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) }
            catch { return }
            guard let self, self.armed else { return }
            self.armed = false
            let late = ProcessInfo.processInfo.systemUptime - deadline
            guard late < 1, UIApplication.shared.applicationState == .background else {
                self.playback = late >= 1 ? "后台任务超时，已跳过" : "未处于后台，已跳过"
                self.log(self.playback)
                return
            }
            self.say()
        }
    }

    private func cancelTrial() {
        scheduled?.cancel()
        scheduled = nil
        if armed || speaking {
            armed = false
            speaking = false
            utterance = nil
            synth.stopSpeaking(at: .immediate)
            playback = "测试已取消"
            log(playback)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didStart utterance: AVSpeechUtterance) {
        feedback(utterance, "合成器开始播放", finished: false)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        feedback(utterance, "合成器播放完成", finished: true)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didCancel utterance: AVSpeechUtterance) {
        feedback(utterance, "合成器取消播放", finished: true)
    }

    private nonisolated func feedback(_ item: AVSpeechUtterance, _ text: String, finished: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.utterance === item else { return }
            self.playback = text
            let background = UIApplication.shared.applicationState == .background
            self.log("第 \(self.trial) 次 · \(text) · 后台 \(background)")
            if finished {
                self.speaking = false
                self.utterance = nil
            }
        }
    }

    func say() {
        refresh()
        guard enabled, available, permission == "已允许", !armed, !speaking, !synth.isSpeaking else {
            playback = "注入不可用或正在播放"
            log(playback)
            return
        }
        let utterance = AVSpeechUtterance(string: "幻声测试，七，三，九。")
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        trial += 1
        self.utterance = utterance
        speaking = true
        playback = "等待合成器响应"
        synth.speak(utterance)
        log("第 \(trial) 次 · 请求播放 739 · 麦克风测试 \(capturing) · 路由 \(route)")
    }

    func measure() async {
        guard !requesting, !capturing else { return }
        requesting = true
        defer { requesting = false }
        guard await AVAudioApplication.requestRecordPermission() else {
            log("麦克风未获授权"); return
        }
        let id = UUID()
        captureID = id
        captureBlocks = 0
        backgroundBlocks = 0
        peak = -100
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            ownsSession = true
            let e = AVAudioEngine()
            let input = e.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                log("当前路由无输入"); stopCapture(); return
            }
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                guard let p = buffer.floatChannelData?[0] else { return }
                var maximum: Float = 0
                for i in 0..<Int(buffer.frameLength) { maximum = max(maximum, abs(p[i])) }
                let level = 20 * log10(max(0.00001, Double(maximum)))
                Task { @MainActor in
                    guard let self, self.captureID == id else { return }
                    self.captureBlocks += 1
                    if UIApplication.shared.applicationState == .background { self.backgroundBlocks += 1 }
                    self.peak = max(self.peak, level)
                }
            }
            engine = e
            try e.start()
            capturing = true
            log("开始 15 秒输入测试 · \(Int(format.sampleRate)) Hz")
            refresh()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if let self, self.captureID == id { self.stopCapture() }
            }
        } catch { log("采集失败 · " + error.localizedDescription); stopCapture() }
    }

    func stopCapture() {
        captureID = UUID()
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        if capturing { log("结束采集 · 回调 \(captureBlocks) · 后台处理 \(backgroundBlocks) · 峰值 \(Int(peak)) dBFS") }
        capturing = false
        if ownsSession {
            do {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
                ownsSession = false
            } catch { log("释放音频会话失败 · " + error.localizedDescription) }
        }
        refresh()
    }

    func stopAll() {
        cancelTrial()
        stopCapture()
        if enabled {
            do {
                try session.setPreferredMicrophoneInjectionMode(.none)
                enabled = false
                log("已关闭语音混入")
            } catch { log("关闭失败 · " + error.localizedDescription) }
        }
    }
}
