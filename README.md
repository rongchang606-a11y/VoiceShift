# 幻声 · VoiceShift Lab 0.4
iPhone 支持离线变调、Core ML 自适应均衡和配对电脑上的 RVC。新增 20 秒通话混入实验，用于验证处理后的声音能否送到对方。系统仍可能同时发送原声。游戏和直播兼容性尚未通过真机验证。

- [V0.4 通话实验与离线模型](docs/LIVE.md)
- [无手机自测、Windows 服务与 iPhone 试听指南](docs/STREAMING.md)
- [iOS 工程与真机测试步骤](ios/README.md)
- [真机对照表与结果判读](docs/DEVICE-TEST.md)
- [Windows V0.1 原始适配代码](windows/README.md)，本机修复版尚未合入
- [本机 Codex 交接](docs/HANDOFF.md)

## 局域网测试
电脑与手机接入同一个可信 Wi-Fi。在电脑上用 Python 3.10+ 执行下列命令，两个示例地址分别换成电脑和手机的局域网 IPv4。无需第三方依赖。

    python server/probe.py --bind 192.168.1.20 --phone 192.168.1.31

iPhone 页面填写电脑 IP 后点击测量。仅限 UDP 49321，服务只回复指定 IP 的标准静音测试包，120 秒或 200 帧后退出。Windows 防火墙若提示，限可信专用网络。无需公网端口转发。首轮授权若超时可重试。

协议为 VSL1 四个 ASCII 字节、序号单字节 1 至 20、960 字节零值。相当于 48 kHz 单声道 PCM16 的 10 ms 负载。这里只测包往返，不采集语音，不计算 AI 或通话总延迟。该探针不提供身份认证，不能直接改为传输真人语音。

## 检查
在仓库根目录使用 Python 3.12 运行 python launcher.py --test。macOS Actions 在 main 的相关文件变动时运行同一套测试并编译模拟器和未签名 iPhone 目标，保存可在 Mac 的 iOS 模拟器中安装的构建包。手动触发工作流并勾选 launch 时会另起一台机器启动模拟器并保存首屏截图。可在 [Actions](https://github.com/rongchang606-a11y/VoiceShift/actions/workflows/ios.yml) 查看日志和下载保留 7 天的构建产物。未签名的真机构建无法直接安装。
