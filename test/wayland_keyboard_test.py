"""Exercise the event sequence without a desktop connection or user clipboard."""
import importlib.util
import shutil
import subprocess
from pathlib import Path
import unittest
from unittest.mock import Mock, call, patch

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
        self.desktop.administrator_keycodes = Mock(return_value=[(42, 16), (28,)])
        self.desktop.check_administrator_window = Mock(return_value="prompt-a")
        self.desktop.keyboard({"verifyAdministratorPrompt": True})
        with patch.object(wayland.time, "sleep"):
            self.desktop.keyboard({"administratorPassword": "A"})
        self.assertEqual(self.events.notify.call_args_list, [
            call("NotifyKeyboardKeycode", "iu", 42, 1),
            call("NotifyKeyboardKeycode", "iu", 16, 1),
            call("NotifyKeyboardKeycode", "iu", 16, 0),
            call("NotifyKeyboardKeycode", "iu", 42, 0),
            call("NotifyKeyboardKeycode", "iu", 28, 1),
            call("NotifyKeyboardKeycode", "iu", 28, 0),
        ])
        self.events.bus.call_sync.assert_not_called()

    @unittest.skipUnless(shutil.which("xkbcli"), "Requires XKB tooling")
    def test_french_azerty_maps_letters_digits_altgr_and_enter(self):
        keymap = subprocess.check_output([
            "xkbcli", "compile-keymap", "--format", "1",
            "--layout", "fr", "--variant", "azerty",
        ])
        self.assertEqual(wayland.password_keycodes(keymap, 0, "aA0@"), [
            (16,), (42, 16), (42, 11), (100, 11), (28,),
        ])

    def test_changed_prompt_rejects_password_without_typing(self):
        self.desktop.administrator_keycodes = Mock()
        self.desktop.check_administrator_window = Mock(side_effect=["prompt-a", "prompt-b"])
        self.desktop.keyboard({"verifyAdministratorPrompt": True})
        with self.assertRaises(wayland.AdministratorPromptError):
            self.desktop.keyboard({"administratorPassword": "x"})
        self.desktop.administrator_keycodes.assert_not_called()
        self.events.notify.assert_not_called()
        self.assertIsNone(self.desktop.administrator_window)

    def test_focus_loss_after_typing_skips_enter(self):
        self.desktop.administrator_keycodes = Mock(return_value=[(45,), (28,)])
        self.desktop.check_administrator_window = Mock(side_effect=["prompt-a", "prompt-a", "prompt-a", None])
        self.desktop.keyboard({"verifyAdministratorPrompt": True})
        with patch.object(wayland.time, "sleep"), self.assertRaises(wayland.AdministratorPromptError):
            self.desktop.keyboard({"administratorPassword": "x"})
        self.assertEqual(self.events.notify.call_args_list, [
            call("NotifyKeyboardKeycode", "iu", 45, 1),
            call("NotifyKeyboardKeycode", "iu", 45, 0),
        ])

    def test_invalid_password_is_rejected_before_typing(self):
        for value in ("", "a\n", "a\t", "x" * 257):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.desktop.keyboard({"administratorPassword": value})
        self.events.notify.assert_not_called()
        self.events.bus.call_sync.assert_not_called()


if __name__ == "__main__":
    unittest.main()
