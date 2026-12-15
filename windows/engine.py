"""VoiceShift audio path. One model per session, 48 kHz mono internally."""

import gc
import os
import threading
import time
import traceback
from collections import deque
from pathlib import Path

import numpy as np

RATE = 48000


def models():
    return sorted(
        str(p)
        for folder in ("models", "logs")
        for p in Path(folder).rglob("*.pth")
        if p.is_file() and p.suffix == ".pth" and not p.name.startswith(("G_", "D_"))
    )


class Shift:
    """Dual read heads with complementary Hann envelopes."""

    def __init__(self):
        self.window = 1680
        self.history = np.zeros(self.window + 4, np.float32)
        self.phase = 0.0

    def run(self, x, pitch):
        step = (1 - 2 ** (pitch / 12)) / self.window
        t = np.arange(len(x))
        phase = (self.phase + step * t) % 1
        self.phase = (self.phase + step * len(x)) % 1
        data = np.concatenate((self.history, x))
        self.history[:] = data[-len(self.history) :]
        if not pitch:
            return x.copy()

        def head(p):
            idx = t + len(self.history) - 2 - self.window * p
            i = idx.astype(int)
            return data[i] + (idx - i) * (data[i + 1] - data[i])

        weight = np.sin(np.pi * phase) ** 2
        return (head(phase) * weight + head((phase + 0.5) % 1) * (1 - weight)).astype(
            "f"
        )


class RVC:
    def __init__(self, path, frames, pitch):
        import torch

        from rvc.realtime.core import VoiceChanger

        self.name = "CPU"
        if torch.cuda.is_available():
            dev = torch.cuda.get_device_properties(0)
            self.name = f"{dev.name} · {dev.total_memory / 2**30:.1f} GiB"
        else:
            torch.set_num_threads(min(4, os.cpu_count() or 1))
        self.vc = VoiceChanger(
            block_frame=frames,
            cross_fade_overlap_size=0.03,
            extra_convert_size=0.5,
            model_path=str(Path(path).resolve()),
            index_path="",
            embedder_model="contentvec",
            f0_method="rmvpe",
            silent_threshold=-60,
        )
        self.name = str(self.vc.device) + "  " + self.name
        self.vc.warmup(f0_up_key=pitch, index_rate=0)

    def run(self, x, pitch):
        y, _, _ = self.vc.on_request(x, f0_up_key=pitch, index_rate=0)
        return np.asarray(y, dtype="f").reshape(len(x))


def devices():
    import sounddevice as sd

    hosts = sd.query_hostapis()
    result = []
    for i, d in enumerate(sd.query_devices()):
        host = hosts[d["hostapi"]]["name"]
        result.append(
            dict(
                id=i,
                host=host,
                name=d["name"],
                inputs=d["max_input_channels"],
                outputs=d["max_output_channels"],
            )
        )
    return sorted(result, key=lambda d: "WASAPI" not in d["host"])


class Session:
    def __init__(self):
        self.lock = threading.Lock()
        self.stop_event = threading.Event()
        self.thread = None
        self.last = time.monotonic()
        self.info = dict(state="待机", level=0, drops=0, ms=0, backend="CPU", error="")
        self.params = (5, 0.25)

    def tune(self, p):
        self.params = (
            max(-12, min(12, int(p["pitch"]))),
            max(0, min(1, int(p["gain"]) / 100)),
        )

    def start(self, p):
        with self.lock:
            if self.thread and self.thread.is_alive():
                raise ValueError("请先停止当前会话")
            if p["model"] and p["model"] not in models():
                raise ValueError("未找到音色，请刷新列表")
            self.tune(p)
            self.stop_event.clear()
            self.last = time.monotonic()
            self.info.update(
                state="准备中", error="", drops=0, level=0, ms=0, backend="CPU"
            )
            self.thread = threading.Thread(target=self.work, args=(p,), daemon=True)
            self.thread.start()

    def work(self, p):
        try:
            import sounddevice as sd

            a, b = int(p["input"]), int(p["output"])
            mic, out = sd.query_devices(a), sd.query_devices(b)
            if mic["hostapi"] != out["hostapi"]:
                raise ValueError("输入和输出须使用同一音频接口，例如 WASAPI")
            channels = min(2, out["max_output_channels"])
            frames = 48 * (int(p["block"]) if p["model"] else 10)
            if frames not in (480, 2880, 4800, 7680):
                raise ValueError("无效缓冲大小")
            sd.check_input_settings(a, channels=1, dtype="float32", samplerate=RATE)
            sd.check_output_settings(
                b, channels=channels, dtype="float32", samplerate=RATE
            )
            fx = RVC(p["model"], frames, self.params[0]) if p["model"] else Shift()
            self.info["backend"] = getattr(fx, "name", "CPU · 基础变调")
            if self.stop_event.is_set() or time.monotonic() - self.last > 10:
                return
            inbox, ready = deque(maxlen=2), deque(maxlen=2)

            def callback(indata, outdata, n, t, status):
                outdata.fill(0)
                if self.stop_event.is_set():
                    raise sd.CallbackStop
                if status or len(inbox) == 2 or (not ready and self.info["ms"]):
                    self.info["drops"] += 1
                inbox.append(indata[:, 0].copy())
                if ready:
                    outdata[:] = ready.popleft()[:, None]

            with sd.Stream(
                device=(a, b),
                channels=(1, channels),
                samplerate=RATE,
                blocksize=frames,
                dtype="float32",
                callback=callback,
                latency="low",
            ) as stream:
                self.info["state"] = "运行中"
                while (
                    not self.stop_event.is_set() and time.monotonic() - self.last < 10
                ):
                    if not stream.active:
                        raise RuntimeError("音频设备已断开，请重新启动")
                    if not inbox:
                        self.stop_event.wait(0.001)
                        continue
                    x = inbox.popleft()
                    pitch, gain = self.params
                    t = time.perf_counter()
                    y = fx.run(x, pitch)
                    if not np.isfinite(y).all():
                        raise ValueError("音频异常，已静音")
                    ready.append(np.clip(y * gain, -0.96, 0.96))
                    self.info.update(
                        ms=round((time.perf_counter() - t) * 1000, 2),
                        level=float(np.max(np.abs(x))),
                    )
        except Exception as err:
            traceback.print_exc()
            self.info["error"] = str(err)[:450] or type(err).__name__
        finally:
            self.info.update(state="待机", level=0)
            if "fx" in locals():
                del fx
            gc.collect()
            if p["model"]:
                import sys

                if "torch" in sys.modules:
                    sys.modules["torch"].cuda.empty_cache()
