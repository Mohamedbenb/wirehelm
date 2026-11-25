"""Exercise the production encoder using moving test frames, without a desktop grant."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
try:
    spec = importlib.util.spec_from_file_location("wayland", ROOT / "assets/desktop/wayland.py")
    wayland = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(wayland)
except ImportError:
    wayland = None


def headers(jpeg):
    offset = 2
    tables = []
    while jpeg[offset] == 255:
        marker = jpeg[offset + 1]
        length = int.from_bytes(jpeg[offset + 2:offset + 4], "big")
        body = jpeg[offset + 4:offset + 2 + length]
        if marker == 219:
            tables.append(body)
        if marker == 192:
            height = int.from_bytes(body[1:3], "big")
            width = int.from_bytes(body[3:5], "big")
            sampling = [body[7 + 3*i] for i in range(body[5])]
        if marker == 218:
            return (width, height), tables, sampling
        offset += 2 + length
    raise ValueError("Missing JPEG header")


@unittest.skipUnless(wayland and shutil.which("gst-launch-1.0"), "Requires GStreamer and PyGObject")
class WaylandVideoTest(unittest.TestCase):
    def capture(self, width, fps, quality, jpegenc, pattern, source_fps=60):
        pipeline = wayland.video_encoding(width, fps, quality, jpegenc).split()
        # Live timestamps exercise the same early frame-rate cap as PipeWire.
        command = ["gst-launch-1.0", "-q", "videotestsrc", "num-buffers=10",
                   "is-live=true", f"pattern={pattern}", "!", "video/x-raw,format=I420,"
                   f"width=640,height=360,framerate={source_fps}/1", "!", *pipeline,
                   "!", "fdsink", "fd=1", "sync=false"]
        raw = subprocess.check_output(command, timeout=10)
        frames = [headers(frame) for frame in raw.split(b"\xff\xd9") if frame]
        self.assertTrue(frames)
        return frames

    def check_encoder(self, name):
        if subprocess.run(["gst-inspect-1.0", name], capture_output=True).returncode:
            self.skipTest(f"{name} unavailable")
        use_jpegenc = name == "jpegenc"
        moving = self.capture(320, 24, 85, use_jpegenc, "snow")
        self.assertLess(len(moving), 10)
        for size, tables, sampling in moving:
            self.assertEqual(size, (320, 180))
            self.assertEqual(tables, moving[0][1])
            self.assertEqual(len(set(sampling)), 1)
        still = self.capture(1920, 60, 85, use_jpegenc, "black", source_fps=15)
        self.assertEqual(len(still), 10)
        self.assertEqual(still[0][0], (640, 360))
        self.assertEqual(still[0][1], moving[0][1])
        reduced = self.capture(320, 24, 58, use_jpegenc, "snow")
        self.assertNotEqual(reduced[0][1], moving[0][1])

    def test_libav(self):
        self.check_encoder("avenc_mjpeg")

    def test_jpegenc(self):
        self.check_encoder("jpegenc")


if __name__ == "__main__":
    unittest.main()
