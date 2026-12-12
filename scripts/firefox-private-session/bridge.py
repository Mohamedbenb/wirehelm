#!/usr/bin/env python3
"""Local Firefox native host and a metadata-only command for Wirehelm SSH."""

import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import select
import socket
import struct
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit
from uuid import uuid4

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


MAGIC = b"WHFT1"
MAX_FRAME = 1024 * 1024
MAX_LINK_BYTES = 32 * 1024
MAX_SESSION_REQUEST = 2 * MAX_LINK_BYTES
MAX_PASSWORD = 1024
MAX_SESSIONS = 64
MAX_VAULT = 32 * MAX_FRAME
SESSION_ACTIONS = {"list", "save", "save_regular", "restore", "restore_regular", "delete", "rename"}
LEGACY_ID = "legacy"
LENGTH = struct.Struct("=I")
OPEN_TAB_RESULTS = {"tab_opened", "private_window_changed", "window_changed", "invalid_link", "unsupported_scope"}
STATUSES = OPEN_TAB_RESULTS | {
    "saved", "restored", "select_private_window", "unsupported_tabs", "snapshot_too_large",
    "backup_missing", "wrong_passphrase", "firefox_unavailable", "failed",
    "library_full", "invalid_name",
    "no_private_window",
    "addon_update",
}


class StatusError(Exception):
    pass


def runtime_folder():
    return Path(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}") / "wirehelm-firefox"


def snapshot_file(action):
    filename = ("firefox-private-tabs-biometric.enc" if action.endswith("-biometric")
                else "firefox-private-tabs.enc")
    return Path.home() / ".local/share/wirehelm" / filename


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()


def read_exact(stream, count):
    data = bytearray()
    while len(data) < count:
        piece = stream.read(count - len(data))
        if not piece:
            raise EOFError
        data.extend(piece)
    return data


def read_frame(stream):
    (size,) = LENGTH.unpack(read_exact(stream, LENGTH.size))
    if not 1 <= size <= MAX_FRAME:
        raise ValueError("Invalid frame length")
    value = json.loads(read_exact(stream, size))
    if not isinstance(value, dict):
        raise ValueError("Invalid frame")
    return value


def write_frame(stream, value):
    data = encode(value)
    if not 1 <= len(data) <= MAX_FRAME:
        raise StatusError("snapshot_too_large")
    stream.write(LENGTH.pack(len(data)))
    stream.write(data)
    stream.flush()


def validate_session(value):
    if not isinstance(value, dict) or (
        set(value) != {"urls", "active"}
        and (set(value) != {"urls", "active", "scope"} or value["scope"] != "regular")
    ):
        raise StatusError("unsupported_tabs")
    urls = value["urls"]
    active = value["active"]
    if not isinstance(urls, list) or type(active) is not int or not 0 <= active < len(urls):
        raise StatusError("unsupported_tabs")
    if len(urls) > 1000:
        raise StatusError("snapshot_too_large")
    for url in urls:
        if not isinstance(url, str) or any(ord(char) < 32 for char in url):
            raise StatusError("unsupported_tabs")
        parsed = urlsplit(url)
        if url != "about:blank" and (parsed.scheme not in {"http", "https"} or not parsed.netloc):
            raise StatusError("unsupported_tabs")
    data = encode(value)
    if len(data) > MAX_FRAME - 256:
        raise StatusError("snapshot_too_large")
    return data


def key(password, salt):
    return hashlib.scrypt(password, salt=salt, n=2**17, r=8, p=1, dklen=32, maxmem=256 * 1024**2)


def save_encrypted(path, password, data):
    salt, nonce = os.urandom(16), os.urandom(12)
    header = MAGIC + salt + nonce
    encrypted = AESGCM(key(password, salt)).encrypt(nonce, data, header)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        staged = Path(temporary.name)
        try:
            temporary.write(header + encrypted)
            temporary.flush()
            os.fsync(temporary.fileno())
            os.replace(staged, path)
            directory = os.open(path.parent, os.O_DIRECTORY)
            try:
                os.fsync(directory)
            finally:
                os.close(directory)
        finally:
            staged.unlink(missing_ok=True)


