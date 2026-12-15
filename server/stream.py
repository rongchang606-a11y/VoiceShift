"""Single-client LAN audio processor for VoiceShift 0.4. No recordings."""

import argparse
import os
from pathlib import Path
import secrets
import socket
import sys
import time

import numpy as np
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from .probe import local
from windows.engine import RVC, Shift

PORT = 49322
MAGIC = b"VSL3"


def read_n(sock, count):
    parts = bytearray()
    while len(parts) < count:
        block = sock.recv(count - len(parts))
        if not block:
            raise EOFError()
        parts.extend(block)
    return bytes(parts)


def seal(cipher, aad, data):
    nonce = secrets.token_bytes(12)
    return nonce + cipher.encrypt(nonce, data, aad)


def unseal(cipher, aad, packet):
    return cipher.decrypt(packet[:12], packet[12:], aad)


def session(sock, key, processor, block_ms, name):
    cipher = AESGCM(key)
    challenge = MAGIC + secrets.token_bytes(16)
    sock.sendall(challenge)
    client = unseal(cipher, challenge + b"C", read_n(sock, 44))
    context = challenge + client
    size = block_ms * 48
    label = name.encode("utf8")[:64].decode("utf8", "ignore").encode("utf8")
    hello = bytes([block_ms]) + label.ljust(64, b"\0")
    sock.sendall(seal(cipher, context + b"S", hello))
    seq = 0
    while True:
        suffix = seq.to_bytes(8, "big")
        message = unseal(cipher, context + b"I" + suffix, read_n(sock, size * 2 + 29))
        pitch = message[0] - 12
        if not -12 <= pitch <= 12:
            raise ValueError("Pitch out of range")
        x = np.frombuffer(message, dtype="<i2", offset=1).astype(np.float32) / 32768
        start = time.perf_counter()
        y = np.asarray(processor.run(x, pitch))
        micros = min(2**32 - 1, int((time.perf_counter() - start) * 1e6))
        if y.shape != (size,) or not np.isfinite(y).all():
            raise ValueError("Invalid audio")
        pcm = (np.clip(y, -0.96, 0.96) * 32767).astype("<i2").tobytes()
        sock.sendall(
            seal(cipher, context + b"O" + suffix, micros.to_bytes(4, "big") + pcm)
        )
        seq += 1


def pairing_text(host, key):
    if len(key) != 16 or local(host).startswith("127."):
        raise ValueError("Expected private network and a 128-bit key")
    return f"VSL3|{host}|{key.hex()}"


def show_qr(host, key):
    # No file, external QR service or clipboard. Only show on an interactive terminal.
    if not sys.stdout.isatty() or host.startswith("127."):
        return
    import qrcode

    qr = qrcode.QRCode(border=4)
    qr.add_data(pairing_text(host, key))
    print("仅在幻声中扫描，切勿分享屏幕或配对码。深色终端扫描效果最佳。")
    qr.print_ascii(invert=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", type=local, default="127.0.0.1")
    parser.add_argument("--phone", type=local, default="127.0.0.1")
    parser.add_argument(
        "--root", type=Path, help="Existing VoiceShift directory with rvc and models"
    )
    parser.add_argument(
        "--model", type=Path, help="Trusted RVC checkpoint selected locally"
    )
    parser.add_argument("--block", type=int, choices=(60, 100, 160), default=100)
    parser.add_argument(
        "--qr", action="store_true", help="Show a local pairing QR on a dark terminal"
    )
    parser.add_argument(
        "--once", action="store_true", help="Return to launcher after disconnect"
    )
    args = parser.parse_args()
    if args.model:
        if not args.root or not (args.root / "rvc/realtime/core.py").is_file():
            parser.error("Set --root to the installed VoiceShift folder")
        model = args.model.resolve(strict=True)
        if model.suffix != ".pth":
            parser.error("Expected a trusted .pth inference model")
        os.chdir(args.root.resolve())
        sys.path.insert(0, os.getcwd())
        os.environ["APPLIO_CONFIG_FILE"] = str(Path("assets/config.json").resolve())
        block = args.block
        name = "RVC · " + model.stem

        def factory():
            return RVC(model, block * 48, 0)
    else:
        block, name, factory = 20, "DSP", Shift
    with socket.socket() as server:
        server.bind((args.bind, PORT))
        server.listen(1)
        print(
            f"VoiceShift {name} | {args.bind}:{PORT} | peer {args.phone} | {block} ms"
        )
        # Each new listener has fresh model state and a new key.
        while True:
            fx = factory()
            print("Ready:", getattr(fx, "name", "CPU"), flush=True)
            key = secrets.token_bytes(16)
            if args.qr:
                show_qr(args.bind, key)
            print("Pairing key:", key.hex(), flush=True)
            while True:
                conn, addr = server.accept()
                with conn:
                    if addr[0] != args.phone:
                        continue
                    conn.settimeout(6)
                    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                    try:
                        session(conn, key, fx, block, name)
                    except (InvalidTag, ValueError, EOFError, OSError) as exc:
                        print("Session closed:", type(exc).__name__, flush=True)
                    break
            del fx
            if args.once:
                return


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
