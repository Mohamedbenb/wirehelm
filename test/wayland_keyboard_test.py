"""Exercise the event sequence without a desktop connection or user clipboard."""
import importlib.util
import ctypes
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
        self.desktop.administrator_window = None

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

    def test_password_submits_the_same_administrator_prompt(self):
        self.desktop.keymap = ctypes.CDLL("libxkbcommon.so.0")
        self.desktop.keymap.xkb_utf32_to_keysym.argtypes = (ctypes.c_uint32,)
        self.desktop.keymap.xkb_utf32_to_keysym.restype = ctypes.c_uint32
        self.desktop.keymap.xkb_keysym_from_name.argtypes = (ctypes.c_char_p, ctypes.c_int)
        self.desktop.keymap.xkb_keysym_from_name.restype = ctypes.c_uint32
        self.desktop.check_administrator_window = Mock(return_value="prompt-a")
        self.desktop.keyboard({"verifyAdministratorPrompt": True})
        self.desktop.keyboard({"administratorPassword": "Aa+ é"})
        expected = []
        for char in "Aa+ é":
            expected.extend([
                call("NotifyKeyboardKeysym", "iu", ord(char), 1),
                call("NotifyKeyboardKeysym", "iu", ord(char), 0),
            ])
        expected.extend([
            call("NotifyKeyboardKeysym", "iu", 0xFF0D, 1),
            call("NotifyKeyboardKeysym", "iu", 0xFF0D, 0),
        ])
        self.assertEqual(self.events.notify.call_args_list, expected)
        self.events.bus.call_sync.assert_not_called()

    def test_changed_prompt_rejects_password_without_typing(self):
        self.desktop.keymap = Mock()
        self.desktop.keymap.xkb_utf32_to_keysym.return_value = ord("x")
        self.desktop.check_administrator_window = Mock(side_effect=["prompt-a", "prompt-b"])
        self.desktop.keyboard({"verifyAdministratorPrompt": True})
        with self.assertRaises(wayland.AdministratorPromptError):
            self.desktop.keyboard({"administratorPassword": "x"})
        self.events.notify.assert_not_called()
        self.assertIsNone(self.desktop.administrator_window)

    def test_focus_loss_after_typing_skips_enter(self):
        self.desktop.keymap = Mock()
        self.desktop.keymap.xkb_utf32_to_keysym.return_value = ord("x")
        self.desktop.chord = Mock()
        self.desktop.check_administrator_window = Mock(side_effect=["prompt-a", "prompt-a", None])
        self.desktop.keyboard({"verifyAdministratorPrompt": True})
        with self.assertRaises(wayland.AdministratorPromptError):
            self.desktop.keyboard({"administratorPassword": "x"})
        self.assertEqual(self.events.notify.call_count, 2)
        self.desktop.chord.assert_not_called()

    def test_invalid_password_is_rejected_before_typing(self):
        for value in ("", "a\n", "a\t", "x" * 257):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.desktop.keyboard({"administratorPassword": value})
        self.events.notify.assert_not_called()
        self.events.bus.call_sync.assert_not_called()


if __name__ == "__main__":
    unittest.main()