def load_encrypted(path, password, limit=MAX_FRAME):
    try:
        with path.open("rb") as stream:
            contents = stream.read(limit + 50)
    except FileNotFoundError:
        raise StatusError("backup_missing") from None
    if not contents.startswith(MAGIC) or not 49 <= len(contents) <= limit + 49:
        raise StatusError("wrong_passphrase")
    header = contents[:33]
    try:
        data = AESGCM(key(password, header[5:21])).decrypt(header[21:33], contents[33:], header)
    except InvalidTag:
        raise StatusError("wrong_passphrase") from None
    return json.loads(data)


def load_snapshot(path, password):
    value = load_encrypted(path, password)
    validate_session(value)
    return value


def password_bytes(value, action):
    password = value.encode() if isinstance(value, str) else b""
    if action in {"save-biometric", "restore-biometric", "sessions"}:
        key_bytes = base64.b64decode(password, validate=True)
        if len(key_bytes) != 32 or base64.b64encode(key_bytes) != password:
            raise ValueError("Invalid backup key")
        return key_bytes
    if not 12 <= len(password) <= MAX_PASSWORD:
        raise ValueError("Passphrase must be 12–1024 UTF-8 bytes")
    return password


def exchange(browser_in, browser_out, message):
    write_frame(browser_out, message)
    if not select.select([browser_in], [], [], 30)[0]:
        raise TimeoutError
    return read_frame(browser_in)


def window_counts(reply, minimum=0):
    result = checked_window_counts(reply, minimum)
    if result["status"] != "windows" or "regularWindows" not in reply:
        return result
    regular = checked_window_counts({"status": "windows", "windows": reply["regularWindows"]}, 0)
    if regular["status"] != "windows":
        return {"status": "failed"}
    if {item["id"] for item in result["windows"]} & {item["id"] for item in regular["windows"]}:
        return {"status": "failed"}
    result["regularWindows"] = regular["windows"]
    for window, entry in zip(regular["windows"], reply["regularWindows"]):
        title = entry.get("title")
        if isinstance(title, str):
            title = "".join(char if char.isprintable() else " " for char in title[:256]).strip()
            if title:
                window["title"] = title
    protocol = reply.get("protocol")
    if isinstance(protocol, dict) and type(protocol.get("version")) is int and protocol["version"] > 0:
        result["protocol"] = {"version": protocol["version"]}
        for key in ("windowScopes", "linkScopes", "backupScopes"):
            scopes = protocol.get(key)
            if isinstance(scopes, list):
                result["protocol"][key] = [
                    scope for scope in ("regular", "private") if scope in scopes
                ]
    return result


def checked_window_counts(reply, minimum):
    entries = reply.get("windows")
    if isinstance(entries, list) and minimum <= len(entries) <= 1000:
        windows = [{"id": entry["id"], "tabCount": entry["tabCount"]} for entry in entries
                   if isinstance(entry, dict) and type(entry.get("id")) is int
                   and 0 <= entry["id"] <= 2**31 - 1 and type(entry.get("tabCount")) is int
                   and 0 < entry["tabCount"] <= 2**31 - 1]
        if len(windows) == len(entries) and len({entry["id"] for entry in windows}) == len(windows):
            return {"status": reply["status"], "windows": windows}
    return {"status": "failed"}


def capture(browser_in, browser_out, close_after_save=False, choose_window=False, window_id=None,
            expected_count=None):
    message = {"action": "save"}
    if close_after_save:
        message["closeAfterSave"] = True
    if choose_window:
        message["chooseWindow"] = True
        if type(window_id) is int and 0 <= window_id <= 2**31 - 1:
            message["windowId"] = window_id
        elif window_id is not None:
            raise StatusError("private_window_changed")
        if expected_count is not None:
            if "windowId" not in message or type(expected_count) is not int or expected_count <= 0:
                raise StatusError("private_window_changed")
            message["expectedCount"] = expected_count
    reply = exchange(browser_in, browser_out, message)
    status = reply.get("status")
    if status == "choose_private_window" and choose_window and window_id is None:
        return window_counts(reply, 2)
    if status != "captured":
        raise StatusError(status if status in {"select_private_window", "unsupported_tabs",
                                               "no_private_window", "private_window_changed"} else "failed")
    session = reply.get("session")
    validate_session(session)
    token = reply.get("closeToken")
    return {"status": status, "session": session,
            "closeToken": token if isinstance(token, str) and 0 < len(token) <= 64 else None}


