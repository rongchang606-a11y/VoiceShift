import base64
import os
import socket
import subprocess
import threading
import unittest

from cryptography.exceptions import InvalidTag
import numpy as np
from server.stream import AESGCM, Shift, read_n, seal, unseal, session


class Stream(unittest.TestCase):
    def setUp(self):
        self.key = bytes.fromhex("ae" * 16)
        self.cipher = AESGCM(self.key)
        self.client, self.pc = socket.socketpair()
        self.client.settimeout(3)
        self.pc.settimeout(3)
        self.failures = []

        def worker():
            with self.pc:
                try:
                    session(self.pc, self.key, Shift(), 20, "DSP")
                except EOFError:
                    pass
                except Exception as exc:
                    self.failures.append(type(exc))

        self.worker = threading.Thread(target=worker, daemon=True)
        self.worker.start()

    def tearDown(self):
        self.client.close()
        self.worker.join(4)
        self.assertFalse(self.worker.is_alive())
        self.assertFalse(self.failures)

    def pair(self):
        challenge = read_n(self.client, 20)
        self.assertEqual(challenge[:4], b"VSL3")
        nonce = os.urandom(16)
        hello = seal(self.cipher, challenge + b"C", nonce)
        self.client.sendall(hello[:8])
        self.client.sendall(hello[8:])
        self.aad = challenge + nonce
        data = unseal(self.cipher, self.aad + b"S", read_n(self.client, 93))
        self.assertEqual(data.rstrip(b"\x00"), b"\x14DSP")

    def expect_failure(self, kind):
        self.worker.join(4)
        self.assertEqual(self.failures, [kind])
        self.failures.clear()

    def test_wrong_key(self):
        challenge = read_n(self.client, 20)
        self.client.sendall(
            seal(AESGCM(os.urandom(16)), challenge + b"C", os.urandom(16))
        )
        self.expect_failure(InvalidTag)

    def test_invalid_pitch(self):
        self.pair()
        self.client.sendall(
            seal(self.cipher, self.aad + b"I" + bytes(8), bytes([25]) + bytes(1920))
        )
        self.expect_failure(ValueError)

    def test_pitch_and_replay(self):
        self.pair()
        tone = (np.sin(np.arange(48000) * 2 * np.pi * 220 / 48000) * 16000).astype(
            "<i2"
        )
        output = []
        for seq, block in enumerate(np.split(tone, 50)):
            suffix = seq.to_bytes(8, "big")
            packet = seal(
                self.cipher, self.aad + b"I" + suffix, bytes([17]) + block.tobytes()
            )
            self.client.sendall(packet)
            reply = unseal(
                self.cipher, self.aad + b"O" + suffix, read_n(self.client, 1952)
            )
            output.append(np.frombuffer(reply[4:], dtype="<i2"))
        peak = np.argmax(abs(np.fft.rfft(np.concatenate(output))))
        self.assertLess(abs(peak - 220 * 2 ** (5 / 12)), 10)
        self.client.sendall(packet)
        self.expect_failure(InvalidTag)

    @unittest.skipUnless(os.environ.get("WIRE_CHECK"), "Requires Apple CryptoKit")
    def test_apple_cryptokit(self):
        with subprocess.Popen(
            [os.environ["WIRE_CHECK"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE
        ) as p:
            try:
                for step, size in enumerate([20, 93] + [1952] * 5):
                    p.stdin.write(base64.b64encode(read_n(self.client, size)) + b"\n")
                    p.stdin.flush()
                    if step == 6:
                        break
                    self.client.sendall(
                        base64.b64decode(p.stdout.readline(), validate=False)
                    )
                self.assertEqual(p.wait(timeout=5), 0)
            finally:
                if p.poll() is None:
                    p.kill()
