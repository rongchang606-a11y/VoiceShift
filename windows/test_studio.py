"""Local tests using a simulated duplex device. No microphone needed."""

import sys
import threading
import time
import types
import unittest
import urllib.error
import urllib.request

import numpy as np

import engine
import studio


class Device:
    active = True

    def __init__(self, **opts):
        self.options = opts

    def __enter__(self):
        self.t = threading.Thread(target=self.loop, daemon=True)
        self.t.start()
        return self

    def __exit__(self, *args):
        self.active = False
        self.t.join(1)

    def loop(self):
        n = self.options["blocksize"]
        while self.active:
            out = np.zeros((n, 2), "f")
            try:
                self.options["callback"](np.full((n, 1), 0.2, "f"), out, n, None, False)
            except StopIteration:
                return
            if out.any():
                self.played.set()
            time.sleep(n / 48000)

    played = threading.Event()


def fake_audio():
    ds = [dict(name="Test", hostapi=0, max_input_channels=1, max_output_channels=2)]
    sys.modules["sounddevice"] = types.SimpleNamespace(
        query_hostapis=lambda: [dict(name="WASAPI")],
        query_devices=lambda i=None: ds if i is None else ds[i],
        Stream=Device,
        CallbackStop=StopIteration,
        check_input_settings=lambda *a, **k: None,
        check_output_settings=lambda *a, **k: None,
    )


class Tests(unittest.TestCase):
    def test_pitch(self):
        x = np.sin(np.arange(48000) * np.pi * 440 / 48000).astype("f")
        for p in (-12, -5, 0, 5, 12):
            fx = engine.Shift()
            y = np.concatenate([fx.run(chunk, p) for chunk in np.split(x, 100)])
            np.testing.assert_allclose(y, engine.Shift().run(x, p), atol=1e-5)
            self.assertLess(
                abs(np.argmax(abs(np.fft.rfft(y))) - 220 * 2 ** (p / 12)), 15
            )

    def test_model(self):
        with self.assertRaises(ValueError):
            engine.Session().start(dict(model="../unknown.pth"))

    def test_stream(self):
        fake_audio()
        s = engine.Session()
        s.start(dict(input=0, output=0, pitch=5, gain=25, model=""))
        self.assertTrue(Device.played.wait(2))
        s.last -= 11
        s.thread.join(2)
        self.assertEqual(s.info["error"], "")
        self.assertEqual(s.info["state"], "待机")

    def test_web(self):
        from playwright.sync_api import sync_playwright

        fake_audio()
        with (
            studio.ThreadingHTTPServer(("127.0.0.1", 0), studio.Handler) as server,
            sync_playwright() as pw,
        ):
            server.addr = "127.0.0.1:" + str(server.server_port)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            url = "http://" + server.addr + "/"
            with self.assertRaises(urllib.error.HTTPError) as err:
                urllib.request.urlopen(url + "start", b"{}")
            self.assertEqual(err.exception.code, 403)
            browser = pw.chromium.launch(
                executable_path="/usr/bin/chromium", args=["--no-sandbox"]
            )
            page = browser.new_page()
            page.set_default_timeout(4000)
            page.on("pageerror", lambda e: print("JS", e))
            page.goto(url + "#" + studio.key)
            page.click("#go")
            page.wait_for_selector('#status:text("运行中")')
            page.click('[data-p="-5"]')
            time.sleep(0.2)
            self.assertEqual(studio.session.params[0], -5)
            page.click("#go")
            page.wait_for_selector('#status:text("待机")')
            self.assertFalse(page.locator("#err").inner_text())
            browser.close()
            server.shutdown()


if __name__ == "__main__":
    unittest.main()
