"""Check one VSL3 session with a generated sine, without touching a microphone."""

import argparse
from getpass import getpass
import secrets
import socket
import time
import numpy as np

from .stream import AESGCM, MAGIC, PORT, local, read_n, seal, unseal


def benchmark(host, key, count=50, port=PORT):
    cipher = AESGCM(key)
    with socket.create_connection((host, port), timeout=10) as connection:
        connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        server = read_n(connection, 20)
        if not server.startswith(MAGIC):
            raise ValueError("Unexpected protocol")
        random = secrets.token_bytes(16)
        connection.sendall(seal(cipher, server + b"C", random))
        context = server + random
        hello = unseal(cipher, context + b"S", read_n(connection, 93))
        block = hello[0]
        if block not in (20, 60, 100, 160):
            raise ValueError("Unexpected block")
        label = hello[1:].rstrip(b"\0").decode()
        frames = 48 * block
        timings, compute, audio = [], [], []
        for i in range(count):
            n = np.arange(frames) + frames * i
            tone = (np.sin(n * 220 * 2 * np.pi / 48000) * 16000).astype("<i2")
            index = i.to_bytes(8, "big")
            before = time.perf_counter()
            connection.sendall(
                seal(cipher, context + b"I" + index, b"\x11" + tone.tobytes())
            )
            answer = unseal(
                cipher, context + b"O" + index, read_n(connection, 32 + frames * 2)
            )
            timings.append(1000 * (time.perf_counter() - before))
            compute.append(int.from_bytes(answer[:4], "big") / 1000)
            audio.append(np.frombuffer(answer[4:], dtype="<i2"))
            time.sleep(max(0, block / 1000 - (time.perf_counter() - before)))
        output = np.concatenate(audio)
        if not np.any(output):
            raise RuntimeError("No output from synthetic input")
        peak = float(np.argmax(abs(np.fft.rfft(output))) * 48000 / len(output))
        if label == "DSP" and abs(peak - 220 * 2 ** (5 / 12)) > 15:
            raise RuntimeError("Unexpected output frequency")
        return dict(
            mode=label,
            blocks=count,
            block_ms=block,
            peak_hz=round(peak, 1),
            rtt_median_ms=round(float(np.median(timings)), 2),
            rtt_p95_ms=round(float(np.percentile(timings, 95)), 2),
            process_p95_ms=round(float(np.percentile(compute, 95)), 2),
            over_budget=sum(t > block for t in timings),
        )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", type=local, default="127.0.0.1")
    args = parser.parse_args()
    print(benchmark(args.host, bytes.fromhex(getpass("Pairing key: "))))
