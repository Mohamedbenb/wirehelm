"""Check the physical greeter boundaries without opening input devices."""

import importlib.util
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch

script = Path(__file__).resolve().parents[1] / "scripts/plasma-login/sign-in.py"
spec = importlib.util.spec_from_file_location("sign_in", script)
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)
GREETER = {"Name": "plasmalogin", "User": "957", "Class": "greeter", "Type": "wayland",
           "Service": "plasmalogin-greeter", "Seat": "seat0", "Remote": "no", "Active": "yes"}
DESKTOP = {**GREETER, "Class": "user", "User": "1000"}


class FirstSignInTest(unittest.TestCase):
    def setUp(self):
        accounts = patch.object(helper.pwd, "getpwall", return_value=[
            SimpleNamespace(pw_uid=1000, pw_shell="/bin/bash"),
        ])
        greeter = patch.object(helper.pwd, "getpwnam", return_value=SimpleNamespace(pw_uid=957))
        for mock in (accounts, greeter):
            mock.start()
            self.addCleanup(mock.stop)

    def test_desktop_does_not_send_input(self):
        with patch.object(helper, "active_session", return_value=("4", DESKTOP)), \
                patch.object(helper, "GreeterInput") as keyboard:
            self.assertEqual(helper.sign_in({"action": "probe"}, 1000), "already-signed-in")
            keyboard.assert_not_called()

    def test_wrong_greeter_or_session_refuses_input(self):
        request = {"action": "sign-in", "session": "c1", "password": "dummy"}
        with patch.object(helper, "active_session", return_value=("c2", GREETER)), \
                patch.object(helper, "GreeterInput") as keyboard:
            self.assertEqual(helper.sign_in(request, 1000), "screen-changed")
            keyboard.assert_not_called()

    def test_focus_failure_does_not_press_enter(self):
        self.enterContext(patch.object(helper, "dismiss_idle_cover", return_value=True))
        keyboard = MagicMock()
        request = {"action": "sign-in", "session": "c1", "password": "dummy"}
        with patch.object(helper, "active_session", return_value=("c1", GREETER)), \
                patch.object(helper, "GreeterInput", return_value=keyboard), \
                patch.object(helper.time, "sleep"), \
                patch.object(helper, "call_greeter", return_value="password-field-unavailable"):
            self.assertEqual(helper.sign_in(request, 1000), "password-field-unavailable")
            keyboard.__enter__.return_value.press_enter.assert_not_called()

    def test_success_confirms_the_requested_physical_user_session(self):
        self.enterContext(patch.object(helper, "dismiss_idle_cover", return_value=True))
        keyboard = MagicMock()
        request = {"action": "sign-in", "session": "c1", "password": "dummy"}
        with patch.object(helper, "active_session", side_effect=[
            ("c1", GREETER), ("c1", GREETER), ("c1", GREETER), ("4", DESKTOP),
        ]), patch.object(helper, "GreeterInput", return_value=keyboard), \
                patch.object(helper.time, "sleep"), \
                patch.object(helper, "call_greeter", return_value="ready"):
            self.assertEqual(helper.sign_in(request, 1000), "signed-in")
            keyboard.__enter__.return_value.press_enter.assert_called_once_with()

    def test_accessibility_submission_does_not_also_press_enter(self):
        self.enterContext(patch.object(helper, "dismiss_idle_cover", return_value=True))
        keyboard = MagicMock()
        request = {"action": "sign-in", "session": "c1", "password": "dummy"}
        with patch.object(helper, "active_session", side_effect=[
            ("c1", GREETER), ("c1", GREETER), ("4", DESKTOP),
        ]), patch.object(helper, "GreeterInput", return_value=keyboard), \
                patch.object(helper.time, "sleep"), \
                patch.object(helper, "call_greeter", return_value="submitted"):
            self.assertEqual(helper.sign_in(request, 1000), "signed-in")
            keyboard.__enter__.return_value.press_enter.assert_not_called()

    def test_pointer_stops_when_the_physical_seat_changes(self):
        pointer = MagicMock()
        node = pointer.__enter__.return_value
        with patch.object(helper, "GreeterInput", return_value=pointer), \
                patch.object(helper, "still_at_greeter", side_effect=[True, False]), \
                patch.object(helper.time, "sleep"):
            self.assertFalse(helper.dismiss_idle_cover("c1"))
            node.emit.assert_called_once_with(2, 0, 12)


if __name__ == "__main__":
    unittest.main()
