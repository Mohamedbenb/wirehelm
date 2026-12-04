#!/usr/bin/python3 -I
"""Allow an SSH user to submit a password to the physical Plasma greeter."""

import fcntl
import json
import os
from pathlib import Path
import pwd
import re
import struct
import subprocess
import sys
import syslog
import time


HELPER = "/usr/local/libexec/wirehelm-plasma-sign-in"
GREETER = "/usr/lib/plasma-login-greeter"
LOGINCTL = "/usr/bin/loginctl"
MAX_REQUEST = 4096


def logind(*args):
    result = subprocess.run([LOGINCTL, *args], capture_output=True, text=True, timeout=2, check=True)
    return result.stdout.strip()


def active_session():
    session = logind("show-seat", "seat0", "--property=ActiveSession", "--value")
    if not re.fullmatch(r"[A-Za-z0-9]+", session):
        return "", {}
    properties = logind("show-session", session, "-pUser", "-pName", "-pClass", "-pType",
                        "-pService", "-pSeat", "-pRemote", "-pActive")
    return session, dict(line.split("=", 1) for line in properties.splitlines())


def is_greeter(properties):
    return all(properties.get(key) == value for key, value in {
        "Name": "plasmalogin", "Class": "greeter", "Type": "wayland",
        "Service": "plasmalogin-greeter", "Seat": "seat0", "Remote": "no", "Active": "yes",
    }.items())


def is_desktop(properties, uid):
    return all(properties.get(key) == value for key, value in {
        "User": str(uid), "Class": "user", "Type": "wayland", "Seat": "seat0",
        "Remote": "no", "Active": "yes",
    }.items())


def read_request():
    data = sys.stdin.buffer.read(MAX_REQUEST + 1)
    if len(data) > MAX_REQUEST:
        raise ValueError
    request = json.loads(data)
    if not isinstance(request, dict):
        raise ValueError
    return request


def greeter_widgets(atspi):
    desktop = atspi.get_desktop(0)
    for index in range(desktop.get_child_count()):
        application = desktop.get_child_at_index(index)
        if application is None:
            continue
        try:
            if os.readlink(f"/proc/{application.get_process_id()}/exe") != GREETER:
                continue
        except OSError:
            continue
        pending = [application]
        fields = []
        buttons = []
        for _ in range(512):
            if not pending:
                focused = [field for field in fields if field.get_state_set().contains(atspi.StateType.FOCUSED)]
                field = focused[0] if len(focused) == 1 else fields[0] if len(fields) == 1 else None
                return field, buttons[0] if len(buttons) == 1 else None
            node = pending.pop()
            if node is None:
                continue
            role = node.get_role()
            if role == atspi.Role.PASSWORD_TEXT:
                state = node.get_state_set()
                if all(state.contains(flag) for flag in (atspi.StateType.SHOWING,
                                                          atspi.StateType.EDITABLE)):
                    fields.append(node)
            if role == atspi.Role.PUSH_BUTTON:
                name = " ".join((node.get_name() or "").replace("&", "").casefold().split())
                if name in {"log in", "login", "sign in", "sign-in"}:
                    state = node.get_state_set()
                    if state.contains(atspi.StateType.SHOWING):
                        buttons.append(node)
            pending.extend(node.get_child_at_index(i) for i in range(min(node.get_child_count(), 64)))
    return None, None


def wake_greeter_display():
    runtime = Path(os.environ["XDG_RUNTIME_DIR"])
    displays = [path.name for path in runtime.glob("wayland-*") if path.is_socket()]
    if len(displays) == 1:
        env = os.environ | {"WAYLAND_DISPLAY": displays[0], "QT_QPA_PLATFORM": "wayland"}
        try:
            subprocess.run(["/usr/bin/kscreen-doctor", "--dpms", "on"], env=env,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2)
        except (OSError, subprocess.TimeoutExpired):
            pass


