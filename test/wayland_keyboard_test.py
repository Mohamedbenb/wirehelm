"""Exercise the event sequence without a desktop connection or user clipboard."""
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import Mock, call

worker = Path(__file__).resolve().parents[1] / "assets/desktop/wayland.py"
spec = importlib.util.spec_from_file_location("wayland", worker)
wayland = importlib.util.module_from_spec(spec)
try:
    spec.loader.exec_module(wayland)
except ImportError:
    wayland = None


@unittest.skipUnless(wayland, "Requires PyGObject")
class WaylandKeyboardTest(unittest.TestCase):
    def setUp(self):
        self.desktop = wayland.Desktop.__new__(wayland.Desktop)
        self.events = Mock()
        self.desktop.bus = self.events.bus
        self.desktop.notify = self.events.notify

    def test_send_text_sets_clipboard_then_pastes_once(self):
        self.desktop.keyboard({"text": "café\nsecond line"})
        message = self.events.bus.call_sync.call_args.args
        self.assertEqual(message[3], "setClipboardContents")
        self.assertEqual(message[4].unpack(), ("café\nsecond line",))
        self.assertEqual(self.events.mock_calls[0][0], "bus.call_sync")
        self.assertEqual(self.events.notify.call_args_list, [
            call("NotifyKeyboardKeycode", "iu", 42, 1),
            call("NotifyKeyboardKeycode", "iu", 110, 1),
            call("NotifyKeyboardKeycode", "iu", 110, 0),
            call("NotifyKeyboardKeycode", "iu", 42, 0),
        ])

    def test_failed_insert_releases_shift_without_retrying_paste(self):
        self.events.notify.side_effect = [None, OSError("connection lost"), None]
        with self.assertRaises(OSError):
            self.desktop.keyboard({"text": "example"})
        self.assertEqual(self.events.notify.call_args_list[-1], call("NotifyKeyboardKeycode", "iu", 42, 0))
        self.assertEqual(self.events.notify.call_count, 3)

    def test_terminal_alternative_uses_its_own_shortcut(self):
        self.desktop.chord = Mock()
        self.desktop.keyboard({"text": "sample", "terminalPaste": True})
        self.desktop.chord.assert_called_once_with("ctrl+shift+v")


if __name__ == "__main__":
    unittest.main()
