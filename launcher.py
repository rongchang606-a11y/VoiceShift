"""Interactive Windows entry point. Launch in a sibling folder or inside VoiceShift."""

from pathlib import Path
import os
import socket
import subprocess
import sys

from server.probe import local

HERE = Path(__file__).resolve().parent


def choose(title, options):
    for i, (_, label) in enumerate(options, 1):
        print(f"  {i}. {label}")
    while True:
        text = input(title + " [1] ").strip() or "1"
        if text.isdecimal() and 1 <= int(text) <= len(options):
            return options[int(text) - 1][0]


def address(prompt):
    while True:
        try:
            return local(input(prompt).strip())
        except ValueError:
            print("请输入有效的局域网 IPv4 地址")


def voice_choices(fallback, current):
    choices = [(None, "基础变调 · 20 ms")]
    if fallback:
        for directory in ("models", "logs"):
            choices.extend(
                (m, str(m.relative_to(fallback)))
                for m in sorted((fallback / directory).rglob("*.pth"))
                if m.is_file() and not m.name.startswith(("D_", "G_"))
            )
    choices.sort(key=lambda item: item[0] != current)
    return choices


def main():
    os.chdir(HERE)
    os.environ["PYTHONUTF8"] = "1"
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8")
    print("幻声 0.4 · 请在可信 Wi-Fi 中使用。不要分享配对码。")
    testing = "--test" in sys.argv
    fallback = HERE.parent
    if testing:
        print("本机合成音频回环测试，不访问麦克风。")
        if not (fallback / "rvc/realtime/core.py").exists():
            fallback = None
    elif not (fallback / "rvc/realtime/core.py").exists():
        text = input("已安装的 VoiceShift 目录（仅基础变调可留空） ").strip().strip('"')
        fallback = Path(text).resolve() if text else None
    command = ["-m", "server.stream", "--qr", "--once"]
    if not testing:
        try:
            print("电脑候选地址", socket.gethostbyname_ex(socket.gethostname())[2])
        except OSError:
            pass
        command.extend(
            ["--bind", address("电脑 IPv4 "), "--phone", address("手机 IPv4 ")]
        )
    engine = fallback / ".ai/Scripts/python.exe" if fallback else None
    py = str(engine) if engine and engine.is_file() else sys.executable
    packages = HERE / ".lan-site"
    env = dict(os.environ, PYTHONPATH=str(packages), PYTHONNOUSERSITE="1")
    check = [py, "-c", "import qrcode; from server.stream import AESGCM, Shift"]
    if subprocess.run(check, env=env, stderr=subprocess.DEVNULL).returncode:
        print("首次运行，正在将缺少的依赖安装到独立目录…")
        uv = fallback / "runtime/Lib/site-packages/bin/uv.exe" if fallback else None
        install = (
            [str(uv), "pip", "install", "--python", py]
            if uv and uv.is_file()
            else [py, "-m", "pip", "install"]
        )
        requirements = []
        for name, spec in [
            ("qrcode", "qrcode>=8,<9"),
            ("numpy", "numpy>=1.26,<3"),
            ("cryptography", "cryptography>=44,<51"),
        ]:
            if subprocess.run(
                [py, "-c", "import " + name], env=env, stderr=subprocess.DEVNULL
            ).returncode:
                requirements.append(spec)
        if requirements:
            subprocess.run(
                install
                + ["--target", str(packages), "--only-binary=:all:", *requirements],
                check=True,
            )
        subprocess.run(check, env=env, check=True)
    if testing:
        return subprocess.call(
            [py, "-m", "unittest", "discover", "-s", "tests", "-v"], env=env
        )
    print("按 Ctrl+C 退出。断开连接后，可切换音色。")
    current = None
    while True:
        choices = voice_choices(fallback, current)
        model = choose("选择本次音色，只加载可信且已获授权的模型", choices)
        params = command.copy()
        if model:
            duration = choose(
                "RVC 分块", [(100, "100 ms"), (60, "60 ms"), (160, "160 ms")]
            )
            params.extend(
                [
                    "--root",
                    str(fallback),
                    "--model",
                    str(model),
                    "--block",
                    str(duration),
                ]
            )
        result = subprocess.call([py, *params], env=env)
        if result:
            return result
        current = model


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        pass