def try_submit(button, atspi):
    if button is None or not button.get_state_set().contains(atspi.StateType.SENSITIVE):
        return False
    action = button.get_action_iface()
    if action is None:
        return False
    for index in range(action.get_n_actions()):
        if action.get_action_name(index).casefold() in {"press", "click", "activate"}:
            return action.do_action(index)
    return False


def greeter_action(request):
    if pwd.getpwuid(os.getuid()).pw_name != "plasmalogin":
        return "access-denied"
    import gi
    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi

    Atspi.init()
    Atspi.set_timeout(600, 1200)
    session, properties = active_session()
    if session != request["session"] or not is_greeter(properties):
        return "screen-changed"
    if request["action"] == "probe":
        wake_greeter_display()
    for _ in range(5):
        target, _ = greeter_widgets(Atspi)
        if target is not None:
            if target.get_state_set().contains(Atspi.StateType.FOCUSED):
                break
            component = target.get_component_iface()
            if component is not None:
                component.grab_focus()
        time.sleep(0.2)
    else:
        return "password-field-unavailable"
    if request["action"] == "probe":
        return "ready"
    iface = target.get_editable_text_iface()
    if iface is None or not iface.set_text_contents(request["password"]):
        return "password-field-unavailable"
    if not target.get_state_set().contains(Atspi.StateType.FOCUSED):
        return "screen-changed"
    _, button = greeter_widgets(Atspi)
    current, properties = active_session()
    if current != session or not is_greeter(properties):
        return "screen-changed"
    if try_submit(button, Atspi):
        return "submitted"
    if not target.get_state_set().contains(Atspi.StateType.FOCUSED):
        return "screen-changed"
    return "ready"


def call_greeter(request, uid):
    env = {"PATH": "/usr/bin", "XDG_RUNTIME_DIR": f"/run/user/{uid}",
           "DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{uid}/bus"}
    result = subprocess.run(["/usr/bin/runuser", "-u", "plasmalogin", "--", HELPER, "--greeter"],
                            input=json.dumps(request), encoding="utf-8", capture_output=True,
                            timeout=8, env=env)
    status = result.stdout.strip()
    if result.returncode == 0 and status in {"ready", "submitted", "screen-changed", "password-field-unavailable"}:
        return status
    return "password-field-unavailable"


class GreeterInput:
    """A temporary keyboard or relative pointer scoped to a greeter attempt."""
    EVENT = struct.Struct("@llHHi")

    def __init__(self, pointer=False):
        self.pointer = pointer

    @staticmethod
    def ioctl(number, size=0, direction=1):
        return ((direction << 30) if size else 0) | (size << 16) | (ord('U') << 8) | number

    def __enter__(self):
        self.stream = open("/dev/uinput", "wb", buffering=0)
        try:
            fcntl.ioctl(self.stream, self.ioctl(100, 4), 1)
            for code in ([272] if self.pointer else range(1, 59)):
                fcntl.ioctl(self.stream, self.ioctl(101, 4), code)
            if self.pointer:
                fcntl.ioctl(self.stream, self.ioctl(100, 4), 2)
                for axis in (0, 1):
                    fcntl.ioctl(self.stream, self.ioctl(102, 4), axis)
            name = b"Wirehelm Greeter Pointer" if self.pointer else b"Wirehelm Sign In"
            info = struct.pack("@HHHH80sI", 3, 1, 1, 1, name, 0)
            fcntl.ioctl(self.stream, self.ioctl(3, len(info)), info)
            fcntl.ioctl(self.stream, self.ioctl(1))
        except BaseException:
            self.stream.close()
            raise
        return self

    def wait_for_input_node(self):
        name = bytearray(128)
        fcntl.ioctl(self.stream, self.ioctl(44, len(name), direction=2), name)
        path = Path("/sys/devices/virtual/input") / bytes(name).split(b"\0", 1)[0].decode("ascii")
        tag = "ID_INPUT_MOUSE" if self.pointer else "ID_INPUT_KEYBOARD"
        for _ in range(20):
            for event in path.glob("event*"):
                try:
                    device = os.stat(f"/dev/input/{event.name}").st_rdev
                    udev = Path(f"/run/udev/data/c{os.major(device)}:{os.minor(device)}").read_text()
                    if f"E:{tag}=1" in udev.splitlines():
                        time.sleep(0.25)
                        return True
                except FileNotFoundError:
                    continue
            time.sleep(0.1)
        return False

    def emit(self, kind, code, value):
        self.stream.write(self.EVENT.pack(0, 0, kind, code, value))
        self.stream.write(self.EVENT.pack(0, 0, 0, 0, 0))

    def press_enter(self):
        for value in (1, 0):
            self.emit(1, 28, value)
            time.sleep(0.12)

    def __exit__(self, *_):
        try:
            fcntl.ioctl(self.stream, self.ioctl(2))
        finally:
            self.stream.close()


