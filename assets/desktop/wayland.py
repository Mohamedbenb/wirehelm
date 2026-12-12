"""Wirehelm input and capture through the signed-in desktop's XDG portal."""
import ctypes
from pathlib import Path
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import uuid

import gi
from gi.repository import Gio, GLib, GLibUnix

PORTAL = "org.freedesktop.portal.Desktop"
ROOT = "/org/freedesktop/portal/desktop"
REMOTE = "org.freedesktop.portal.RemoteDesktop"
CAST = "org.freedesktop.portal.ScreenCast"
SESSION = "org.freedesktop.portal.Session"
REQUEST = "org.freedesktop.portal.Request"
KWIN = "org.kde.KWin"
SCRIPTING = "org.kde.kwin.Scripting"
POLKIT_AGENT = "org.kde.polkit-kde-authentication-agent-1"
DBUS = "org.freedesktop.DBus"


class AdministratorPromptError(ValueError):
    pass


def focused_administrator_window(bus):
    """Return the focused KWin window ID only if it belongs to KDE's agent."""
    def call_bus(service, path, interface, method, signature, arguments):
        return bus.call_sync(
            service, path, interface, method, GLib.Variant(signature, arguments),
            None, Gio.DBusCallFlags.NO_AUTO_START, 2000, None,
        ).unpack()

    (kwin_owner,) = call_bus(DBUS, "/org/freedesktop/DBus", DBUS,
                            "GetNameOwner", "(s)", (KWIN,))
    (agent_pid,) = call_bus(DBUS, "/org/freedesktop/DBus", DBUS,
                           "GetConnectionUnixProcessID", "(s)", (POLKIT_AGENT,))
    name = "wirehelm-admin-" + uuid.uuid4().hex
    path = "/org/wirehelm/Prompt" + uuid.uuid4().hex
    interface = "org.wirehelm.Prompt"
    info = Gio.DBusNodeInfo.new_for_xml(
        f'<node><interface name="{interface}"><method name="Report">'
        '<arg type="s" direction="in"/></method></interface></node>'
    )
    loop = GLib.MainLoop()
    result = []

    def report(_bus, sender, _path, _interface, _method, parameters, invocation):
        if sender == kwin_owner:
            result.append(parameters.unpack()[0])
            loop.quit()
        invocation.return_value(None)

    def expire():
        loop.quit()
        return GLib.SOURCE_CONTINUE

    registration = bus.register_object(path, info.interfaces[0], report, None, None)
    callback = json.dumps([bus.get_unique_name(), path, interface, "Report"])[1:-1]
    script = (
        "const window = workspace.activeWindow;\n"
        f"const id = window && window.pid === {agent_pid} ? String(window.internalId) : '';\n"
        f"callDBus({callback}, id);\n"
    )
    try:
        with tempfile.TemporaryDirectory(prefix="wirehelm-prompt-") as directory:
            file = Path(directory) / "focused.js"
            file.write_text(script, encoding="utf-8")
            (script_id,) = call_bus(kwin_owner, "/Scripting", SCRIPTING,
                                    "loadScript", "(ss)", (str(file), name))
            if script_id < 0:
                raise AdministratorPromptError("Could not check which KDE window is focused.")
            try:
                call_bus(kwin_owner, f"/Scripting/Script{script_id}",
                         "org.kde.kwin.Script", "run", "()", ())
                timer = GLib.timeout_add(2000, expire)
                try:
                    loop.run()
                finally:
                    GLib.source_remove(timer)
            finally:
                call_bus(kwin_owner, "/Scripting", SCRIPTING, "unloadScript", "(s)", (name,))
    finally:
        bus.unregister_object(registration)
    if not result:
        raise AdministratorPromptError("Could not check which KDE window is focused.")
    window_id = result[0]
    if window_id:
        try:
            return uuid.UUID(window_id)
        except ValueError:
            raise AdministratorPromptError("Could not identify the focused KDE window.") from None
    return None

