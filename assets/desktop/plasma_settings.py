"""Wirehelm's Plasma settings over the existing authenticated SSH connection."""
import contextlib
import copy
import fcntl
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid

ROTATIONS = {1: "none", 2: "left", 4: "inverted", 8: "right",
             16: "flipped", 32: "flipped90", 64: "flipped180", 128: "flipped270"}
FONT_DEFAULT = "Noto Sans,10,-1,5,400,0,0,0,0,0"
FONT_ROLES = (
    ("General", "font", FONT_DEFAULT),
    ("General", "menuFont", FONT_DEFAULT),
    ("General", "toolBarFont", FONT_DEFAULT),
    ("General", "taskbarFont", FONT_DEFAULT),
    ("WM", "activeFont", FONT_DEFAULT),
    ("General", "fixed", "Hack,10,-1,7,400,0,0,0,0,0"),
    ("General", "smallestReadableFont", "Noto Sans,8,-1,5,400,0,0,0,0,0"),
)
RESTORE_SECONDS = 15
PRESET_NAMES = ("gaming", "work", "watching")


def run(*command, seconds=6):
    result = subprocess.run(command, text=True, capture_output=True, timeout=seconds, check=False)
    if result.returncode:
        raise RuntimeError((result.stderr or result.stdout).strip()[:300] or f"{command[0]} failed.")
    return result.stdout


def displays():
    try:
        raw = run("kscreen-doctor", "-j")
    except subprocess.TimeoutExpired:
        # KWin can take longer to answer while an output is waking or changing mode.
        try:
            raw = run("kscreen-doctor", "-j", seconds=8)
        except subprocess.TimeoutExpired as error:
            raise RuntimeError(
                "Plasma did not respond while reading the displays. Wake the monitors and refresh."
            ) from error
    config = json.loads(raw)
    outputs = [item for item in config["outputs"] if item["connected"]]
    if not outputs:
        raise RuntimeError("Plasma did not report any connected displays.")
    return outputs


def output_args(output, **changes):
    prefix = f"output.{int(output['id'])}."
    return [prefix + name + (f".{value}" if value is not None else "")
            for name, value in changes.items()]


def apply(args):
    try:
        result = run("kscreen-doctor", *args, seconds=10)
    except subprocess.TimeoutExpired as error:
        raise RuntimeError("Plasma did not confirm the display change in time.") from error
    # KScreen 6.8 can print a backend failure while exiting with status zero.
    if "applying config failed" in result.lower():
        raise RuntimeError(result.strip()[:300])


def configuration(outputs):
    fields = ("id", "enabled", "priority", "currentModeId", "scale", "rotation", "pos", "replicationSource")
    return {item["name"]: [item.get(key) for key in fields] for item in outputs}


def choose(outputs, name):
    for output in outputs:
        if output["name"] == name:
            return output
    raise ValueError("That display changed. Refresh and select it again.")