def close_saved_window(browser_in, browser_out, token):
    if token is None:
        return "addon_update"
    try:
        reply = exchange(browser_in, browser_out, {"action": "closeSavedWindow", "token": token})
        status = reply.get("status")
        if status in {"closed", "window_changed"}:
            return status
    except (EOFError, OSError, ValueError, StatusError):
        pass
    return "close_unconfirmed"


def capture_regular(browser_in, browser_out, request):
    window_id, count = request.get("windowId"), request.get("expectedCount")
    if (type(window_id) is not int or not 0 <= window_id <= 2**31 - 1
            or type(count) is not int or not 1 <= count <= 2**31 - 1):
        raise StatusError("window_changed")
    reply = exchange(browser_in, browser_out, {
        "action": "saveRegular", "windowId": window_id, "expectedCount": count,
    })
    status = reply.get("status")
    if status != "captured":
        raise StatusError(status if status in {"window_changed", "unsupported_tabs"} else "addon_update")
    session = reply.get("session")
    validate_session(session)
    return session | {"scope": "regular"}


def restore(session, browser_in, browser_out):
    regular = session.get("scope") == "regular"
    reply = exchange(browser_in, browser_out, {
        "action": "restoreRegular" if regular else "restore",
        "session": {key: session[key] for key in ("urls", "active")},
    })
    if reply.get("status") == "restored":
        return "restored"
    return "addon_update" if regular else "failed"


def backup_name(request):
    name = request.get("name", "")
    if not isinstance(name, str) or len(name) > 80 or (name and not name.isprintable()):
        raise StatusError("invalid_name")
    return name.strip()


def session_library(operation, request, password, captured=None):
    legacy = snapshot_file("restore-biometric")
    legacy_label = legacy.with_suffix(".label.enc")
    vault = legacy.with_name("firefox-private-tabs-library.enc")
    vault.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with vault.with_suffix(".lock").open("ab") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        entries = load_encrypted(vault, password, MAX_VAULT) if vault.exists() else []
        if operation == "save":
            name = backup_name(request)
            if any(entry["session"]["urls"] == captured["urls"]
                   and entry["session"].get("scope") == captured.get("scope") for entry in entries):
                return library_reply("already_saved", entries, legacy)
            if captured.get("scope") is None and legacy.exists():
                try:
                    if load_snapshot(legacy, password)["urls"] == captured["urls"]:
                        return library_reply("already_saved", entries, legacy)
                except StatusError:
                    # An older backup with a different key stays separate.
                    pass
            if len(entries) >= MAX_SESSIONS:
                raise StatusError("library_full")
            now = int(time.time())
            entries.insert(0, {"id": uuid4().hex, "name": name, "savedAt": now,
                               "session": captured})
        elif operation in {"restore", "delete", "rename"}:
            entry_id = request.get("id")
            entry = next((item for item in entries if item["id"] == entry_id), None)
            if entry_id == LEGACY_ID:
                snapshot = load_snapshot(legacy, password)
                if operation == "restore":
                    return snapshot
                if operation == "rename":
                    label = {"name": backup_name(request), "mtime": legacy.stat().st_mtime_ns}
                    save_encrypted(legacy_label, password, encode(label))
                    return library_reply("renamed", entries, legacy)
                legacy.unlink()
                legacy_label.unlink(missing_ok=True)
                return library_reply("deleted", entries, legacy)
            elif entry is None:
                raise StatusError("backup_missing")
            elif operation == "restore":
                validate_session(entry["session"])
                return entry["session"]
            elif operation == "rename":
                entry["name"] = backup_name(request)
            else:
                entries.remove(entry)
        if operation in {"save", "delete", "rename"}:
            data = encode(entries)
            if len(data) > MAX_VAULT:
                raise StatusError("library_full")
            save_encrypted(vault, password, data)
        status = {"list": "listed", "save": "saved", "delete": "deleted", "rename": "renamed"}
        return library_reply(status[operation], entries, legacy)


