import socket
import unittest
from server.probe import frame, respond, local

class TestProbe(unittest.TestCase):
    def setUp(self):
        self.pc = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.phone = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        for sock in (self.pc, self.phone):
            self.addCleanup(sock.close)
            sock.settimeout(0.5)
            sock.bind(("127.0.0.1",0))

    def send(self, data, peer="127.0.0.1"):
        self.phone.sendto(data, self.pc.getsockname())
        return respond(self.pc, peer)

    def test_roundtrip(self):
        for i in range(1,21):
            data = frame(i)
            self.assertTrue(self.send(data))
            self.assertEqual(self.phone.recv(1024), data)

    def test_reject_unknown(self):
        self.assertFalse(self.send(frame(1), "192.168.0.2"))
        for value in (b"", b"VSL1", frame(1)+b"0", frame(1)[:-1]+b"1", b"VSL1"+bytes(961)):
            self.assertFalse(self.send(value))

    def test_restrict_bind(self):
        for value in ("0.0.0.0","8.8.8.8","172.32.0.1","::1"):
            with self.assertRaises(ValueError):
                local(value)
        self.assertEqual(local("172.31.2.3"),"172.31.2.3")
