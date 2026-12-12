import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[1] / "assets/desktop/plasma_settings.py"
SPEC = importlib.util.spec_from_file_location("plasma_settings", SOURCE)
SETTINGS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SETTINGS)


def screen(scale=1.25):
    return {"id": 2, "name": "HDMI-A-3", "connected": True, "enabled": True,
            "priority": 1, "rotation": 1, "scale": scale,
            "pos": {"x": 0, "y": 0}, "currentModeId": "7",
            "modes": [{"id": "7", "refreshRate": 60, "size": {"width": 1920, "height": 1080}}]}


def request(**overrides):
    return {"id": 2, "name": "HDMI-A-3", "enabled": True, "mode": "7",
            "scale": 1.5, "rotation": 1, "x": 0, "y": 0, **overrides}


def extra_screen(**overrides):
    return screen() | {"id": 3, "name": "DP-1", "priority": 2, **overrides}


def layout(**overrides):
    return {"action": "layout", "layout": "extend", "side": "right",
            "primary": {"id": 2, "name": "HDMI-A-3"},
            "target": {"id": 3, "name": "DP-1"}, **overrides}


class DisplayPresetsTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(patch.dict(os.environ, {
            "XDG_RUNTIME_DIR": directory.name, "XDG_STATE_HOME": directory.name,
        }))
        hdmi = screen()
        dp = extra_screen(pos={"x": -1536, "y": 0}, modes=[
            {"id": "7", "refreshRate": 60, "size": {"width": 1920, "height": 1080}},
            {"id": "8", "refreshRate": 179.999, "size": {"width": 1920, "height": 1080}},
        ])
        self.original = {
            "outputs": [hdmi, dp], "workPanels": [],
            "fonts": SETTINGS.scaled_fonts({role: "" for _, role, _ in SETTINGS.FONT_ROLES}, 12),
        }

    def test_plans_preserve_original_and_reenable_the_gaming_pair(self):
        before = self.original
        watching = SETTINGS.preset_plan("watching", before, before["outputs"])
        self.assertEqual([(o["enabled"], o["priority"], o["scale"])
                          for o in watching["outputs"]], [(True, 1, 1.5), (False, 0, 1.25)])
        self.assertEqual(watching["fonts"]["font"].split(",")[1], "16")
        for name in ("gaming", "work"):
            plan = SETTINGS.preset_plan(name, before, watching["outputs"])
            self.assertEqual([o["priority"] for o in plan["outputs"]], [2, 1])
            self.assertTrue(all(o["enabled"] for o in plan["outputs"]))
            self.assertEqual(plan["outputs"][1]["currentModeId"], "8")
            self.assertEqual(plan["fonts"]["font"].split(",")[1], "10")
            self.assertEqual(plan["workPanels"], ["DP-1", "HDMI-A-3"])
        self.assertEqual(before["fonts"]["font"].split(",")[1], "12")
        self.assertEqual(before["outputs"][1]["currentModeId"], "7")
        with self.assertRaisesRegex(ValueError, "Connect the HDMI display"):
            SETTINGS.preset_plan("watching", before, [before["outputs"][1]])

    def test_transient_kscreen_timeout_retries_the_read(self):
        timeout = subprocess.TimeoutExpired(["kscreen-doctor", "-j"], 6)
        with patch.object(SETTINGS, "run", side_effect=[
            timeout, json.dumps({"outputs": self.original["outputs"]}),
        ]) as run:
            self.assertEqual(SETTINGS.displays(), self.original["outputs"])
            run.assert_called_with("kscreen-doctor", "-j", seconds=8)
        with patch.object(SETTINGS, "run", side_effect=[timeout, timeout]):
            with self.assertRaisesRegex(RuntimeError, "Plasma did not respond"):
                SETTINGS.displays()

    def test_preset_verifies_again_if_first_read_reports_old_layout(self):
        before = self.original["outputs"]
        desired = SETTINGS.preset_plan("gaming", self.original, before)["outputs"]
        with (patch.object(SETTINGS, "displays", side_effect=[before, desired]),
              patch.object(SETTINGS.time, "sleep")):
            self.assertEqual(SETTINGS.wait_for_preset(desired), desired)

    def test_apply_and_save_updates_only_the_selected_preset_with_effective_scale(self):
        original = self.original
        SETTINGS.write_snapshot(SETTINGS.preset_baseline_path(), original)
        before = original["outputs"]
        after = [screen(1.35), before[1]]
        with (patch.object(SETTINGS, "displays", side_effect=[before, after]),
              patch.object(SETTINGS, "apply") as apply,
              patch.object(SETTINGS, "read_fonts", return_value=original["fonts"])):
            reply = SETTINGS.apply_display(request(savePreset="gaming") | {"scale": 1.35})
        apply.assert_called_once_with(["output.2.scale.1.35"])
        self.assertEqual(reply["savedPresets"], ["gaming"])
        self.assertEqual(SETTINGS.preset_overrides_path().stat().st_mode & 0o777, 0o600)
        override = SETTINGS.read_preset_overrides()["gaming"]
        self.assertEqual(override["outputs"][0]["scale"], 1.35)
        self.assertEqual(override["workPanels"], ["HDMI-A-3", "DP-1"])
        self.assertEqual(override["fonts"], original["fonts"])
        self.assertEqual(json.loads(SETTINGS.preset_baseline_path().read_text()), original)
        with (patch.object(SETTINGS, "displays", return_value=after),
              patch.object(SETTINGS, "apply") as apply):
            reset = SETTINGS.manage_preset_override("reset_preset", "gaming")
        apply.assert_not_called()
        self.assertNotIn("savedPresets", reset)
        self.assertFalse(SETTINGS.read_preset_overrides())

    def test_saved_preset_checks_for_missing_active_displays(self):
        self.assertIs(SETTINGS.saved_preset_plan(self.original, self.original["outputs"]), self.original)
        with self.assertRaisesRegex(ValueError, "Connect DP-1"):
            SETTINGS.saved_preset_plan(self.original, self.original["outputs"][:1])

    def test_work_snapshot_is_preserved_and_undo_includes_fonts_and_panels(self):
        with patch.object(SETTINGS, "preset_state", return_value=self.original):
            SETTINGS.display_presets_original()
        path = SETTINGS.preset_baseline_path()
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        work = SETTINGS.preset_plan("work", self.original, self.original["outputs"])
        with (patch.object(SETTINGS, "preset_state", return_value=self.original),
              patch.object(SETTINGS, "restore") as restore,
              patch.object(SETTINGS, "write_fonts") as fonts,
              patch.object(SETTINGS, "set_work_panels") as panels,
              patch.object(SETTINGS, "displays", side_effect=[work["outputs"], work["outputs"],
                                                            self.original["outputs"]]),
              patch.object(SETTINGS, "read_fonts", return_value=work["fonts"])):
            result = SETTINGS.apply_preset("work")
            restore.assert_called_with(work["outputs"])
            fonts.assert_called_with(self.original["fonts"], work["fonts"])
            panels.assert_called_with(["DP-1", "HDMI-A-3"])
            SETTINGS.restore_display(result["restoreToken"])
            restore.assert_called_with(self.original["outputs"])
            fonts.assert_called_with(work["fonts"], self.original["fonts"])
            panels.assert_called_with([])

    @unittest.skipUnless(shutil.which("node"), "JavaScript runtime unavailable")
    def test_work_script_reuses_original_taskbar_and_removes_only_its_own_panel(self):
        scripts = []

        def record(script):
            scripts.append(SETTINGS.PANEL_SCRIPT + script)
            return "ok"

        with patch.object(SETTINGS, "evaluate_plasma", side_effect=record):
            SETTINGS.set_work_panels(["DP-1", "HDMI-A-3"])
            SETTINGS.set_work_panels([])

        subprocess.run(["node", "-e", """
const assert = require('node:assert/strict');
const vm = require('node:vm');
const [work, verify, clear] = JSON.parse(require('node:fs').readFileSync(0, 'utf8'));
const panels = [], screens = {'DP-1': 0, 'HDMI-A-3': 1};
let result;
function Panel() {
    const widgets = [], config = {};
    const panel = {
        screen: 0, widgets: () => widgets,
        readConfig: (key, fallback) => config[key] ?? fallback,
        writeConfig: (key, value) => { config[key] = value; },
        addWidget: type => {
            const widget = {type, writeConfig: (key, value) => { widget[key] = value; }};
            widgets.push(widget);
            return widget;
        },
        remove: () => panels.splice(panels.indexOf(panel), 1),
    };
    panels.push(panel);
    return panel;
}
const original = new Panel;
original.addWidget('org.kde.plasma.icontasks');
original.addWidget('org.kde.plasma.digitalclock');
function evaluate(script) {
    vm.runInNewContext(script, {Panel, panels: () => panels.slice(),
        print: value => {result = value;}, screenForConnector: output => screens[output] ?? -1});
}
evaluate(work);
assert.equal(result, 'ok');
assert.equal(panels.length, 2);
assert.equal(panels[1].screen, 1);
assert.equal(panels[1].widgets()[0].showOnlyCurrentScreen, false);
evaluate(verify);
assert.equal(result, 'ok');
evaluate(work);
assert.equal(panels.length, 2);
evaluate(clear);
assert.deepEqual(panels, [original]);
assert.equal(original.widgets().length, 2);
delete screens['HDMI-A-3'];
evaluate(work);
assert.equal(result, 'pending');
assert.deepEqual(panels, [original]);
"""], input=json.dumps(scripts), text=True, check=True, timeout=10)


class DisplayRestoreTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(patch.dict(os.environ, {
            "XDG_RUNTIME_DIR": directory.name, "XDG_STATE_HOME": directory.name,
        }))
        self.snapshot = Path(directory.name) / "wirehelm-display/restore.json"
        self.now = self.enterContext(patch.object(SETTINGS.time, "monotonic", return_value=100))
        self.outputs = self.enterContext(patch.object(SETTINGS, "displays"))
        self.apply = self.enterContext(patch.object(SETTINGS, "apply"))

    def test_last_enabled_output_cannot_be_disabled(self):
        with self.assertRaisesRegex(ValueError, "at least one display"):
            SETTINGS.edits([screen()], request(enabled=False))

    def test_apply_is_immediate_and_restore_is_available_after_reopening(self):
        self.outputs.side_effect = [[screen()], [screen(1.5)], [screen(1.5)],
                                    [screen(1.5)], [screen(1.5)], [screen()]]
        applied = SETTINGS.apply_display(request())
        self.assertEqual(applied["outputs"], [screen(1.5)])
        self.assertEqual(applied["restoreMs"], 15000)
        self.apply.assert_called_once_with(["output.2.scale.1.5"])
        reopened = SETTINGS.read_displays()
        self.assertEqual(reopened["restoreToken"], applied["restoreToken"])
        restored = SETTINGS.restore_display(applied["restoreToken"])
        self.assertEqual(restored, {"outputs": [screen()]})
        self.apply.assert_called_with(["output.2.scale.1.25"])
        self.assertFalse(self.snapshot.exists())

    def test_expiry_leaves_the_new_display_settings_applied(self):
        self.outputs.side_effect = [[screen()], [screen(1.5)], [screen(1.5)], [screen(1.5)]]
        applied = SETTINGS.apply_display(request())
        self.now.return_value = 116
        self.assertEqual(SETTINGS.read_displays(), {"outputs": [screen(1.5)]})
        with self.assertRaisesRegex(ValueError, "no longer be restored"):
            SETTINGS.restore_display(applied["restoreToken"])
        self.apply.assert_called_once_with(["output.2.scale.1.5"])
        self.assertFalse(self.snapshot.exists())

    def test_later_external_changes_invalidate_restore(self):
        self.outputs.side_effect = [[screen()], [screen(1.5)], [screen(1.75)]]
        applied = SETTINGS.apply_display(request())
        with self.assertRaisesRegex(ValueError, "no longer be restored"):
            SETTINGS.restore_display(applied["restoreToken"])
        self.apply.assert_called_once_with(["output.2.scale.1.5"])

    def test_apply_failure_rolls_back_immediately(self):
        self.outputs.side_effect = [[screen()], [screen(1.5)]]
        self.apply.side_effect = [RuntimeError("KScreen failed"), None]
        with self.assertRaisesRegex(RuntimeError, "KScreen failed"):
            SETTINGS.apply_display(request())
        self.apply.assert_called_with(["output.2.scale.1.25"])
        self.assertFalse(self.snapshot.exists())

    def test_extend_uses_scaled_rotated_dimensions_and_enables_selected_output(self):
        primary = screen()
        target = extra_screen(enabled=False, currentModeId="", preferredModes=["7"], rotation=2)
        applied = target | {"enabled": True, "currentModeId": "7", "pos": {"x": -864, "y": 0}}
        self.outputs.side_effect = [[primary, target], [primary, applied]]
        response = SETTINGS.apply_display(layout(side="left"))
        self.assertEqual(response["restoreMs"], 15000)
        self.apply.assert_called_once_with([
            "output.3.enable", "output.3.mode.7", "output.3.position.-864,0",
        ])

    def test_extend_unmirrors_and_moves_only_the_other_displays_that_overlap(self):
        third = extra_screen(id=4, name="DP-2", pos={"x": 1536, "y": 0})
        fourth = extra_screen(id=5, name="DP-3", pos={"x": 4608, "y": 0})
        self.assertEqual(SETTINGS.layout_plan([screen(), extra_screen(replicationSource=2), third, fourth],
                                              layout()), [
            "output.3.mirror.none", "output.3.position.1536,0", "output.4.position.3072,0",
        ])

    def test_mirror_and_single_display_have_explicit_primary_and_target(self):
        self.assertEqual(SETTINGS.layout_plan([screen(), extra_screen()], layout(layout="mirror")), [
            "output.3.mirror.2",
        ])
        single = layout(layout="single", primary={"id": 3, "name": "DP-1"})
        self.assertEqual(SETTINGS.layout_plan([screen(), extra_screen(replicationSource=2)], single), [
            "output.2.disable", "output.3.mirror.none", "output.3.primary",
        ])
        with self.assertRaisesRegex(ValueError, "changed"):
            SETTINGS.layout_plan([screen(), extra_screen(id=4)], layout())

    def test_partial_layout_change_rolls_back(self):
        primary, target = screen(), extra_screen(enabled=False)
        incomplete = target | {"enabled": True}
        self.outputs.side_effect = [[primary, target], [primary, incomplete], [primary, incomplete]]
        with self.assertRaisesRegex(RuntimeError, "did not apply"):
            SETTINGS.apply_display(layout())
        self.apply.assert_called_with(["output.3.disable"])
        self.assertFalse(self.snapshot.exists())