def edits(outputs, request, allow_unchanged=False):
    current = choose(outputs, request["name"])
    if current["id"] != request["id"]:
        raise ValueError("That display changed. Refresh and select it again.")
    enabled = request["enabled"]
    if type(enabled) is not bool:
        raise ValueError("Invalid display state.")
    if not enabled and current["enabled"] and not any(
        item["enabled"] for item in outputs if item is not current
    ):
        raise ValueError("Keep at least one display enabled.")
    if not enabled and any(
        item["enabled"] and item.get("replicationSource") == current["id"] for item in outputs
    ):
        raise ValueError("Change the mirrored display before disabling its source.")
    options = {}
    if enabled != current["enabled"]:
        options["enable" if enabled else "disable"] = None
    if enabled:
        mode = request["mode"]
        if not any(item["id"] == mode for item in current["modes"]):
            raise ValueError("Choose a resolution and refresh rate supported by this display.")
        scale = request["scale"]
        if type(scale) not in (int, float) or not math.isfinite(scale) or not 0.5 <= scale <= 4:
            raise ValueError("Scale must be between 50% and 400%.")
        rotation = request["rotation"]
        if type(rotation) is not int or rotation not in ROTATIONS:
            raise ValueError("Choose a supported rotation.")
        x, y = request["x"], request["y"]
        if any(type(value) is not int or abs(value) > 32768 for value in (x, y)):
            raise ValueError("Enter display positions from −32768 to 32768.")
        source = request.get("mirror")
        existing_source = current.get("replicationSource", 0) or 0
        if source is not None:
            target = choose(outputs, source)
            if (target is current or not target["enabled"]
                    or target.get("replicationSource", 0)
                    or any(item.get("replicationSource") == current["id"] for item in outputs)):
                raise ValueError("Choose an enabled display that is not already a mirror.")
            source_id = target["id"]
        else:
            source_id = 0
        if mode != current.get("currentModeId"):
            options["mode"] = mode
        if not math.isclose(scale, current["scale"]):
            options["scale"] = scale
        if rotation != current["rotation"]:
            options["rotation"] = ROTATIONS[rotation]
        if source_id != existing_source:
            options["mirror"] = source_id or "none"
        if not source_id and (x, y) != (current["pos"]["x"], current["pos"]["y"]):
            options["position"] = f"{x},{y}"
        if request.get("primary") and current["priority"] != 1:
            options["primary"] = None
    if not options and not allow_unchanged:
        raise ValueError("No display settings changed.")
    return output_args(current, **options)


def layout_output(outputs, selection):
    output = choose(outputs, selection["name"])
    if output["id"] != selection["id"]:
        raise ValueError("That display changed. Refresh and select it again.")
    return output


def layout_mode(output):
    modes = {item["id"]: item for item in output["modes"]}
    for mode_id in [output.get("currentModeId"), *output.get("preferredModes", []), *modes]:
        if mode_id in modes:
            return modes[mode_id]
    raise ValueError(f"Plasma did not report a usable mode for {output['name']}.")


def logical_size(output):
    size = layout_mode(output)["size"]
    width, height = size["width"], size["height"]
    if output["rotation"] in (2, 8, 32, 128):
        width, height = height, width
    scale = output["scale"]
    return math.floor(width / scale + 0.5), math.floor(height / scale + 0.5)


def position(output):
    return output["pos"]["x"], output["pos"]["y"]


def extend_offset(primary, target, side):
    width, height = logical_size(primary)
    other_width, other_height = logical_size(target)
    return {"left": (-other_width, 0), "right": (width, 0),
            "above": (0, -other_height), "below": (0, height)}[side]


def layout_plan(outputs, request):
    primary = layout_output(outputs, request["primary"])
    kind = request["layout"]
    side = request.get("side")
    if kind not in ("extend", "mirror", "single") or (kind == "extend"
            and side not in ("left", "right", "above", "below")):
        raise ValueError("Choose a display layout.")
    target = layout_output(outputs, request["target"]) if kind != "single" else None
    if target is primary:
        raise ValueError("Choose a different second display.")

    args = []
    positions = {}
    if kind == "extend":
        x, y = position(primary)
        dx, dy = extend_offset(primary, target, side)
        positions[target["id"]] = (x + dx, y + dy)
        width, height = logical_size(primary)
        other_width, other_height = logical_size(target)
        tx, ty = positions[target["id"]]
        occupied = [(x, y, x + width, y + height), (tx, ty, tx + other_width, ty + other_height)]
        for output in outputs:
            if output in (primary, target) or not output["enabled"] or output.get("replicationSource"):
                continue
            ox, oy = position(output)
            ow, oh = logical_size(output)
            if any(ox < right and ox + ow > left and oy < bottom and oy + oh > top
                   for left, top, right, bottom in occupied):
                ox, oy = max(right for _, _, right, _ in occupied), y
                positions[output["id"]] = (ox, oy)
            occupied.append((ox, oy, ox + ow, oy + oh))
    for output in outputs:
        output_id = output["id"]
        source = output.get("replicationSource") or 0
        options = {}
        if output is primary or output is target:
            mode = layout_mode(output)["id"]
            if not output["enabled"]:
                options["enable"] = None
            if mode != output.get("currentModeId"):
                options["mode"] = mode
            new_source = primary["id"] if output is target and kind == "mirror" else 0
            if source != new_source:
                options["mirror"] = new_source or "none"
        elif kind == "single" and output["enabled"]:
            if source:
                options["mirror"] = "none"
            options["disable"] = None
        elif kind == "mirror" and source == target["id"]:
            options["mirror"] = primary["id"]
        if output_id in positions and positions[output_id] != position(output):
            px, py = positions[output_id]
            options["position"] = f"{px},{py}"
        args.extend(output_args(output, **options))
    if primary["priority"] != 1:
        args.extend(output_args(primary, primary=None))
    return args