def library_reply(status, entries, legacy):
    metadata = [
        {key: entry[key] for key in ("id", "name", "savedAt")}
        | ({"scope": "regular"} if entry["session"].get("scope") == "regular" else {})
        for entry in entries
    ]
    try:
        modified = legacy.stat()
    except FileNotFoundError:
        return {"status": status, "sessions": metadata}
    metadata.append({"id": LEGACY_ID, "name": "Previous backup", "savedAt": int(modified.st_mtime)})
    return {"status": status, "sessions": metadata}


def apply_legacy_label(reply, password):
    legacy = snapshot_file("restore-biometric")
    for entry in reply.get("sessions", []):
        if entry["id"] != LEGACY_ID:
            continue
        try:
            label = load_encrypted(legacy.with_suffix(".label.enc"), password)
            if label["mtime"] == legacy.stat().st_mtime_ns:
                entry["name"] = label["name"]
        except (StatusError, FileNotFoundError):
            pass
        break
    return reply


def open_tab_request(request):
    scope = request.get("scope")
    if scope is not None and scope not in ("regular", "private"):
        raise StatusError("unsupported_scope")
    url = request.get("url")
    if (not isinstance(url, str) or not 1 <= len(url.encode()) <= MAX_LINK_BYTES
            or any(char.isspace() or ord(char) < 32 for char in url)
            or "\\" in url):
        raise StatusError("invalid_link")
    try:
        parsed = urlsplit(url)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname or parsed.username is not None:
            raise ValueError()
        _ = parsed.port
    except ValueError:
        raise StatusError("invalid_link") from None
    message = {"action": "openTab" if scope is None else "openScopedTab", "url": url}
    if scope is not None:
        message["scope"] = scope
    if "windowId" in request or "expectedCount" in request:
        window = request.get("windowId")
        count = request.get("expectedCount")
        if type(window) is not int or window < 0 or type(count) is not int or count < 1:
            raise StatusError("window_changed" if scope == "regular" else "private_window_changed")
        message.update(windowId=window, expectedCount=count)
    return message


def handle(request, browser_in, browser_out):
    action = request.get("action")
    if action == "open_tab":
        response = exchange(browser_in, browser_out, open_tab_request(request))
        status = response.get("status")
        return {"status": status if status in OPEN_TAB_RESULTS else "addon_update"}
    if action == "windows":
        reply = exchange(browser_in, browser_out, {"action": "windows"})
        if reply.get("status") != "windows":
            return {"status": "reload_addon"}
        return window_counts(reply)
    password = password_bytes(request.get("password"), action)
    if action == "sessions":
        operation = request.get("operation")
        if operation == "save_regular":
            captured = capture_regular(browser_in, browser_out, request)
            return session_library("save", request, password, captured)
        if operation == "save":
            close_after_save = request.get("closeAfterSave") is True
            captured = capture(browser_in, browser_out, close_after_save,
                               request.get("chooseWindow") is True, request.get("windowId"),
                               request.get("expectedCount"))
            if captured["status"] == "choose_private_window":
                return captured
            reply = session_library(operation, request, password, captured["session"])
            if close_after_save:
                reply["closeStatus"] = close_saved_window(browser_in, browser_out, captured["closeToken"])
            return reply
        if operation in {"restore", "restore_regular"}:
            session = session_library("restore", request, password)
            if (session.get("scope") == "regular") != (operation == "restore_regular"):
                raise StatusError("addon_update")
            return {"status": restore(session, browser_in, browser_out)}
        return {"status": "failed"}
    if action in {"save", "save-biometric"}:
        session = capture(browser_in, browser_out)["session"]
        save_encrypted(snapshot_file(action), password, encode(session))
        return "saved"
    if action in {"restore", "restore-biometric"}:
        return restore(load_snapshot(snapshot_file(action), password), browser_in, browser_out)
    return "failed"