MODIFIERS = {
    "ctrl": "Control_L", "alt": "Alt_L", "shift": "Shift_L", "super": "Super_L",
}
# Linux input-event codes for the layout-independent Shift+Insert paste chord.
PASTE_KEYCODES = {"shift": 42, "Insert": 110}
BUTTONS = {"left": 272, "right": 273, "middle": 274}


def password_keycodes(keymap, layout, value):
    """Resolve direct characters against the active layout before sending any keys."""
    xkb = ctypes.CDLL("libxkbcommon.so.0")
    pointer, uint = ctypes.c_void_p, ctypes.c_uint32

    def bind(name, result, *arguments):
        fn = getattr(xkb, f"xkb_{name}")
        fn.argtypes, fn.restype = arguments, result
        return fn

    new_context = bind("context_new", pointer, ctypes.c_int)
    free_context = bind("context_unref", None, pointer)
    new_keymap = bind("keymap_new_from_string", pointer, pointer, ctypes.c_char_p, ctypes.c_int, ctypes.c_int)
    free_keymap = bind("keymap_unref", None, pointer)
    key_by_name = bind("keymap_key_by_name", uint, pointer, ctypes.c_char_p)
    min_key = bind("keymap_min_keycode", uint, pointer)
    max_key = bind("keymap_max_keycode", uint, pointer)
    layout_count = bind("keymap_num_layouts", uint, pointer)
    new_state = bind("state_new", pointer, pointer)
    free_state = bind("state_unref", None, pointer)
    update_mask = bind("state_update_mask", uint, pointer, uint, uint, uint, uint, uint, uint)
    update_key = bind("state_update_key", uint, pointer, uint, ctypes.c_int)
    key_character = bind("state_key_get_utf32", uint, pointer, uint)

    context = new_context(0)
    if not context:
        raise AdministratorPromptError("Could not initialize the PC keyboard map.")
    try:
        active_map = new_keymap(context, keymap, 1, 0)
        if not active_map:
            raise AdministratorPromptError("Could not read the PC keyboard map.")
        try:
            if not 0 <= layout < layout_count(active_map):
                raise AdministratorPromptError("The PC keyboard layout changed. Verify again.")
            # Prefer keys that work without modifiers, then Shift or AltGr.
            shift = key_by_name(active_map, b"LFSH")
            altgr = key_by_name(active_map, b"RALT")
            needed = set(map(ord, value + "\r"))
            found = {}
            for modifiers in ((), (shift,), (altgr,), (shift, altgr)):
                if any(key < 8 for key in modifiers):
                    continue
                state = new_state(active_map)
                if not state:
                    raise AdministratorPromptError("Could not read the PC keyboard layout.")
                try:
                    update_mask(state, 0, 0, 0, 0, 0, layout)
                    for key in modifiers:
                        update_key(state, key, 1)
                    # Avoid telephony keys that also resolve to digits but are not
                    # delivered as ordinary text by desktop password fields.
                    for key in range(max(8, min_key(active_map)), min(127, max_key(active_map)) + 1):
                        char = key_character(state, key)
                        if char in needed:
                            found.setdefault(char, tuple(code - 8 for code in (*modifiers, key)))
                finally:
                    free_state(state)
            if not needed <= found.keys():
                raise AdministratorPromptError(
                    "This password contains a character the active PC keyboard layout cannot type directly."
                )
            return [found[ord(char)] for char in value + "\r"]
        finally:
            free_keymap(active_map)
    finally:
        free_context(context)


def options(**values):
    return {key: GLib.Variant(sig, value) for key, (sig, value) in values.items()}