def layout_applied(outputs, request):
    primary = layout_output(outputs, request["primary"])
    if not primary["enabled"] or primary["priority"] != 1 or primary.get("replicationSource"):
        return False
    kind = request["layout"]
    if kind == "single":
        return not any(output["enabled"] for output in outputs if output is not primary)
    target = layout_output(outputs, request["target"])
    if not target["enabled"]:
        return False
    if kind == "mirror":
        return target.get("replicationSource") == primary["id"]
    x, y = position(primary)
    tx, ty = position(target)
    return not target.get("replicationSource") and (tx - x, ty - y) == extend_offset(
        primary, target, request["side"])


def restore(previous):
    current = displays()
    by_name = {item["name"]: item for item in current}
    old_names = {item["id"]: item["name"] for item in previous}
    args = []
    previous_by_name = {item["name"]: item for item in previous}
    can_restore_enabled = any(previous_by_name.get(item["name"], item)["enabled"]
                              for item in current)
    for old in previous:
        output = by_name.get(old["name"])
        if output is None:
            continue
        options = {}
        if old["enabled"] != output["enabled"] and (old["enabled"] or can_restore_enabled):
            options["enable" if old["enabled"] else "disable"] = None
        if old.get("currentModeId") and old["currentModeId"] != output.get("currentModeId"):
            # KWin's mode IDs may be rebuilt when an output is unplugged.
            old_mode = next((item for item in old["modes"] if item["id"] == old["currentModeId"]), None)
            if old_mode is not None:
                matching = next((item for item in output["modes"] if item["size"] == old_mode["size"]
                                 and abs(item["refreshRate"] - old_mode["refreshRate"]) < 0.01), None)
                if matching is not None:
                    options["mode"] = matching["id"]
        if old["pos"] != output["pos"]:
            options["position"] = f"{old['pos']['x']},{old['pos']['y']}"
        if not math.isclose(old["scale"], output["scale"]):
            options["scale"] = old["scale"]
        if old["rotation"] != output["rotation"]:
            options["rotation"] = ROTATIONS[old["rotation"]]
        previous_source = by_name.get(old_names.get(old.get("replicationSource")))
        previous_id = previous_source["id"] if previous_source else 0
        if previous_id != (output.get("replicationSource", 0) or 0):
            options["mirror"] = previous_id or "none"
        args.extend(output_args(output, **options))
    # Restore order in reverse so each newly promoted output takes its old slot.
    if any(item["name"] in by_name and item["enabled"]
           and by_name[item["name"]]["priority"] != item["priority"] for item in previous):
        for old in sorted(previous, key=lambda item: item["priority"], reverse=True):
            output = by_name.get(old["name"])
            if output is not None and old["enabled"] and old["priority"] > 0:
                args.extend(output_args(output, priority=old["priority"]))
    if args:
        apply(args)


