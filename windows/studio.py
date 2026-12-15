import json
import os
import secrets
import subprocess
import sys
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from engine import Session, devices, models

session = Session()
key = secrets.token_hex(24)


def hardware():
    try:
        return (
            subprocess.check_output(
                [
                    "nvidia-smi",
                    "--query-gpu=name,memory.total,driver_version",
                    "--format=csv,noheader",
                ],
                timeout=5,
            )
            .decode()
            .strip()
        )
    except Exception:
        return "未读取到 NVIDIA 驱动信息"


gpu = hardware()
ai = Path(sys.prefix, "ai.ready").exists()


def dispatch(cmd, p):
    if cmd == "list":
        return dict(devices=devices(), models=models(), gpu=gpu, ai=ai)
    if cmd == "folder":
        os.startfile(str(Path("models").resolve()))
    elif cmd == "start":
        if p["model"] and not ai:
            raise ValueError("请运行 Install-AI.cmd 后重启")
        session.start(p)
    elif cmd == "stop":
        session.stop_event.set()
    elif cmd == "tune":
        session.tune(p)
    elif cmd == "status":
        session.last = time.monotonic()
    elif cmd == "report":
        report = dict(
            gpu=gpu,
            ai=ai,
            block=p["block"] if p["model"] else "10",
            mode="RVC" if p["model"] else "DSP",
            host=p["host"],
            **session.info,
        )
        Path("report.json").write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf8"
        )
    else:
        raise ValueError("无效操作")
    return session.info.copy()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, data, mime):
        self.send_response(200)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Frame-Options", "DENY")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path != "/" or self.headers.get("Host") != self.server.addr:
            return self.send_error(404)
        self.send(Path("studio.html").read_bytes(), "text/html")

    def do_POST(self):
        if (
            self.headers.get("X-Key") != key
            or self.headers.get("Host") != self.server.addr
        ):
            return self.send_error(403)
        try:
            body = self.rfile.read(
                min(8192, max(0, int(self.headers["Content-Length"])))
            )
            result = dispatch(self.path[1:], json.loads(body))
        except Exception as e:
            result = {"failure": str(e)}
        self.send(json.dumps(result).encode(), "application/json")


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.addr = "127.0.0.1:" + str(server.server_port)
        url = "http://" + server.addr + "/#" + key
        print("幻声 · 保持此窗口开启。关闭窗口退出。", url, flush=True)
        if "--test" not in sys.argv:
            webbrowser.open(url)
        try:
            server.serve_forever()
        finally:
            session.stop_event.set()