class TextSizeTest(unittest.TestCase):
    def setUp(self):
        self.fonts = {
            ("General", "font"): "Noto Sans,14,-1,5,400,0,0,0,0,0",
            ("General", "menuFont"): "Custom Sans,10,-1,5,600,1,0,0,0,0",
        }
        self.notifications = []
        self.rejected = None

        def native(command, *args):
            if command == "busctl":
                self.notifications.append(args[-1])
                return ""
            key = (args[args.index("--group") + 1], args[args.index("--key") + 1])
            if command == "kreadconfig6":
                return self.fonts.get(key, "") + "\n"
            if key == self.rejected:
                self.rejected = None
                raise RuntimeError("write rejected")
            if args[-1] == "--delete":
                self.fonts.pop(key, None)
            else:
                self.fonts[key] = args[-1]
            return ""

        self.enterContext(patch.object(SETTINGS, "run", side_effect=native))

    def test_applies_every_role_even_when_general_already_matches(self):
        self.assertFalse(SETTINGS.text_size({})["sizesMatch"])
        reply = SETTINGS.text_size({"size": 14})
        self.assertTrue(reply["sizesMatch"])
        self.assertEqual(self.fonts["General", "menuFont"],
                         "Custom Sans,14,-1,5,600,1,0,0,0,0")
        self.assertTrue(self.fonts["General", "fixed"].startswith("Hack,14,-1,"))
        self.assertTrue(self.fonts["General", "smallestReadableFont"].startswith("Noto Sans,12,-1,"))
        for role in [("General", "toolBarFont"), ("General", "taskbarFont"), ("WM", "activeFont")]:
            self.assertEqual(self.fonts[role].split(",")[1], "14")
        self.assertTrue(SETTINGS.text_size({})["sizesMatch"])
        self.assertEqual(self.notifications, ["refreshFonts"])

    def test_failed_write_restores_previous_font_values_and_defaults(self):
        previous = self.fonts.copy()
        self.rejected = ("WM", "activeFont")
        with self.assertRaisesRegex(RuntimeError, "write rejected"):
            SETTINGS.text_size({"size": 15})
        self.assertEqual(self.fonts, previous)
        self.assertEqual(self.notifications, ["refreshFonts"])


if __name__ == "__main__":
    unittest.main()
