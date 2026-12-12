"""Exercise the local protocol using a fake Firefox and an isolated home."""

import base64
import importlib.util
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

BRIDGE = Path(__file__).resolve().parents[1] / "scripts/firefox-private-session/bridge.py"
spec = importlib.util.spec_from_file_location("firefox_private_bridge", BRIDGE)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class FirefoxPrivateTabsTest(unittest.TestCase):
    def test_counts_without_key_or_capture(self):
        for items in [[], [{"id": 5, "tabCount": 2}], [{"id": 1, "tabCount": 1}, {"id": 5, "tabCount": 2}]]:
            reply = {"status": "windows", "windows": [dict(x, url="private") for x in items]}
            with patch.object(bridge, "exchange", return_value=reply) as call:
                result = bridge.handle({"action": "windows"}, None, None)
                self.assertEqual(result, {"status": "windows", "windows": items})
                call.assert_called_once_with(None, None, {"action": "windows"})
        self.assertEqual(bridge.window_counts({"status":"windows", "windows":items*2}), {"status":"failed"})

    def test_mixed_counts_sanitize_both_groups_and_advertise_capabilities(self):
        reply = {
            "status": "windows",
            "windows": [{"id": 7, "tabCount": 2, "title": "ignored"}],
            "regularWindows": [{"id": 8, "tabCount": 4, "url": "ignored"}],
            "protocol": {"version": 1, "linkScopes": ["regular", "private", "unknown"]},
        }
        self.assertEqual(bridge.window_counts(reply), {
            "status": "windows", "windows": [{"id": 7, "tabCount": 2}],
            "regularWindows": [{"id": 8, "tabCount": 4}],
            "protocol": {"version": 1, "linkScopes": ["regular", "private"]},
        })
        self.assertEqual(bridge.window_counts(reply | {"regularWindows": reply["windows"]}),
                         {"status": "failed"})
        self.assertEqual(bridge.open_tab_request({"url": "https://example.test", "scope": "regular"}),
                         {"action": "openScopedTab", "url": "https://example.test", "scope": "regular"})

    def test_open_tab_returns_status_only_without_reading_the_vault(self):
        request = {"action": "open_tab", "url": "https://example.test/search?q=" + "x" * 20000,
                   "windowId": 2, "expectedCount": 3}
        with patch.object(bridge, "exchange", return_value={"status": "tab_opened", "url": "private"}) as call:
            self.assertEqual(bridge.handle(request, None, None), {"status": "tab_opened"})
            call.assert_called_once_with(None, None, request | {"action": "openTab"})
        for url in ["file:///tmp/private", "javascript:alert(1)", "https://name:secret@example.test/"]:
            with self.assertRaisesRegex(bridge.StatusError, "invalid_link"):
                bridge.open_tab_request(request | {"url": url})
        with self.assertRaisesRegex(bridge.StatusError, "invalid_link"):
            bridge.open_tab_request(request | {"url": "https://example.test/" + "x" * bridge.MAX_LINK_BYTES})

    def test_regular_backup_stays_separate_and_restores_only_in_regular_mode(self):
        password = bytes(range(32))
        wire_key = base64.b64encode(password).decode()
        session = {"urls": ["https://example.test"], "active": 0}
        save = {
            "action": "sessions", "operation": "save_regular", "password": wire_key,
            "windowId": 4, "expectedCount": 1,
        }
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(bridge, "snapshot_file", return_value=Path(folder) / "legacy.enc"):
                bridge.session_library("save", {}, password, session)
                with patch.object(bridge, "exchange", return_value={
                    "status": "captured", "session": session,
                }) as call:
                    reply = bridge.handle(save, None, None)
                    call.assert_called_once_with(None, None, {
                        "action": "saveRegular", "windowId": 4, "expectedCount": 1,
                    })
                regular, private = reply["sessions"]
                self.assertEqual(regular["scope"], "regular")
                self.assertNotIn("scope", private)
                self.assertNotIn("urls", regular)
                request = save | {"operation": "restore_regular", "id": regular["id"]}
                with patch.object(bridge, "exchange", return_value={"status": "restored"}) as call:
                    self.assertEqual(bridge.handle(request, None, None), {"status": "restored"})
                    call.assert_called_once_with(None, None, {"action": "restoreRegular", "session": session})
                with patch.object(bridge, "exchange") as call:
                    with self.assertRaisesRegex(bridge.StatusError, "addon_update"):
                        bridge.handle(request | {"operation": "restore"}, None, None)
                    call.assert_not_called()

    def test_failed_save_never_requests_window_close(self):
        request = {
            "action": "sessions",
            "operation": "save",
            "password": base64.b64encode(bytes(range(32))).decode(),
            "closeAfterSave": True,
        }
        with (patch.object(bridge, "capture", return_value={
                  "status": "captured", "session": {}, "closeToken": "token",
              }),
              patch.object(bridge, "session_library", side_effect=OSError("disk full")),
              patch.object(bridge, "close_saved_window") as close):
            with self.assertRaises(OSError):
                bridge.handle(request, None, None)
            close.assert_not_called()

    def test_backup_survives_native_host_restart_without_disclosing_urls(self):
        synthetic = {"urls": ["https://example.test/search?q=synthetic-query", "about:blank"], "active": 1}
        legacy_snapshot = {"urls": ["https://example.test/legacy"], "active": 0}
        password = b"synthetic test passphrase"
        biometric_key = base64.b64encode(bytes(range(32)))
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            env = os.environ | {"HOME": folder, "XDG_RUNTIME_DIR": folder}
            socket = home / "wirehelm-firefox/bridge.sock"

            def start_host():
                host = subprocess.Popen([sys.executable, str(BRIDGE), "serve"], env=env,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE)

                def cleanup():
                    if host.poll() is None:
                        host.terminate()
                        host.wait(timeout=4)
                    host.stdin.close()
                    host.stdout.close()

                self.addCleanup(cleanup)
                for _ in range(100):
                    if socket.is_socket():
                        return host
                    time.sleep(0.01)
                self.fail("Native socket did not start")

            def command(action, phrase):
                process = subprocess.Popen([sys.executable, str(BRIDGE), action], env=env,
                                           stdin=subprocess.PIPE, stdout=subprocess.PIPE)
                process.stdin.write(phrase)
                process.stdin.close()
                return process

            def response(process):
                self.assertEqual(process.wait(timeout=8), 0)
                with process.stdout as output:
                    return output.read()

            def library(operation, **fields):
                request = {"operation": operation, "password": biometric_key.decode(), **fields}
                return command("sessions", json.dumps(request).encode())

            host = start_host()
            saving = command("save", password)
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "save"})
            bridge.write_frame(host.stdin, {"status": "captured", "session": synthetic})
            self.assertEqual(response(saving), b"saved\n")
            archive = home / ".local/share/wirehelm/firefox-private-tabs.enc"
            self.assertEqual(archive.stat().st_mode & 0o777, 0o600)
            encrypted = archive.read_bytes()
            self.assertNotIn(b"synthetic-query", encrypted)

            invalid = command("save", password)
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "save"})
            bridge.write_frame(host.stdin, {"status": "captured", "session": {
                "urls": ["file:///dummy"], "active": 0,
            }})
            self.assertEqual(response(invalid), b"unsupported_tabs\n")
            self.assertEqual(archive.read_bytes(), encrypted)

            biometric = command("save-biometric", biometric_key)
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "save"})
            bridge.write_frame(host.stdin, {"status": "captured", "session": legacy_snapshot})
            self.assertEqual(response(biometric), b"saved\n")
            self.assertTrue(archive.with_name("firefox-private-tabs-biometric.enc").exists())
            self.assertEqual(archive.read_bytes(), encrypted)
            host.stdin.close()
            self.assertEqual(host.wait(timeout=4), 0)

            host = start_host()
            self.assertEqual(response(command("restore", b"incorrect passphrase")), b"wrong_passphrase\n")
            self.assertFalse(select.select([host.stdout], [], [], 0)[0])
            restoring = command("restore", password)
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "restore", "session": synthetic})
            bridge.write_frame(host.stdin, {"status": "restored"})
            self.assertEqual(response(restoring), b"restored\n")

            listed = json.loads(response(library("list")))
            self.assertEqual([entry["id"] for entry in listed["sessions"]], ["legacy"])
            snapshots = [synthetic, {"urls": ["https://example.test/second"], "active": 0}]
            for name, snapshot in zip(("First backup", "Second backup"), snapshots):
                saving = library("save", name=name)
                self.assertTrue(select.select([host.stdout], [], [], 4)[0])
                self.assertEqual(bridge.read_frame(host.stdout), {"action": "save"})
                bridge.write_frame(host.stdin, {"status": "captured", "session": snapshot})
                self.assertEqual(json.loads(response(saving))["status"], "saved")
            listed = json.loads(response(library("list")))
            newer, older, legacy = listed["sessions"]
            self.assertEqual([item["name"] for item in listed["sessions"]],
                             ["Second backup", "First backup", "Previous backup"])
            self.assertTrue(all(set(item) == {"id", "name", "savedAt"} for item in listed["sessions"]))
            vault = archive.with_name("firefox-private-tabs-library.enc")
            self.assertNotIn(b"First backup", vault.read_bytes())
            self.assertNotIn(b"synthetic-query", vault.read_bytes())
            self.assertEqual(vault.stat().st_mode & 0o777, 0o600)

            matching = library("save", name="Duplicate", closeAfterSave=True)
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "save", "closeAfterSave": True})
            bridge.write_frame(host.stdin, {"status": "captured", "session": synthetic | {"active": 0},
                                           "closeToken": "synthetic-window-token"})
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout),
                             {"action": "closeSavedWindow", "token": "synthetic-window-token"})
            bridge.write_frame(host.stdin, {"status": "closed"})
            self.assertEqual(json.loads(response(matching)), {
                "status": "already_saved", "closeStatus": "closed", "sessions": [newer, older, legacy],
            })

            choosing = library("save", chooseWindow=True)
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "save", "chooseWindow": True})
            windows = [{"id": 3, "tabCount": 1}, {"id": 8, "tabCount": 9}]
            bridge.write_frame(host.stdin, {"status": "choose_private_window",
                                           "windows": [windows[0] | {"title": "Synthetic"}, windows[1]]})
            self.assertEqual(json.loads(response(choosing)),
                             {"status": "choose_private_window", "windows": windows})

            matching_legacy = library("save")
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "save"})
            bridge.write_frame(host.stdin, {"status": "captured", "session": legacy_snapshot})
            self.assertEqual(json.loads(response(matching_legacy)), {
                "status": "already_saved", "sessions": [newer, older, legacy],
            })

            fresh = {"urls": ["https://example.test/fresh"], "active": 0}
            saving = library("save", name="Save and close", closeAfterSave=True)
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "save", "closeAfterSave": True})
            bridge.write_frame(host.stdin, {"status": "captured", "session": fresh, "closeToken": "new-token"})
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "closeSavedWindow", "token": "new-token"})
            self.assertEqual(bridge.load_encrypted(vault, bytes(range(32)), bridge.MAX_VAULT)[0]["session"], fresh)
            bridge.write_frame(host.stdin, {"status": "window_changed"})
            saved = json.loads(response(saving))
            self.assertEqual((saved["status"], saved["closeStatus"]), ("saved", "window_changed"))
            self.assertEqual(json.loads(response(library("delete", id=saved["sessions"][0]["id"])))["status"],
                             "deleted")

            older["name"] = "Renamed earlier backup"
            renamed = json.loads(response(library("rename", id=older["id"], name=older["name"])))
            self.assertEqual(renamed, {"status": "renamed", "sessions": [newer, older, legacy]})
            self.assertNotIn(older["name"].encode(), vault.read_bytes())
            legacy_file = archive.with_name("firefox-private-tabs-biometric.enc")
            encrypted_legacy = legacy_file.read_bytes()
            legacy["name"] = "Renamed previous backup"
            renamed_legacy = json.loads(response(library("rename", id="legacy", name=legacy["name"])))
            self.assertEqual(renamed_legacy, {"status": "renamed", "sessions": [newer, older, legacy]})
            self.assertEqual(legacy_file.read_bytes(), encrypted_legacy)

            restoring = library("restore", id=older["id"])
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "restore", "session": synthetic})
            bridge.write_frame(host.stdin, {"status": "restored"})
            self.assertEqual(json.loads(response(restoring)), {"status": "restored"})
            deleted = json.loads(response(library("delete", id=newer["id"])))
            self.assertEqual(deleted, {"status": "deleted", "sessions": [older, legacy]})
            self.assertEqual(json.loads(response(library("delete", id=newer["id"]))),
                             {"status": "backup_missing"})

            restoring = command("restore-biometric", biometric_key)
            self.assertTrue(select.select([host.stdout], [], [], 4)[0])
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "restore", "session": legacy_snapshot})
            bridge.write_frame(host.stdin, {"status": "restored"})
            self.assertEqual(response(restoring), b"restored\n")
            host.stdin.close()
            self.assertEqual(host.wait(timeout=4), 0)
            self.assertEqual(json.loads(response(library("list")))["sessions"], [older, legacy])


if __name__ == "__main__":
    unittest.main()