def still_at_greeter(session):
    current, properties = active_session()
    return current == session and is_greeter(properties)


def dismiss_idle_cover(session):
    with GreeterInput(pointer=True) as pointer:
        if not pointer.wait_for_input_node():
            return False
        for movement in (12, -12, 6, -6):
            if not still_at_greeter(session):
                return False
            pointer.emit(2, 0, movement)
            time.sleep(0.18)
    syslog.syslog(syslog.LOG_INFO, "Wirehelm first sign-in sent greeter pointer motion")
    return still_at_greeter(session)


def sign_in(request, uid):
    # The greeter password field has no reliable username metadata over AT-SPI.
    users = [entry.pw_uid for entry in pwd.getpwall()
             if 1000 <= entry.pw_uid < 60000 and Path(entry.pw_shell).name not in {"nologin", "false"}]
    if users != [uid]:
        return "account-unconfirmed"
    session, properties = active_session()
    if is_desktop(properties, uid):
        return "already-signed-in"
    greeter = pwd.getpwnam("plasmalogin")
    if not is_greeter(properties) or properties["User"] != str(greeter.pw_uid):
        return "no-greeter"
    action = request.get("action")
    if action == "probe":
        if not dismiss_idle_cover(session):
            return "password-field-unavailable"
        status = call_greeter({"action": action, "session": session}, greeter.pw_uid)
        return f"ready {session}" if status == "ready" else status
    if action != "sign-in" or request.get("session") != session:
        return "screen-changed"
    password = request.get("password")
    if not isinstance(password, str) or not 1 <= len(password) <= 256 or not password.isprintable():
        return "invalid-password"
    if not dismiss_idle_cover(session):
        return "password-field-unavailable"
    with GreeterInput() as keyboard:
        if not keyboard.wait_for_input_node() or not still_at_greeter(session):
            return "screen-changed"
        status = call_greeter(request, greeter.pw_uid)
        if status not in {"ready", "submitted"}:
            return status
        if status == "ready":
            if not still_at_greeter(session):
                return "screen-changed"
            keyboard.press_enter()
            syslog.syslog(syslog.LOG_INFO, "Wirehelm first sign-in sent Enter to the greeter")
            time.sleep(0.4)
        else:
            syslog.syslog(syslog.LOG_INFO, "Wirehelm first sign-in invoked the greeter login action")
    for _ in range(30):
        _, properties = active_session()
        if is_desktop(properties, uid):
            return "signed-in"
        time.sleep(0.3)
    return "sign-in-unconfirmed"


def main():
    try:
        if sys.argv[1:] == ["--greeter"]:
            return greeter_action(read_request())
        if sys.argv[1:] or os.getuid() != 0:
            return "access-denied"
        uid = int(os.environ["SUDO_UID"])
        if uid < 1000:
            return "access-denied"
        with open("/run/wirehelm-plasma-sign-in.lock", "a", encoding="utf-8") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return "busy"
            return sign_in(read_request(), uid)
    except Exception:
        # Subprocess errors can contain sensitive material. Only emit status codes.
        return "failed"


if __name__ == "__main__":
    print(main())
