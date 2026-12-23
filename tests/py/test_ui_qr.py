"""The QR code on the settings page is drawn by our own code. An independent decoder must read it back."""
import json, pathlib, shutil, subprocess, unittest

try:
    import cv2
    import numpy as np
except ImportError:
    cv2 = None

JS = pathlib.Path(__file__).resolve().parents[2] / "web/ui/js/32-settings.js"
NODE = shutil.which("node")


def matrices(texts):
    src = ("const App={view(){},on(){},s:{}};globalThis.window=globalThis;globalThis.App=App;\n" + JS.read_text("utf-8")
           + "\nconsole.log(JSON.stringify(%s.map(t=>{const m=App.qr(t);return m&&m.map(r=>r.map(Number))})))" % json.dumps(texts))
    r = subprocess.run([NODE, "-"], input=src, capture_output=True, text=True, timeout=30)
    if r.returncode:
        raise AssertionError(r.stderr[-800:])
    return json.loads(r.stdout)


@unittest.skipUnless(NODE, "node is not installed")
class Qr(unittest.TestCase):
    # lengths chosen to cross every version from 1 to 10, version information starts at 7
    TEXTS = ["a", "https://a.ts.net", "https://photos.vi-du.ts.net", "https://may-chu.tail1234.ts.net:10443/"] + [
        "https://x.ts.net/" + "k7" * n for n in (20, 30, 40, 48, 55, 65, 72, 80, 90, 97)]

    def test_shape(self):
        for m in matrices(self.TEXTS):
            n = len(m)
            self.assertEqual(n % 4, 1)
            self.assertTrue(all(len(r) == n for r in m))
            self.assertEqual(m[0][:8], [1, 1, 1, 1, 1, 1, 1, 0])

    def test_too_long_is_refused(self):
        self.assertEqual(matrices(["x" * 400]), [None])

    @unittest.skipUnless(cv2, "OpenCV is not installed: no independent decoder")
    def test_decoder_reads_the_same_text(self):
        sizes = set()
        for text, m in zip(self.TEXTS, matrices(self.TEXTS)):
            sizes.add((len(m) - 17) // 4)
            a = np.pad(np.array(m, np.uint8), 4)
            img = np.kron(1 - a, np.ones((8, 8), np.uint8)) * 255
            got, _, _ = cv2.QRCodeDetector().detectAndDecode(img)
            self.assertEqual(got, text, "version %d" % ((len(m) - 17) // 4))
        self.assertGreaterEqual(max(sizes), 9)
        self.assertIn(7, sizes)


if __name__ == "__main__":
    unittest.main()