def video_encoding(width, fps, quality, use_jpegenc):
    # Negotiate with the physical PipeWire frame. Portal geometry is for input
    # coordinates and may be smaller on a fractionally scaled display.
    chroma = "Y444" if quality >= 80 else "I420"
    quantizer = max(2, min(30, round((100 - quality) / 3)))
    encoder = (f"jpegenc quality={quality}" if use_jpegenc else
               f"avenc_mjpeg pass=quant quantizer={quantizer} qmin={quantizer} qmax={quantizer}")
    return (
        # PipeWire can offer open-ended geometry during renegotiation. Bound
        # the source and fix its pixel aspect before the scaler computes a size.
        "video/x-raw,width=(int)[1,32768],height=(int)[1,32768],pixel-aspect-ratio=1/1 ! "
        "queue max-size-buffers=1 max-size-bytes=0 max-size-time=0 leaky=downstream ! "
        f"videorate drop-only=true max-rate={fps} ! videoconvertscale ! "
        f"video/x-raw,format={chroma},width=(int)[1,{width}],pixel-aspect-ratio=1/1 ! "
        f"{encoder}"
    )


class Desktop:
    def __init__(self):
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        self.session = None
        self.loop = GLib.MainLoop()
        self.pending = None
        self.running = True
        self.pipeline = None
        self.failure = None
        self.fd = None
        self.buffer = b""
        self.administrator_window = None
        self.buttons = set()
        self.node = self.width = self.height = None
        self.keymap = ctypes.CDLL("libxkbcommon.so.0")
        self.keymap.xkb_keysym_from_name.argtypes = (ctypes.c_char_p, ctypes.c_int)
        self.keymap.xkb_keysym_from_name.restype = ctypes.c_uint32

    def call(self, interface, method, signature, args, path=ROOT):
        return self.bus.call_sync(
            PORTAL, path, interface, method, GLib.Variant(signature, args),
            None, Gio.DBusCallFlags.NONE, 4000, None,
        ).unpack()

    def request(self, interface, method, signature, args, opts):
        token = "wh" + uuid.uuid4().hex
        sender = self.bus.get_unique_name()[1:].replace(".", "_")
        expected = f"{ROOT}/request/{sender}/{token}"
        opts["handle_token"] = GLib.Variant("s", token)
        result = []
        waiting = GLib.MainLoop()

        def response(_bus, _sender, _path, _interface, _signal, parameters):
            result.extend(parameters.unpack())
            waiting.quit()

        def timeout():
            waiting.quit()
            return GLib.SOURCE_CONTINUE

        subscription = self.bus.signal_subscribe(
            PORTAL, REQUEST, "Response", expected, None,
            Gio.DBusSignalFlags.NONE, response,
        )
        timer = GLib.timeout_add_seconds(90, timeout)
        self.pending = waiting
        try:
            (actual,) = self.call(interface, method, signature, (*args, opts))
            if actual != expected:
                self.call(REQUEST, "Close", "()", (), actual)
                raise RuntimeError("Unexpected KDE permission request handle.")
            waiting.run()
            if not result:
                try:
                    self.call(REQUEST, "Close", "()", (), expected)
                except GLib.Error:
                    pass
                raise RuntimeError("Desktop permission request ended or timed out.")
            if result[0] != 0:
                raise RuntimeError("Desktop control was declined or unavailable on the PC.")
            return result[1]
        finally:
            self.pending = None
            GLib.source_remove(timer)
            self.bus.signal_unsubscribe(subscription)

    def start(self, video, remember, restore_token):
        result = self.request(
            REMOTE, "CreateSession", "(a{sv})", (),
            options(session_handle_token=("s", "wh" + uuid.uuid4().hex)),
        )
        self.session = result["session_handle"]
        self.bus.signal_subscribe(
            PORTAL, SESSION, "Closed", self.session, None,
            Gio.DBusSignalFlags.NONE, lambda *_: self.stop(),
        )
        devices = 3 if video else 1
        device_options = options(types=("u", devices))
        if remember:
            device_options["persist_mode"] = GLib.Variant("u", 2)
            if restore_token:
                device_options["restore_token"] = GLib.Variant("s", restore_token)
        self.request(
            REMOTE, "SelectDevices", "(oa{sv})", (self.session,), device_options,
        )
        if video:
            self.request(
                CAST, "SelectSources", "(oa{sv})", (self.session,),
                options(types=("u", 1), multiple=("b", False), cursor_mode=("u", 2)),
            )
        result = self.request(REMOTE, "Start", "(osa{sv})", (self.session, ""), {})
        if result.get("devices", 0) & devices != devices:
            raise RuntimeError("Allow the requested keyboard and mouse access on the PC.")
        return result

    def notify(self, method, signature, *args):
        self.call(REMOTE, method, "(oa{sv}" + signature + ")",
                  (self.session, {}, *args))

    def key(self, name, pressed):
        if name in PASTE_KEYCODES:
            self.notify("NotifyKeyboardKeycode", "iu", PASTE_KEYCODES[name], int(pressed))
            return
        symbol = self.keymap.xkb_keysym_from_name(
            MODIFIERS.get(name, name).encode("ascii"), 0,
        )
        if not symbol:
            raise ValueError("Unsupported desktop key.")
        self.notify("NotifyKeyboardKeysym", "iu", symbol, int(pressed))

    def chord(self, chord):
        names = chord.split("+")
        held = []
        try:
            for name in names:
                self.key(name, True)
                held.append(name)
        finally:
            for name in reversed(held):
                try:
                    self.key(name, False)
                except GLib.Error:
                    if self.running:
                        self.stop()
                    raise

    def check_administrator_window(self):
        try:
            return focused_administrator_window(self.bus)
        except (GLib.Error, OSError):
            raise AdministratorPromptError("Could not check which KDE window is focused.") from None

    def administrator_keycodes(self, value):
        try:
            (layout,) = self.bus.call_sync(
                "org.kde.keyboard", "/Layouts", "org.kde.KeyboardLayouts", "getLayout",
                None, None, Gio.DBusCallFlags.NO_AUTO_START, 2000, None,
            ).unpack()
            keymap = subprocess.check_output(
                ["xkbcli", "dump-keymap-wayland", "--raw"],
                stderr=subprocess.DEVNULL, timeout=5,
            )
        except (GLib.Error, OSError, subprocess.SubprocessError):
            raise AdministratorPromptError(
                "Could not read the active Plasma keyboard layout. Check that xkbcli is installed on the PC."
            ) from None
        return password_keycodes(keymap, layout, value)

    def send_administrator_keys(self, keys):
        held = []
        try:
            for key in keys:
                self.notify("NotifyKeyboardKeycode", "iu", key, 1)
                held.append(key)
                time.sleep(0.04)
        finally:
            for key in reversed(held):
                try:
                    self.notify("NotifyKeyboardKeycode", "iu", key, 0)
                except GLib.Error:
                    self.stop()
                    raise
                time.sleep(0.025)

    def keyboard(self, event):
        if event.get("verifyAdministratorPrompt") is True:
            self.administrator_window = self.check_administrator_window()
            if not self.administrator_window:
                raise AdministratorPromptError("No KDE administrator prompt is focused on the PC.")
        elif "administratorPassword" in event:
            target, self.administrator_window = self.administrator_window, None
            value = event["administratorPassword"]
            if (not isinstance(value, str) or not 1 <= len(value) <= 256
                    or any(not (char == " " or char.isprintable()) for char in value)):
                raise ValueError("Unsupported password input.")
            if not target or self.check_administrator_window() != target:
                raise AdministratorPromptError("The KDE administrator prompt changed. Verify it again.")
            *characters, enter = self.administrator_keycodes(value)
            for keys in characters:
                if self.check_administrator_window() != target:
                    raise AdministratorPromptError("The KDE administrator prompt lost focus while typing.")
                self.send_administrator_keys(keys)
            if self.check_administrator_window() != target:
                raise AdministratorPromptError("The KDE administrator prompt lost focus before Enter.")
            self.send_administrator_keys(enter)
        elif "text" in event:
            value = event["text"]
            if not isinstance(value, str) or not value or len(value.encode()) > 16384 or "\0" in value:
                raise ValueError("Enter up to 16 KB of text.")
            self.bus.call_sync(
                "org.kde.klipper", "/klipper", "org.kde.klipper.klipper",
                "setClipboardContents", GLib.Variant("(s)", (value,)), None,
                Gio.DBusCallFlags.NONE, 4000, None,
            )
            self.chord("ctrl+shift+v" if event.get("terminalPaste") else "shift+Insert")
        else:
            self.chord(event["key"])

    def pointer(self, event):
        action = event["action"]
        if action == "relative":
            dx = max(-1., min(1., float(event["deltaX"]))) * self.width
            dy = max(-1., min(1., float(event["deltaY"]))) * self.height
            self.notify("NotifyPointerMotion", "dd", dx, dy)
            return
        if action in {"move", "down", "click", "wheel"}:
            x = max(0., min(1., float(event["x"]))) * (self.width - 1)
            y = max(0., min(1., float(event["y"]))) * (self.height - 1)
            self.notify("NotifyPointerMotionAbsolute", "udd", self.node, x, y)
        if action == "wheel":
            self.notify("NotifyPointerAxisDiscrete", "ui", 0, 1 if event["delta"] > 0 else -1)
            return
        button = BUTTONS.get(event.get("button"), BUTTONS["left"])
        if action in {"down", "downAtCursor", "click", "clickAtCursor"} and button not in self.buttons:
            self.notify("NotifyPointerButton", "iu", button, 1)
            self.buttons.add(button)
        if action in {"up", "upAtCursor", "click", "clickAtCursor"} and button in self.buttons:
            self.notify("NotifyPointerButton", "iu", button, 0)
            self.buttons.discard(button)

    def video(self, result, width, fps, quality):
        gi.require_version("Gst", "1.0")
        from gi.repository import Gst

        streams = result.get("streams", [])
        if len(streams) != 1:
            raise RuntimeError("Select a single display in the desktop permission prompt.")
        self.node, properties = streams[0]
        size = properties.get("logical_size", properties.get("size"))
        if not size or min(size) < 2:
            raise RuntimeError("KDE did not report the shared display size.")
        self.width, self.height = size
        Gst.init(None)
        use_jpegenc = Gst.ElementFactory.find("jpegenc") is not None
        if not use_jpegenc and not Gst.ElementFactory.find("avenc_mjpeg"):
            raise RuntimeError("Install gst-plugins-good or gst-libav for desktop streaming.")
        fd_result, fds = self.bus.call_with_unix_fd_list_sync(
            PORTAL, ROOT, CAST, "OpenPipeWireRemote",
            GLib.Variant("(oa{sv})", (self.session, {})), GLib.VariantType("(h)"),
            Gio.DBusCallFlags.NONE, 4000, None, None,
        )
        self.fd = fds.get(fd_result.unpack()[0])
        self.pipeline = Gst.parse_launch(
            f"pipewiresrc fd={self.fd} path={self.node} do-timestamp=true ! "
            + video_encoding(width, fps, quality, use_jpegenc)
            + " ! fdsink fd=1 sync=false"
        )
        bus = self.pipeline.get_bus()
        bus.add_signal_watch()

        def failed(_bus, message):
            if self.failure is None:
                factory = message.src.get_factory() if isinstance(message.src, Gst.Element) else None
                stage = factory.get_name() if factory else "GStreamer"
                self.failure = f"Desktop video failed ({stage}): {message.parse_error()[0].message}"
            self.stop()

        bus.connect("message::error", failed)
        bus.connect("message::eos", lambda *_: self.stop())
        if self.pipeline.set_state(Gst.State.PLAYING) == Gst.StateChangeReturn.FAILURE:
            raise RuntimeError("Could not start the PipeWire desktop stream.")

    def read(self, fd, condition, video):
        if condition & (GLib.IO_HUP | GLib.IO_ERR) and not condition & GLib.IO_IN:
            self.stop()
            return GLib.SOURCE_REMOVE
        chunk = os.read(fd, 65536)
        if not chunk:
            self.stop()
            return GLib.SOURCE_REMOVE
        self.buffer += chunk
        if len(self.buffer) > 131072:
            self.failure = "Desktop command exceeded the input limit."
            self.stop()
            return GLib.SOURCE_REMOVE
        while b"\n" in self.buffer and self.running:
            line, self.buffer = self.buffer.split(b"\n", 1)
            request_id = None
            try:
                event = json.loads(line)
                if not isinstance(event, dict):
                    raise ValueError("Invalid desktop command.")
                request_id = event.get("id")
                if video and "action" in event:
                    try:
                        self.pointer(event)
                    except (GLib.Error, KeyError, ValueError, TypeError):
                        print("KDE could not send this pointer event.", file=sys.stderr, flush=True)
                    continue
                self.keyboard(event)
                ack = {"ok": True}
            except AdministratorPromptError as error:
                ack = {"error": str(error)}
            except (GLib.Error, KeyError, ValueError, TypeError):
                # Do not report text or input payloads in diagnostics.
                ack = {"error": "KDE could not send this keyboard or mouse input."}
            if video:
                ack["id"] = request_id
            print(json.dumps(ack), file=sys.stderr if video else sys.stdout, flush=True)
        return GLib.SOURCE_CONTINUE

    def stop(self):
        self.running = False
        if self.pending:
            self.pending.quit()
        self.loop.quit()
        return GLib.SOURCE_REMOVE

    def close(self):
        if self.pipeline:
            from gi.repository import Gst
            self.pipeline.set_state(Gst.State.NULL)
        if self.session:
            try:
                self.call(SESSION, "Close", "()", (), self.session)
            except GLib.Error:
                pass
        # The connected PipeWire fd is owned by the capture process. It closes at exit.


