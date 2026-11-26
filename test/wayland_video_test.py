"""Exercise the production encoder using moving test frames, without a desktop grant."""
from contextlib import ExitStack
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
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
                   "is-live=true", f"pattern={pattern}", "!", "capsfilter", "caps=video/x-raw,format=I420,"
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

    def test_pipewire_geometry_negotiation(self):
        for binary in ("pipewire", "wireplumber", "pw-dump"):
            if not shutil.which(binary):
                self.skipTest(f"{binary} unavailable")

        def installed(element):
            return subprocess.run(["gst-inspect-1.0", element], capture_output=True).returncode == 0

        if not all(installed(element) for element in ("pipewiresrc", "pipewiresink")):
            self.skipTest("PipeWire GStreamer elements unavailable")
        use_jpegenc = installed("jpegenc")
        if not use_jpegenc and not installed("avenc_mjpeg"):
            self.skipTest("No supported JPEG encoder")

        with tempfile.TemporaryDirectory() as directory, ExitStack() as services:
            # The policy-only instance links generated frames without connecting
            # to the user's desktop, devices, or session bus.
            env = {**os.environ, "XDG_RUNTIME_DIR": directory, "PIPEWIRE_RUNTIME_DIR": directory,
                   "XDG_CONFIG_HOME": directory, "XDG_STATE_HOME": directory, "PIPEWIRE_REMOTE": "pipewire-0",
                   "DBUS_SESSION_BUS_ADDRESS": f"unix:path={directory}/no-session-bus"}

            def start(*args):
                proc = subprocess.Popen(args, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

                def stop():
                    proc.terminate()
                    try:
                        proc.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait()
                services.callback(stop)

            start("pipewire")
            socket = Path(directory) / "pipewire-0"
            deadline = time.monotonic() + 5
            while not socket.exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue(socket.exists(), "Private PipeWire daemon did not start")
            start("wireplumber", "-p", "policy")
            start("gst-launch-1.0", "-q", "videotestsrc", "is-live=true", "pattern=ball", "!",
                  "video/x-raw,format=BGRx,width=1920,height=1080,framerate=60/1", "!", "pipewiresink",
                  "mode=provide", "stream-properties=props,node.name=wirehelm-test,media.class=Video/Source")
            node = None
            deadline = time.monotonic() + 5
            while node is None and time.monotonic() < deadline:
                result = subprocess.run(["pw-dump"], capture_output=True, env=env, timeout=3, check=True)
                for obj in json.loads(result.stdout):
                    props = obj.get("info", {}).get("props", {})
                    if obj["type"].endswith(":Node") and props.get("node.name") == "wirehelm-test":
                        node = obj["id"]
                        break
                if node is None:
                    time.sleep(0.05)
            self.assertIsNotNone(node, "Generated PipeWire source was unavailable")

            for width, fps, quality, size in ((1920, 24, 85, (1920, 1080)), (1280, 30, 75, (1280, 720)),
                                              (2560, 60, 85, (1920, 1080))):
                with self.subTest(width=width, fps=fps):
                    encoding = wayland.video_encoding(width, fps, quality, use_jpegenc).split()
                    command = ["gst-launch-1.0", "-q", "pipewiresrc", f"path={node}", "do-timestamp=true",
                               "num-buffers=16", "!", *encoding, "!", "fdsink", "fd=1", "sync=false"]
                    result = subprocess.run(command, capture_output=True, env=env, timeout=10)
                    # The regression can emit valid JPEGs before posting a fatal bus error.
                    self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
                    frames = [headers(frame) for frame in result.stdout.split(b"\xff\xd9") if frame]
                    self.assertTrue(frames)
                    self.assertEqual({frame[0] for frame in frames}, {size})

    def test_libav(self):
        self.check_encoder("avenc_mjpeg")

    def test_jpegenc(self):
        self.check_encoder("jpegenc")


if __name__ == "__main__":
    unittest.main()