@contextlib.contextmanager
def display_transaction():
    root = Path(os.environ["XDG_RUNTIME_DIR"]) / "wirehelm-display"
    root.mkdir(mode=0o700, exist_ok=True)
    with (root / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield root / "restore.json"


def read_restore(path, outputs):
    if not path.exists():
        return None
    saved = json.loads(path.read_text())
    if saved["expires"] <= time.monotonic() or saved["applied"] != configuration(outputs):
        path.unlink()
        return None
    return saved


def display_response(outputs, saved=None):
    response = {"outputs": outputs}
    if saved:
        response["restoreToken"] = saved["token"]
        response["restoreMs"] = max(0, int((saved["expires"] - time.monotonic()) * 1000))
    custom = read_preset_overrides()
    if custom:
        response["savedPresets"] = [name for name in PRESET_NAMES if name in custom]
    return response


def read_displays():
    with display_transaction() as path:
        outputs = displays()
        return display_response(outputs, read_restore(path, outputs))


def apply_display(request):
    save_as = request.get("savePreset")
    if save_as is not None and save_as not in PRESET_NAMES:
        raise ValueError("Choose a display preset to save.")
    with display_transaction() as path:
        # Clear an earlier app's preview so its timer cannot override this change.
        legacy = path.with_name("pending.json")
        if legacy.exists():
            restore(json.loads(legacy.read_text())["outputs"])
            legacy.unlink()
        previous = displays()
        quick_layout = request.get("action") == "layout"
        options = (layout_plan(previous, request) if quick_layout
                   else edits(previous, request, allow_unchanged=save_as is not None))
        if not options:
            if save_as:
                with font_transaction():
                    save_preset_override(save_as, previous, read_fonts())
            return display_response(previous, read_restore(path, previous))
        try:
            apply(options)
            updated = displays()
            if (not layout_applied(updated, request) if quick_layout
                    else configuration(previous) == configuration(updated)):
                raise RuntimeError("Plasma did not apply the display change.")
            saved = {"token": uuid.uuid4().hex, "expires": time.monotonic() + RESTORE_SECONDS,
                     "outputs": previous, "applied": configuration(updated)}
            temporary = path.with_suffix(".tmp")
            temporary.write_text(json.dumps(saved))
            temporary.replace(path)
            if save_as:
                with font_transaction():
                    save_preset_override(save_as, updated, read_fonts())
        except Exception:
            restore(previous)
            raise
        return display_response(updated, saved)


def restore_display(token):
    with display_transaction() as path:
        outputs = displays()
        saved = read_restore(path, outputs)
        if saved is None or saved["token"] != token:
            raise ValueError("That display change can no longer be restored.")
        if "fonts" in saved:
            with font_transaction():
                restore_preset_state(saved)
        else:
            restore(saved["outputs"])
        path.unlink()
        return display_response(displays())


def font_size_for_role(role, points):
    # Match Plasma's Adjust All Fonts behavior for the small-text role.
    return points - 2 if role == "smallestReadableFont" and points >= 9 else points


def read_fonts():
    return {
        role: run("kreadconfig6", *font_key(group, role)).rstrip("\n")
        for group, role, _ in FONT_ROLES
    }


def font_key(group, role):
    return ("--file", "kdeglobals", "--group", group, "--key", role)


def font_parts(saved, default, role):
    parts = (saved or default).split(",")
    if len(parts) < 10 or not parts[0] or not math.isfinite(float(parts[1])):
        raise ValueError(f"Plasma could not read the {role} font.")
    return parts


def scaled_fonts(source, size):
    result = {}
    for _, role, default in FONT_ROLES:
        saved = source[role]
        parts = font_parts(saved, default, role)
        target = font_size_for_role(role, size)
        if float(parts[1]) != target:
            parts[1:3] = [f"{target:g}", "-1"]
            saved = ",".join(parts)
        result[role] = saved
    return result


def write_fonts(previous, desired):
    changed = []
    refresh = ("busctl", "--user", "emit", "/KDEPlatformTheme",
               "org.kde.KDEPlatformTheme", "refreshFonts")

    def write(key, saved):
        run("kwriteconfig6", *key, "--notify", saved or "--delete")

    try:
        for group, role, _ in FONT_ROLES:
            saved = desired[role]
            if saved == previous[role]:
                continue
            key = font_key(group, role)
            changed.append((key, previous[role]))
            write(key, saved)
            if run("kreadconfig6", *key).rstrip("\n") != saved:
                raise RuntimeError(f"KDE did not save the {role} font size.")
        if changed:
            run(*refresh)
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        rollback_failed = False
        for key, saved in reversed(changed):
            try:
                write(key, saved)
            except (OSError, RuntimeError, subprocess.TimeoutExpired):
                rollback_failed = True
        try:
            run(*refresh)
        except (OSError, RuntimeError, subprocess.TimeoutExpired):
            rollback_failed = True
        if rollback_failed:
            raise RuntimeError("Font changes could not be fully restored. Refresh to read the current settings.") from error
        raise


@contextlib.contextmanager
def font_transaction():
    lock = Path(os.environ["XDG_RUNTIME_DIR"]) / "wirehelm-fonts.lock"
    with lock.open("a") as file:
        fcntl.flock(file, fcntl.LOCK_EX)
        yield


def text_size(request):
    fonts = read_fonts()
    parts = {
        role: font_parts(fonts[role], default, role)
        for _, role, default in FONT_ROLES
    }
    general = parts["font"]
    points = float(general[1])
    if points <= 0 and "size" not in request:
        raise ValueError("Plasma’s general font uses a pixel size. Set a point size in System Settings first.")
    matched = all(float(value[1]) == font_size_for_role(role, points) for role, value in parts.items())
    if "size" in request:
        size = request["size"]
        if type(size) not in (float, int) or not math.isfinite(size) or not 6 <= size <= 32:
            raise ValueError("Choose a size from 6 to 32 points.")
        write_fonts(fonts, scaled_fonts(fonts, size))
        points, matched = size, True
    return {"family": general[0], "size": points, "sizesMatch": matched}


PANEL_SCRIPT = r"""
function trackedPanel(panel) {
    panel.currentConfigGroup = ["WirehelmDisplayPreset"];
    return panel.readConfig("Output", "");
}
function taskbars(panel) {
    return panel.widgets().filter(widget =>
        ["org.kde.plasma.icontasks", "org.kde.plasma.taskmanager"].includes(widget.type));
}
"""


def evaluate_plasma(script):
    # Send fixed code and JSON-encoded values only through the user's Plasma bus.
    from gi.repository import Gio, GLib
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    try:
        return bus.call_sync(
            "org.kde.plasmashell", "/PlasmaShell", "org.kde.PlasmaShell",
            "evaluateScript", GLib.Variant("(s)", (PANEL_SCRIPT + script,)),
            GLib.VariantType.new("(s)"), Gio.DBusCallFlags.NO_AUTO_START, 5000, None,
        ).unpack()[0]
    except GLib.Error as error:
        raise RuntimeError("Plasma could not configure the taskbars.") from error


def managed_panels():
    return json.loads(evaluate_plasma(
        "print(JSON.stringify(panels().map(trackedPanel).filter(Boolean)));"
    ))


def set_work_panels(connectors):
    # Plasma screen IDs follow connector order and can change when the primary changes.
    script = "const outputs = " + json.dumps(connectors) + ";\n" + r"""
const screens = outputs.map(output => screenForConnector(output));
if (screens.some(screen => screen < 0) || new Set(screens).size !== outputs.length) {
    print("pending");
} else {
    const covered = new Set();
    for (const panel of panels()) {
        const output = trackedPanel(panel);
        if (!output && taskbars(panel).length) covered.add(panel.screen);
    }
    for (const panel of panels()) {
        const output = trackedPanel(panel);
        if (!output) continue;
        const index = outputs.indexOf(output);
        if (index < 0 || covered.has(screens[index])) {
            if (panel.widgets().length === 1 && taskbars(panel).length === 1) panel.remove();
            else panel.writeConfig("Output", "");
        } else {
            if (panel.screen !== screens[index]) panel.screen = screens[index];
            covered.add(panel.screen);
        }
    }
    for (let i = 0; i < outputs.length; ++i) {
        if (covered.has(screens[i])) continue;
        const panel = new Panel;
        panel.currentConfigGroup = ["WirehelmDisplayPreset"];
        panel.writeConfig("Output", outputs[i]);
        panel.location = "bottom";
        panel.screen = screens[i];
        panel.height = 40;
        panel.hiding = "none";
        const taskbar = panel.addWidget("org.kde.plasma.icontasks");
        if (!taskbar) {
            panel.remove();
            throw new Error("The Plasma task manager widget is unavailable");
        }
        taskbar.currentConfigGroup = ["General"];
        taskbar.writeConfig("showOnlyCurrentScreen", false);
    }
    print("ok");
}
"""
    for _ in range(4):
        if evaluate_plasma(script).strip() == "ok":
            break
        time.sleep(0.2)
    else:
        raise RuntimeError("Plasma did not confirm the taskbar layout.")
    if connectors:
        verify = "const outputs = " + json.dumps(connectors) + ";\n" + r"""
print(outputs.every(output => panels().some(panel =>
    panel.screen === screenForConnector(output) && taskbars(panel).length)) ? "ok" : "pending");
"""
        for _ in range(4):
            if evaluate_plasma(verify).strip() == "ok":
                return
            time.sleep(0.2)
        raise RuntimeError("Plasma did not report a taskbar on both screens.")


def preset_baseline_path():
    base = os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state"
    return Path(base) / "wirehelm/display-presets-original.json"


def preset_overrides_path():
    return preset_baseline_path().with_name("display-presets-custom.json")


def read_preset_overrides():
    path = preset_overrides_path()
    return json.loads(path.read_text()) if path.exists() else {}


def save_preset_override(name, outputs, fonts):
    overrides = read_preset_overrides()
    overrides[name] = {
        "outputs": outputs,
        "fonts": fonts,
        "workPanels": [item["name"] for item in outputs if item["enabled"]]
        if name in ("gaming", "work") else [],
    }
    write_snapshot(preset_overrides_path(), overrides)


def manage_preset_override(action, name):
    if name not in PRESET_NAMES:
        raise ValueError("Choose a display preset.")
    with display_transaction() as path, font_transaction():
        outputs = displays()
        if action == "save_preset":
            save_preset_override(name, outputs, read_fonts())
        else:
            overrides = read_preset_overrides()
            if name in overrides:
                del overrides[name]
                write_snapshot(preset_overrides_path(), overrides)
        return display_response(outputs, read_restore(path, outputs))


def saved_preset_plan(saved, connected):
    outputs = {item["name"]: item for item in connected}
    configured = {item["name"] for item in saved["outputs"]}
    for item in saved["outputs"]:
        if item["enabled"] and item["name"] not in outputs:
            raise ValueError(f"Connect {item['name']} before applying this saved preset.")
    if any(item["enabled"] and item["name"] not in configured for item in connected):
        raise ValueError("A different display is enabled. Save this preset again for the new layout.")
    return saved


def write_snapshot(path, snapshot):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as file:
        temporary = Path(file.name)
        try:
            json.dump(snapshot, file)
            file.close()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def preset_state():
    return {"outputs": displays(), "fonts": read_fonts(), "workPanels": managed_panels()}


def restore_preset_state(state):
    failures = []
    for name, recover in (
        ("display layout", lambda: restore(state["outputs"])),
        ("text size", lambda: write_fonts(read_fonts(), state["fonts"])),
        ("taskbars", lambda: set_work_panels(state["workPanels"])),
    ):
        try:
            recover()
        except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired):
            failures.append(name)
    if failures:
        raise RuntimeError(f"Could not restore the previous {', '.join(failures)}.")


