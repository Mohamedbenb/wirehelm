import hashlib
from pathlib import Path
import shlex
import tempfile
from types import SimpleNamespace
import subprocess
import unittest
from unittest.mock import Mock, patch

from scripts import deploy_android as runner


class DeploymentTest(unittest.TestCase):
    def setUp(self):
        self.run = Mock()
        self.run.install_attempts = []
        self.args = SimpleNamespace(remote_adb="test.example:5555", pixel_serial="pixel",
                                    local_adb=None, remote_only=False)
        self.apk = Path("update.apk")
        self.digest = "a" * 64

    def install(self):
        return runner.install(self.run, self.args, self.apk, 5, self.digest)

    @patch.object(runner, "stage_remote_apk", return_value=("remote", "/data/local/tmp/update.apk"))
    @patch.object(runner, "verify_installed", return_value=True)
    @patch.object(runner, "installed_code", return_value=4)
    @patch.object(runner, "probe_transport", side_effect=[None, "remote", "remote"])
    def test_unavailable_local_falls_back_to_remote(self, probe, version, verify, stage):
        self.run.adb.side_effect = [subprocess.CompletedProcess([], 0, "Success"), None]
        self.assertEqual(self.install(), "Remote ADB")
        self.run.adb.assert_any_call("shell", "pm", "install", "-r", "/data/local/tmp/update.apk",
                                     serial="remote", timeout=100)

    @patch.object(runner, "stage_remote_apk", return_value=("remote", "/data/local/tmp/update.apk"))
    @patch.object(runner, "verify_installed", return_value=True)
    @patch.object(runner, "installed_code", return_value=4)
    @patch.object(runner, "probe_transport", side_effect=[None, "remote", "remote"])
    def test_failed_installer_checks_new_apk_on_reconnection(self, probe, version, verify, stage):
        self.run.adb.side_effect = [subprocess.CompletedProcess([], 1, "device offline"), None]
        self.assertEqual(self.install(), "Remote ADB")
        self.assertEqual(sum(c.args[:3] == ("shell", "pm", "install") for c in self.run.adb.call_args_list), 1)
        verify.assert_called_once_with(self.run, "remote", 5, self.digest)

    @patch.object(runner, "verify_installed", return_value=True)
    @patch.object(runner, "installed_code", return_value=5)
    @patch.object(runner, "probe_transport", return_value="local")
    def test_matching_installed_release_is_not_reinstalled(self, probe, version, verify):
        self.assertEqual(self.install(), "local wireless ADB")
        self.run.adb.assert_not_called()

    @patch.object(runner, "verify_installed", return_value=False)
    @patch.object(runner, "installed_code", return_value=5)
    @patch.object(runner, "probe_transport", return_value="local")
    def test_different_build_with_same_version_is_blocked(self, probe, version, verify):
        with self.assertRaisesRegex(runner.PipelineError, "Same build number"):
            self.install()
        self.run.adb.assert_not_called()

    @patch.object(runner, "installed_code", return_value=6)
    @patch.object(runner, "probe_transport", return_value="local")
    def test_downgrade_is_blocked(self, probe, version):
        with self.assertRaisesRegex(runner.PipelineError, "Downgrade skipped"):
            self.install()
        self.run.adb.assert_not_called()

    @patch.object(runner, "verify_installed", return_value=True)
    @patch.object(runner, "installed_code", return_value=5)
    @patch.object(runner, "probe_transport", return_value="remote")
    def test_remote_only_skips_local_probing(self, probe, version, verify):
        self.args.remote_only = True
        self.assertEqual(self.install(), "Remote ADB")
        probe.assert_called_once_with(self.run, self.args, True)
        self.run.adb.assert_called_once_with("shell", "rm", "-rf", runner.remote_stage_dir(self.digest),
                                             serial="remote")

    def test_only_missing_parts_are_uploaded(self):
        good = hashlib.sha256(b"one").hexdigest()
        next_hash = hashlib.sha256(b"two").hexdigest()
        self.run.adb.return_value = subprocess.CompletedProcess([], 0, "")
        with tempfile.TemporaryDirectory() as folder:
            apk = Path(folder) / "release.apk"
            apk.write_bytes(b"onetwo")
            replies = [None, good, None, next_hash, self.digest]
            with patch.object(runner, "REMOTE_PART_BYTES", 3), patch.object(runner, "remote_hash", side_effect=replies):
                self.assertEqual(runner.stage_remote_apk(self.run, self.args, "remote", apk, self.digest),
                                 ("remote", f"{runner.remote_stage_dir(self.digest)}/update.apk"))
        uploads = [call for call in self.run.adb.call_args_list if call.args[0] == "push"]
        self.assertEqual(len(uploads), 1)
        self.assertTrue(uploads[0].args[2].endswith("/part-001"))

    def test_cold_gradle_cache_runs_redmi_jvm_suite(self):
        self.run.command.return_value = subprocess.CompletedProcess([], 1, "No cached version")
        from contextlib import nullcontext
        self.run.stage.return_value = nullcontext()
        runner.native_test(self.run, ["gradle", "--offline"], ":app:testDebugUnitTest",
                           "com.example.remote_control.RedmiBudsProtocolTest")
        self.assertEqual(self.run.command.call_args.args[0][-1], "test.redmi_jvm_test")

    def test_failing_gradle_assertion_is_not_masked(self):
        self.run.command.return_value = subprocess.CompletedProcess([], 1, "AssertionError")
        with self.assertRaisesRegex(runner.PipelineError, "Gradle unit test failed"):
            runner.native_test(self.run, ["gradle"], ":app:testDebugUnitTest",
                               "com.example.remote_control.RedmiBudsProtocolTest")

    def test_wrong_pixel_is_ignored(self):
        self.run.adb.side_effect = [
            subprocess.CompletedProcess([], 0, "adb-other._adb-tls-connect._tcp device\n"),
            subprocess.CompletedProcess([], 0, "other\n"),
        ]
        self.assertEqual(list(runner.eligible(self.run, "pixel")), [])

    @patch.object(runner, "probe_transport", return_value="local")
    def test_hook_probe_quotes_xml_pattern_for_root_shell(self, _probe):
        self.args.hook_version = 207
        with tempfile.TemporaryDirectory() as folder:
            report = Path(folder) / "local_customization_v1.xml"
            report.write_text(
                '<string name="hookVersion">207</string>\n'
                '<int name="hookPid" value="123" />\n'
                '<int name="hookBoot" value="79" />\n'
                '<string name="hookState">active</string>\n'
            )

            def adb(_shell, command, *args, serial):
                if command in {"pidof", "settings"}:
                    return subprocess.CompletedProcess([], 0, "123" if command == "pidof" else "79")
                syntax = shlex.split(command)
                self.assertEqual(syntax[:2], ["su", "-c"])
                preferences = f"/data/user_de/0/{runner.PACKAGE}/shared_prefs/{report.name}"
                return subprocess.run(
                    ["sh", "-c", syntax[2].replace(preferences, shlex.quote(str(report)))],
                    capture_output=True, text=True,
                )

            self.run.adb.side_effect = adb
            runner.verify_hook(self.run, self.args)
            self.assertEqual(self.run.hook, "verified version 207 (active)")


if __name__ == "__main__":
    unittest.main()
