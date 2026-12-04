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
MAX_PASSWORD = 1024
MAX_SESSIONS = 64
MAX_VAULT = 32 * MAX_FRAME
SESSION_ACTIONS = {"list", "save", "restore", "delete", "rename"}
LEGACY_ID = "legacy"
LENGTH = struct.Struct("=I")
STATUSES = {
    "saved", "restored", "select_private_window", "unsupported_tabs", "snapshot_too_large",
    "backup_missing", "wrong_passphrase", "firefox_unavailable", "failed",
    "library_full", "invalid_name",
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
    if not isinstance(value, dict) or set(value) != {"urls", "active"}:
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


def capture(browser_in, browser_out):
    reply = exchange(browser_in, browser_out, {"action": "save"})
    status = reply.get("status")
    if status != "captured":
        raise StatusError(status if status in {"select_private_window", "unsupported_tabs"} else "failed")
    session = reply.get("session")
    validate_session(session)
    return session


def restore(session, browser_in, browser_out):
    reply = exchange(browser_in, browser_out, {"action": "restore", "session": session})
    return "restored" if reply.get("status") == "restored" else "failed"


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
            if len(entries) >= MAX_SESSIONS:
                raise StatusError("library_full")
            now = int(time.time())
            entries.insert(0, {"id": uuid4().hex, "name": backup_name(request), "savedAt": now,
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
    metadata = [{key: entry[key] for key in ("id", "name", "savedAt")} for entry in entries]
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


def handle(request, browser_in, browser_out):
    action = request.get("action")
    password = password_bytes(request.get("password"), action)
    if action == "sessions":
        operation = request.get("operation")
        if operation == "save":
            return session_library(operation, request, password, capture(browser_in, browser_out))
        if operation == "restore":
            session = session_library(operation, request, password)
            return {"status": restore(session, browser_in, browser_out)}
        return {"status": "failed"}
    if action in {"save", "save-biometric"}:
        session = capture(browser_in, browser_out)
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
            subprocess.Popen(["firefox", "--private-window", "about:blank"],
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
        request = json.loads(sys.stdin.buffer.read(4097))
        operation = request.get("operation")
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