def display_presets_original():
    with display_transaction(), font_transaction():
        path = preset_baseline_path()
        if not path.exists():
            write_snapshot(path, preset_state())
        return {"saved": True}


def mode_matches(first, second):
    return first["size"] == second["size"] and abs(first["refreshRate"] - second["refreshRate"]) < 0.02


def preset_plan(preset, original, connected):
    available = {output["name"] for output in connected}
    desired = copy.deepcopy(original["outputs"])
    if preset == "original":
        if not any(output["enabled"] and output["name"] in available for output in desired):
            raise ValueError("Reconnect an original display before restoring the layout.")
        return original
    if preset not in {"gaming", "work", "watching"}:
        raise ValueError("Choose a display preset.")
    hdmi = [output for output in desired if output["name"].startswith("HDMI")]
    if len(hdmi) != 1 or hdmi[0]["name"] not in available:
        raise ValueError("Connect the HDMI display used when the original settings were saved.")
    hdmi = hdmi[0]
    if preset == "watching":
        # Include newly connected displays so Watching really uses HDMI alone.
        desired.extend(copy.deepcopy(output) for output in connected
                       if not any(item["name"] == output["name"] for item in desired))
        for output in desired:
            output.update(enabled=output is hdmi, priority=1 if output is hdmi else 0,
                          replicationSource=0)
        hdmi.update(scale=max(1.5, hdmi["scale"]), pos={"x": 0, "y": 0})
        return {"outputs": desired, "fonts": scaled_fonts(original["fonts"], 16), "workPanels": []}
    fast = [output for output in desired if output is not hdmi and any(
        abs(mode["refreshRate"] - 180) < 1 for mode in output["modes"])]
    if len(fast) != 1 or fast[0]["name"] not in available:
        raise ValueError("Connect the 180 Hz display used when the original settings were saved.")
    fast = fast[0]
    modes = [mode for mode in fast["modes"] if abs(mode["refreshRate"] - 180) < 1]
    original_size = layout_mode(fast)["size"]
    mode = next((mode for mode in modes if mode["size"] == original_size), modes[0])
    fast.update(enabled=True, priority=1, replicationSource=0, currentModeId=mode["id"])
    hdmi.update(enabled=True, priority=2, replicationSource=0)
    if position(fast) == position(hdmi):
        x, y = position(hdmi)
        fast["pos"] = {"x": x - logical_size(fast)[0], "y": y}
    return {"outputs": desired, "fonts": scaled_fonts(original["fonts"], 10),
            "workPanels": [fast["name"], hdmi["name"]]}