def main():
    video = sys.argv[1] == "desktop"
    try:
        startup = json.loads(sys.stdin.buffer.readline(8193))
        remember = startup["remember"]
        restore_token = startup.get("restoreToken")
        if type(remember) is not bool or (restore_token is not None and (
            not remember or not isinstance(restore_token, str)
            or not 0 < len(restore_token) <= 512 or not restore_token.isascii()
            or not restore_token.isprintable()
        )):
            raise ValueError()
    except (AttributeError, KeyError, TypeError, ValueError):
        raise RuntimeError("Invalid desktop startup request.") from None

    desktop = Desktop()
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, desktop.stop)
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGINT, desktop.stop)

    def eof_before_start(_fd, _condition):
        desktop.stop()
        return GLib.SOURCE_REMOVE

    startup_watch = GLib.io_add_watch(
        0, GLib.PRIORITY_DEFAULT, GLib.IO_HUP | GLib.IO_ERR, eof_before_start,
    )
    try:
        result = desktop.start(video, remember, restore_token)
        if not desktop.running:
            return
        GLib.source_remove(startup_watch)
        if video:
            desktop.video(result, *map(int, sys.argv[2:5]))
        ready = {"portalReady" if video else "ready": True}
        if remember and "restore_token" in result:
            ready["restoreToken"] = result["restore_token"]
        print(json.dumps(ready), file=sys.stderr if video else sys.stdout, flush=True)
        GLib.io_add_watch(
            0, GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
            desktop.read, video,
        )
        desktop.loop.run()
        if desktop.failure:
            raise RuntimeError(desktop.failure)
    finally:
        desktop.close()


if __name__ == "__main__":
    try:
        main()
    except (GLib.Error, ImportError, RuntimeError, OSError) as error:
        print(str(error), file=sys.stderr, flush=True)
        sys.exit(1)
