import SwiftUI

struct ContentView: View {
    @StateObject private var audio = CallAudio()
    @StateObject private var probe = Probe()
    @Environment(\.scenePhase) private var phase
    @State private var host = ""
    @State private var outcome = "待对方确认"
    private let targets = ["FaceTime", "电话", "王者荣耀", "和平精英", "微信", "QQ", "直播", "其他"]
    private let outcomes = ["待对方确认", "只听到测试语音", "两种声音都有", "只有原声", "均未听到", "通话中断"]

    private var canPlay: Bool {
        audio.enabled && audio.available && !audio.armed && !audio.speaking && !audio.requesting
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { StudioView(calls: audio) } label: {
                        Label("实时变声 · 试听与通话实验", systemImage: "waveform")
                    }.disabled(audio.enabled || audio.capturing || audio.requesting)
                } footer: {
                    if audio.enabled || audio.capturing { Text("先停止通话混入及采集，再进入试听。") }
                }
                Section("通话环境") {
                    Picker("正在测试", selection: $audio.target) {
                        ForEach(targets, id: \.self) { Text($0) }
                    }.disabled(audio.armed || audio.speaking || audio.capturing || audio.requesting).onChange(of: audio.target) { _, _ in
                        outcome = outcomes[0]
                        audio.refresh()
                        audio.log("切换测试 · 注入可用 \(audio.available) · 输出 \(audio.route)")
                    }
                    LabeledContent("通话音频权限", value: audio.permission)
                    LabeledContent("系统报告可注入", value: audio.available ? "是" : "否")
                    LabeledContent("输出", value: audio.route)
                    Button("刷新状态") { audio.refresh() }
                }
                Section {
                    Button(audio.enabled ? "已请求混入语音" : "请求权限并开启混入") {
                        Task { await audio.enable() }
                    }.disabled(audio.enabled || audio.requesting || audio.capturing)
                    Button("播放「幻声测试 739」") { audio.say() }
                        .disabled(!canPlay)
                    Button("5 秒后尝试后台播放") { audio.schedule() }
                        .disabled(!canPlay)
                    LabeledContent("本机播放", value: audio.playback)
                    Button("停止播放、采集和混入", role: .destructive) { audio.stopAll() }
                        .disabled(audio.requesting)
                } header: { Text("01   对端听测") } footer: {
                    Text("先戴耳机，在设置 → 辅助功能 → 音频与视觉中开启通话添加音频。与知情同伴通话，播放时自己同时说「蓝色」。由对方确认听到了什么。")
                }
                Section {
                    Button(audio.capturing ? "提前结束采集" : "测试麦克风 15 秒") {
                        if audio.capturing { audio.stopCapture() }
                        else { Task { await audio.measure() } }
                    }.disabled(audio.requesting || audio.armed)
                    LabeledContent("输入峰值", value: "\(Int(audio.peak)) dBFS")
                } header: { Text("02   并行采集") } footer: {
                    Text("可能中断通话。采集期间可再次播放或切回游戏。只测电平，不保存、不传输声音。")
                }
                Section("03   对方反馈") {
                    Picker("听到的内容", selection: $outcome) {
                        ForEach(outcomes, id: \.self) { Text($0) }
                    }
                    Button("记入日志") {
                        audio.log("人工反馈 · \(outcome) · 系统可用 \(audio.available) · 混入请求 \(audio.enabled) · 采集 \(audio.capturing)")
                        outcome = outcomes[0]
                    }.disabled(outcome == outcomes[0])
                }
                Section("局域网诊断 · 仅发送静音帧") {
                    TextField("电脑 IPv4 地址", text: $host).keyboardType(.decimalPad)
                    Button("测量往返时间") {
                        probe.start(host: host) { audio.log($0) }
                    }.disabled(probe.running)
                    Text(probe.result)
                }
                Section("最近事件") {
                    ShareLink(item: audio.report) { Label("导出文字日志", systemImage: "square.and.arrow.up") }
                    ForEach(Array(audio.events.suffix(8).reversed().enumerated()), id: \.offset) { entry in
                        Text(entry.element).font(.caption.monospacedDigit())
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("幻声实验室")
            .onChange(of: phase) { _, current in
                if current == .active { audio.refresh() }
                audio.log(current == .active ? "前台" : current == .background ? "后台" : "暂离")
            }
        }
    }
}