def verify_preset(outputs, desired):
    expected = {item["name"]: item for item in desired}
    for output in outputs:
        old = expected.get(output["name"])
        if old is None:
            continue
        if output["enabled"] != old["enabled"] or (old["enabled"] and (
            (output["priority"] == 1) != (old["priority"] == 1)
            or not math.isclose(output["scale"], old["scale"], abs_tol=0.02)
            or not mode_matches(layout_mode(output), layout_mode(old))
        )):
            raise RuntimeError("Plasma did not apply the preset’s display settings.")


def wait_for_preset(desired):
    updated = displays()
    try:
        verify_preset(updated, desired)
    except RuntimeError:
        # The first query can briefly report the geometry from the old layout.
        time.sleep(0.35)
        updated = displays()
        verify_preset(updated, desired)
    return updated


def apply_preset(preset):
    with display_transaction() as path, font_transaction():
        previous = preset_state()
        original = preset_baseline_path()
        if not original.exists():
            write_snapshot(original, previous)
        custom = read_preset_overrides().get(preset)
        desired = (saved_preset_plan(custom, previous["outputs"]) if custom is not None
                   else preset_plan(preset, json.loads(original.read_text()), previous["outputs"]))
        try:
            restore(desired["outputs"])
            updated = wait_for_preset(desired["outputs"])
            write_fonts(previous["fonts"], desired["fonts"])
            set_work_panels(desired["workPanels"])
            saved = previous | {"token": uuid.uuid4().hex,
                                "expires": time.monotonic() + RESTORE_SECONDS,
                                "applied": configuration(updated)}
            write_snapshot(path, saved)
        except Exception as error:
            try:
                restore_preset_state(previous)
            except RuntimeError as rollback_error:
                raise RuntimeError(f"{error} {rollback_error}") from error
            raise
        return display_response(updated, saved)


def main():
    request = json.loads(sys.stdin.readline(16000))
    operation = request["action"]
    if operation == "displays":
        return read_displays()
    if operation in ("apply", "layout"):
        return apply_display(request)
    if operation == "restore":
        return restore_display(request["token"])
    if operation == "preset":
        return apply_preset(request["preset"])
    if operation == "save_preset_baseline":
        return display_presets_original()
    if operation in ("save_preset", "reset_preset"):
        return manage_preset_override(operation, request["preset"])
    if operation == "text":
        with font_transaction():
            return text_size(request)
    raise ValueError("Unsupported desktop setting.")


if __name__ == "__main__":
    try:
        reply = main()
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
        reply = {"error": str(error)[:350]}
    print("__WIREHELM_SETTINGS__ " + json.dumps(reply), flush=True)