def serve(browser_in, browser_out):
    folder = runtime_folder()
    folder.mkdir(mode=0o700, exist_ok=True)
    path = folder / "bridge.sock"
    with (folder / "host.lock").open("ab") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        path.unlink(missing_ok=True)
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
                server.bind(str(path))
                server.listen(2)
                while True:
                    readable, _, _ = select.select([server, browser_in], [], [])
                    if browser_in in readable:
                        return
                    with server.accept()[0] as client:
                        _, uid, _ = struct.unpack("3i", client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
                        if uid != os.getuid():
                            continue
                        client.settimeout(3)
                        with client.makefile("rwb") as stream:
                            request = {}
                            try:
                                request = read_frame(stream)
                                status = handle(request, browser_in, browser_out)
                            except StatusError as error:
                                status = error.args[0] if error.args[0] in STATUSES else "failed"
                            except (EOFError, TimeoutError, BrokenPipeError):
                                return
                            except Exception:
                                status = "failed"
                            try:
                                reply = status if isinstance(status, dict) else {"status": status}
                                if request.get("action") == "sessions":
                                    reply["library"] = 1
                                write_frame(stream, reply)
                            except OSError:
                                continue
        finally:
            path.unlink(missing_ok=True)


def open_bridge(action):
    path = runtime_folder() / "bridge.sock"
    deadline = time.monotonic() + (20 if action.startswith("restore") else 0)
    started = False
    while True:
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.settimeout(40)
        try:
            client.connect(str(path))
            return client
        except (FileNotFoundError, ConnectionRefusedError):
            client.close()
        if time.monotonic() >= deadline:
            raise StatusError("firefox_unavailable")
        if not started:
            window_flag = "--new-window" if action == "restore_regular" else "--private-window"
            subprocess.Popen(["firefox", window_flag, "about:blank"],
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
            started = True
        time.sleep(0.25)


def command(action):
    try:
        password = sys.stdin.buffer.read(MAX_PASSWORD + 1).decode()
        password_bytes(password, action)
        if action.startswith("restore") and not snapshot_file(action).is_file():
            return "backup_missing"
        with open_bridge(action) as client, client.makefile("rwb") as stream:
            write_frame(stream, {"action": action, "password": password})
            status = read_frame(stream).get("status")
        return status if status in STATUSES else "failed"
    except StatusError as error:
        return error.args[0] if error.args[0] in STATUSES else "failed"
    except Exception:
        return "failed"


def sessions_command():
    try:
        raw = sys.stdin.buffer.read(MAX_SESSION_REQUEST + 1)
        if len(raw) > MAX_SESSION_REQUEST:
            return {"status": "invalid_link"}
        request = json.loads(raw)
        operation = request.get("operation")
        if operation == "windows":
            with open_bridge(operation) as client, client.makefile("rwb") as stream:
                write_frame(stream, {"action": "windows"})
                reply = read_frame(stream)
            if reply.get("status") != "windows":
                return {"status": "reload_addon"}
            return window_counts(reply)
        if operation == "open_tab":
            message = open_tab_request(request)
            message["action"] = operation
            with open_bridge(operation) as client, client.makefile("rwb") as stream:
                write_frame(stream, message)
                status = read_frame(stream).get("status")
            allowed = OPEN_TAB_RESULTS | {"addon_update"}
            return {"status": status if status in allowed else "reload_addon"}
        if operation not in SESSION_ACTIONS:
            raise ValueError("Invalid operation")
        password = password_bytes(request.get("password"), "sessions")
        if operation in {"list", "delete", "rename"}:
            return apply_legacy_label(session_library(operation, request, password), password)
        with open_bridge(operation) as client, client.makefile("rwb") as stream:
            write_frame(stream, request | {"action": "sessions"})
            reply = read_frame(stream)
        if reply.pop("library", None) != 1:
            return {"status": "reload_addon"}
        return apply_legacy_label(reply, password)
    except StatusError as error:
        return {"status": error.args[0] if error.args[0] in STATUSES else "failed"}
    except Exception:
        return {"status": "failed"}


if __name__ == "__main__":
    os.umask(0o077)
    if len(sys.argv) == 2 and sys.argv[1] in {"save", "restore", "save-biometric", "restore-biometric"}:
        print(command(sys.argv[1]))
    elif sys.argv[1:] == ["sessions"]:
        print(encode(sessions_command()).decode())
    elif sys.argv[1:] == ["serve"]:
        try:
            serve(sys.stdin.buffer, sys.stdout.buffer)
        except (OSError, ValueError):
            sys.exit(1)
