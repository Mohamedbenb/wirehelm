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

BRIDGE = Path(__file__).resolve().parents[1] / "scripts/firefox-private-session/bridge.py"
spec = importlib.util.spec_from_file_location("firefox_private_bridge", BRIDGE)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class FirefoxPrivateTabsTest(unittest.TestCase):
    def test_backup_survives_native_host_restart_without_disclosing_urls(self):
        synthetic = {"urls": ["https://example.test/search?q=synthetic-query", "about:blank"], "active": 1}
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
            bridge.write_frame(host.stdin, {"status": "captured", "session": synthetic})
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
            self.assertEqual(bridge.read_frame(host.stdout), {"action": "restore", "session": synthetic})
            bridge.write_frame(host.stdin, {"status": "restored"})
            self.assertEqual(response(restoring), b"restored\n")
            host.stdin.close()
            self.assertEqual(host.wait(timeout=4), 0)
            self.assertEqual(json.loads(response(library("list")))["sessions"], [older, legacy])


if __name__ == "__main__":
    unittest.main()
