import io
import unittest
from unittest.mock import patch
from server.stream import pairing_text, show_qr


class PairingTests(unittest.TestCase):
    def test_format(self):
        key = bytes(range(16))
        self.assertEqual(
            pairing_text("192.168.1.3", key), "VSL3|192.168.1.3|" + key.hex()
        )
        for ip in ("127.0.0.1", "1.1.1.1", "bad|address"):
            with self.assertRaises(ValueError):
                pairing_text(ip, key)
        with self.assertRaises(ValueError):
            pairing_text("192.168.0.1", b"bad")

    def test_terminal(self):
        output = io.StringIO()
        with patch("sys.stdout", output):
            show_qr("10.0.0.1", bytes(16))
            self.assertEqual(output.getvalue(), "")
            with patch.object(output, "isatty", return_value=True):
                show_qr("10.0.0.1", bytes(16))
            self.assertGreater(len(output.getvalue().splitlines()), 15)


class VoiceMenuTests(unittest.TestCase):
    def test_refresh_and_change(self):
        import tempfile
        from pathlib import Path
        from launcher import voice_choices

        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            self.assertEqual(len(voice_choices(base, None)), 1)
            folder = base / "models"
            folder.mkdir()
            for name in ["warm.pth", "bright.pth", "G_123.pth", "D_1.pth", "other.bin"]:
                (folder / name).touch()
            choices = voice_choices(base, folder / "warm.pth")
            self.assertEqual(choices[0][0], folder / "warm.pth")
            self.assertEqual(len(choices), 3)
            self.assertIn((None, "基础变调 · 20 ms"), choices)
            (folder / "warm.pth").unlink()
            self.assertEqual(voice_choices(base, folder / "warm.pth")[0][0], None)
