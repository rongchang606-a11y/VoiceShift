import secrets
import socket
import threading
import unittest

from server.stream import Shift, session
from server.check import benchmark


class TestTCP(unittest.TestCase):
    def test_loopback(self):
        key = secrets.token_bytes(16)
        errors = []
        with socket.socket() as listener:
            listener.settimeout(5)
            listener.bind(("127.0.0.1", 0))
            listener.listen()

            def serve():
                try:
                    with listener.accept()[0] as connection:
                        connection.settimeout(5)
                        session(connection, key, Shift(), 20, "DSP")
                except EOFError:
                    pass
                except Exception as exc:
                    errors.append(str(exc))

            worker = threading.Thread(target=serve, daemon=True)
            worker.start()
            result = benchmark("127.0.0.1", key, port=listener.getsockname()[1])
            worker.join(6)
            self.assertFalse(worker.is_alive())
            self.assertFalse(errors)
            self.assertEqual(result["blocks"], 50)
            self.assertAlmostEqual(result["peak_hz"], 294, delta=15)
            print(result)
