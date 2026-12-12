#!/usr/bin/env python3
"""Build, verify and optionally install a Wirehelm release from a Linux checkout."""

import argparse
from contextlib import contextmanager
from dataclasses import asdict, dataclass
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.example.remote_control"
ARTIFACTS = ROOT / "build" / "artifacts"


class PipelineError(Exception):
    pass


@dataclass
class Stage:
    name: str
    status: str
    seconds: float
    detail: str = ""


class Runner:
    def __init__(self, folder):
        self.folder = folder
        self.env = os.environ.copy()
        self.stages = []
        self.artifact = None
        self.transport = None
        self.digest = None
        self.install_attempts = []
        self.hook = "not checked"
        self.live = "not run"
        self.log = folder / "commands.log"

    def command(self, argv, timeout=60, check=True):
        argv = list(map(str, argv))
        with self.log.open("a", encoding="utf-8") as log:
            print(f"\n$ {shlex.join(argv)}", file=log, flush=True)
            try:
                result = subprocess.run(argv, cwd=ROOT, env=self.env, text=True,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                        timeout=timeout, errors="replace", check=False)
            except subprocess.TimeoutExpired as error:
                partial = error.output or b""
                print(partial.decode(errors="replace") if isinstance(partial, bytes) else partial, file=log)
                print(f"Timed out after {timeout}s", file=log)
                if check:
                    raise PipelineError(f"{Path(argv[0]).name} timed out. See commands.log.") from error
                return None
            except OSError as error:
                raise PipelineError(f"Could not run {Path(argv[0]).name}: {error.strerror}") from error
            print(result.stdout, file=log)
            if check and result.returncode:
                raise PipelineError(f"{Path(argv[0]).name} exited with status {result.returncode}. See commands.log.")
            return result

    @contextmanager
    def stage(self, name):
        start = time.monotonic()
        try:
            yield
        except Exception as error:
            self.stages.append(Stage(name, "failed", round(time.monotonic() - start, 1), str(error)))
            raise
        else:
            self.stages.append(Stage(name, "passed", round(time.monotonic() - start, 1)))

    def adb(self, *args, serial=None, timeout=8):
        return self.command(["adb", *([] if serial is None else ["-s", serial]), *args],
                            timeout=timeout, check=False)

    def summary(self):
        status = "failed" if any(step.status == "failed" for step in self.stages) else "passed"
        report = {
            "status": status, "stages": [asdict(step) for step in self.stages],
            "artifact": str(self.artifact) if self.artifact else None, "sha256": self.digest,
            "transport": self.transport, "install_attempts": self.install_attempts,
            "hook_activation": self.hook, "user_visible_validation": self.live,
            "log": str(self.log),
        }
        summary = self.folder / "summary.json"
        summary.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        for step in self.stages:
            print(f"{step.status.upper():7} {step.name} ({step.seconds}s)"
                  + (f" · {step.detail}" if step.detail else ""))
        if self.artifact:
            print(f"APK {self.artifact}")
        if self.transport:
            print(f"Verified on Pixel via {self.transport}")
        print(f"Summary {summary}")
        return status


def result_text(result):
    if result is None or result.returncode:
        return ""
    return result.stdout.strip()


def version(root=ROOT):
    pubspec = (root / "pubspec.yaml").read_text()
    match = re.search(r"(?m)^version:\s*([\w.-]+)\+(\d+)\s*$", pubspec)
    if not match:
        raise PipelineError("Missing version name and build number in pubspec.yaml.")
    name, code = match.groups()
    properties = dict(line.split("=", 1) for line in (root / "android/local.properties").read_text().splitlines()
                      if "=" in line and not line.lstrip().startswith("#"))
    if properties.get("flutter.versionName") != name or properties.get("flutter.versionCode") != code:
        raise PipelineError("Version in android/local.properties must match pubspec.yaml.")
    return name, int(code)


def configure_tools(run, args):
    root = args.toolchain
    java = Path(run.env.get("JAVA_HOME", root / "java"))
    sdk = Path(run.env.get("ANDROID_HOME") or run.env.get("ANDROID_SDK_ROOT") or (root / "android"))
    run.env.update({"JAVA_HOME": str(java), "ANDROID_HOME": str(sdk), "ANDROID_SDK_ROOT": str(sdk)})
    path = os.pathsep.join([str(java / "bin"), str(root / "flutter/bin"), run.env["PATH"]])
    run.env["PATH"] = path
    build_tools = [p for p in (sdk / "build-tools").glob("*")
                   if (p / "apksigner").is_file() and (p / "aapt").is_file()]
    if not build_tools:
        raise PipelineError("Android SDK build-tools with apksigner and aapt are required.")
    latest = max(build_tools, key=lambda p: tuple(map(int, re.findall(r"\d+", p.name))))
    gradle_url = (ROOT / "android/gradle/wrapper/gradle-wrapper.properties").read_text()
    gradle_version = re.search(r"gradle-([\d.]+)-(?:all|bin)\.zip", gradle_url)
    gradle = root / f"gradle-{gradle_version[1] if gradle_version else ''}" / "bin/gradle"
    base = [gradle] if gradle.is_file() else ["sh", ROOT / "android/gradlew"]
    config = ["-p", "android", "--offline", "--no-daemon", "--max-workers=2", "--console=plain",
              "-Dorg.gradle.jvmargs=-Xmx3g -XX:MaxMetaspaceSize=1g -XX:+UseSerialGC -Dfile.encoding=UTF-8",
              "-Ptarget-platform=android-arm64"]
    return latest, [*base, *config]


def certificates(run, tools, apk):
    output = run.command([tools / "apksigner", "verify", "--print-certs", apk]).stdout
    values = re.findall(r"(?m)^Signer #\d+ certificate SHA-256 digest: ([\da-fA-F]{64})$", output)
    if not values:
        raise PipelineError(f"No verified signing certificate in {Path(apk).name}.")
    return set(value.lower() for value in values)


def verify_apk(run, tools, apk, name, code, previously_signed):
    output = run.command([tools / "aapt", "dump", "badging", apk]).stdout
    match = re.search(r"(?m)^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", output)
    if not match or match.groups() != (PACKAGE, str(code), name):
        raise PipelineError("APK package or version differs from the requested release.")
    if certificates(run, tools, apk) != certificates(run, tools, previously_signed):
        raise PipelineError("The release and reference APK use different signing certificates.")
    run.command([sys.executable, ROOT / "scripts/verify_customization_apk.py", apk])
    return file_hash(apk)


def file_hash(file):
    with Path(file).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def build_release(run, gradle):
    result = run.command([*gradle, ":app:assembleRelease"], timeout=900, check=False)
    if result_text(result):
        return
    if result and result.returncode == 0:
        return
    if result and re.search(r"IntegrationTestPlugin", result.stdout):
        with run.stage("regenerate Flutter release plugin registration"):
            run.command(["flutter", "build", "apk", "--release", "--config-only",
                         "--target-platform", "android-arm64"], timeout=600)
        run.command([*gradle, ":app:assembleRelease"], timeout=900)
        return
    raise PipelineError("The Android release build failed. See commands.log.")


def listed_devices(run):
    result = run.adb("devices")
    return [line.split()[0] for line in result_text(result).splitlines()
            if len(line.split()) >= 2 and line.split()[1] == "device"]


def eligible(run, pixel_serial, local_serial=None, remote=None):
    if remote:
        candidates = [remote]
    else:
        candidates = [serial for serial in listed_devices(run)
                      if serial.endswith("._adb-tls-connect._tcp") or serial.startswith("adb-") and "." in serial]
        if local_serial:
            candidates = [serial for serial in listed_devices(run) if serial == local_serial]
    for serial in candidates:
        confirmed = result_text(run.adb("shell", "getprop", "ro.serialno", serial=serial))
        if confirmed == pixel_serial:
            yield serial


def installed_code(run, serial):
    text = result_text(run.adb("shell", "pm", "list", "packages", "--show-versioncode", PACKAGE, serial=serial))
    match = re.search(rf"(?m)^package:{re.escape(PACKAGE)}\s+versionCode:(\d+)\s*$", text)
    return int(match[1]) if match else None


def remote_hash(run, serial, path):
    hashed = result_text(run.adb("shell", "sha256sum", path, serial=serial, timeout=30))
    match = re.match(r"([a-fA-F\d]{64})\s", hashed)
    return match[1].lower() if match else None


def installed_hash(run, serial):
    output = result_text(run.adb("shell", "pm", "path", PACKAGE, serial=serial))
    path = next((line.removeprefix("package:") for line in output.splitlines()
                 if re.fullmatch(r"package:/[a-zA-Z0-9/._=+~-]+/base\.apk", line)), None)
    return remote_hash(run, serial, path) if path else None


def probe_transport(run, args, remote):
    if remote:
        run.adb("connect", args.remote_adb)
    selected = next(eligible(run, args.pixel_serial, args.local_adb, args.remote_adb if remote else None), None)
    if selected or not remote:
        return selected
    # A stale TCP transport can make adb connect say "already connected" even
    # when the server marks it offline. Reconnect only the configured endpoint.
    result = result_text(run.adb("devices"))
    if any(line.split()[:2] == [args.remote_adb, "offline"] for line in result.splitlines()):
        run.adb("disconnect", args.remote_adb)
        run.adb("connect", args.remote_adb)
        return next(eligible(run, args.pixel_serial, remote=args.remote_adb), None)
    return None


def verify_installed(run, serial, code, digest):
    return installed_code(run, serial) == code and installed_hash(run, serial) == digest


REMOTE_PART_BYTES = 8 * 1024 * 1024


def remote_stage_dir(digest):
    return f"/data/local/tmp/wirehelm-stage-{digest}"


def stage_remote_apk(run, args, serial, apk, digest):
    """Upload a resumable, content-addressed APK without opening an install session."""
    folder = remote_stage_dir(digest)
    staged = f"{folder}/update.apk"
    if remote_hash(run, serial, staged) == digest:
        run.install_attempts.append("Remote ADB: reusing verified staged APK")
        return serial, staged
    created = run.adb("shell", "mkdir", "-p", folder, serial=serial)
    if created is None or created.returncode:
        raise PipelineError("Could not create the Remote ADB staging directory.")
    parts = []
    reused = 0
    with Path(apk).open("rb") as source, tempfile.TemporaryDirectory(prefix="wirehelm-upload-") as temp:
        for index, data in enumerate(iter(lambda: source.read(REMOTE_PART_BYTES), b"")):
            name = f"part-{index:03d}"
            destination = f"{folder}/{name}"
            part_hash = hashlib.sha256(data).hexdigest()
            if remote_hash(run, serial, destination) == part_hash:
                reused += 1
            else:
                local = Path(temp) / name
                local.write_bytes(data)
                for attempt in range(2):
                    run.adb("push", local, destination, serial=serial, timeout=180)
                    if remote_hash(run, serial, destination) == part_hash:
                        break
                    if not attempt:
                        serial = probe_transport(run, args, True)
                        if not serial:
                            break
                        if remote_hash(run, serial, destination) == part_hash:
                            break
                else:
                    serial = None
                if not serial:
                    raise PipelineError(f"Remote ADB upload stopped at part {index + 1}. Verified parts will be reused on retry.")
            parts.append(destination)
    if not parts:
        raise PipelineError("The APK is empty.")
    command = "cat " + " ".join(map(shlex.quote, parts)) + " > " + shlex.quote(staged)
    assembled = run.adb("shell", command, serial=serial, timeout=60)
    if assembled is None or assembled.returncode or remote_hash(run, serial, staged) != digest:
        raise PipelineError("The staged APK could not be verified. Nothing was installed.")
    # The verified full copy is the retry point now. Keep only one full APK on
    # the device before starting the replacement.
    run.adb("shell", "rm", "-f", *parts, serial=serial)
    run.install_attempts.append(f"Remote ADB: verified {len(parts)} upload parts ({reused} reused)")
    return serial, staged


def install(run, args, apk, code, digest):
    # Before retrying after a relay drop, inspect the package. Replacing
    # Wirehelm can tear down the Remote ADB channel before adb prints Success.
    attempted_devices = False
    for remote in ((True,) if args.remote_only else (False, True)):
        if remote and not args.remote_adb:
            continue
        transport = "Remote ADB" if remote else "local wireless ADB"
        serial = probe_transport(run, args, remote)
        if not serial:
            run.install_attempts.append(f"{transport} unavailable or device identity did not match")
            continue
        attempted_devices = True
        existing = installed_code(run, serial)
        if existing is None:
            run.install_attempts.append(f"{transport}: could not verify an existing Wirehelm installation")
            continue
        if existing > code:
            raise PipelineError(f"Pixel is already on newer build {existing}. Downgrade skipped.")
        if existing == code:
            if verify_installed(run, serial, code, digest):
                run.install_attempts.append(f"{transport}: matching APK already installed")
                if remote:
                    clean_stage(run, serial, digest)
                return transport
            raise PipelineError("Same build number on Pixel with an unknown or different APK. Use a new build number.")

        if remote:
            serial, staged = stage_remote_apk(run, args, serial, apk, digest)
            # A staged transfer may take minutes. Recheck before replacing the app.
            current = installed_code(run, serial)
            if current is None or current > code:
                raise PipelineError("Could not safely confirm the installed build after upload.")
            if current == code:
                if not verify_installed(run, serial, code, digest):
                    raise PipelineError("A different APK with this build number appeared during upload.")
                clean_stage(run, serial, digest)
                return transport
            push = run.adb("shell", "pm", "install", "-r", staged, serial=serial, timeout=100)
        else:
            push = run.adb("install", "-r", apk, serial=serial, timeout=150)
        if push and re.search(r"INSTALL_FAILED_(?:UPDATE_INCOMPATIBLE|VERSION_DOWNGRADE)", push.stdout):
            raise PipelineError("Android rejected the update because of a signing or version mismatch. See commands.log.")
        run.install_attempts.append(f"{transport}: installer {'returned success' if 'Success' in result_text(push) else 'did not return success'}")
        for delay in (0, 3, 5, 8):
            if delay:
                time.sleep(delay)
            current = probe_transport(run, args, remote)
            if current and verify_installed(run, current, code, digest):
                if remote:
                    clean_stage(run, current, digest)
                return transport
        run.install_attempts.append(f"{transport}: installation could not be verified")
    if not attempted_devices:
        raise PipelineError("No matching Pixel reachable on local wireless ADB or configured Remote ADB.")
    raise PipelineError("Pixel installation could not be verified.")


def clean_stage(run, serial, digest):
    # Digest comes from the verified host artifact, never a device response.
    run.adb("shell", "rm", "-rf", remote_stage_dir(digest), serial=serial)


def native_test(run, gradle, task, target):
    result = run.command([*gradle, task, "--tests", target], timeout=600, check=False)
    if result is not None and result.returncode == 0:
        return
    protocol_test = target == "com.example.remote_control.RedmiBudsProtocolTest" and task.startswith(":app:")
    if protocol_test and result and re.search(r"No cached version|Cannot locate tasks", result.stdout):
        with run.stage("Redmi protocol JVM fallback"):
            run.command([sys.executable, "-m", "unittest", "test.redmi_jvm_test"], timeout=120)
        return
    raise PipelineError("The Gradle unit test failed. See commands.log.")


def arguments():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--toolchain", type=Path, default=Path.home() / ".local/share/wirehelm-build-tools")
    p.add_argument("--reference-apk", type=Path, required=True, help="trusted previously signed APK")
    p.add_argument("--apk", type=Path, help="verify/deploy an existing APK instead of building")
    p.add_argument("--analyze", nargs="+", default=[], help="Dart source paths to analyze")
    p.add_argument("--flutter-test", nargs="+", default=[], help="focused Flutter test paths")
    p.add_argument("--python-test", nargs="+", default=[], help="Python unittest module names")
    p.add_argument("--native-test", action="append", default=[], metavar="GRADLE_TASK=CLASS",
                   help="e.g. :app:testDebugUnitTest=com.example.remote_control.RedmiBudsProtocolTest")
    p.add_argument("--package-customization", action="store_true", help="regenerate changed root backend assets")
    p.add_argument("--install", action="store_true", help="update the identified Pixel in place")
    p.add_argument("--pixel-serial", help="expected Android hardware serial")
    p.add_argument("--local-adb", help="restrict to a particular paired wireless ADB name")
    p.add_argument("--remote-adb", help="authorized host:port from Wirehelm Remote ADB")
    p.add_argument("--remote-only", action="store_true", help="skip local wireless ADB for a remote verification or install")
    p.add_argument("--hook-version", type=int, help="check the hook version and its current SystemUI PID using existing root access")
    args = p.parse_args()
    if args.remote_only and (not args.install or not args.remote_adb):
        p.error("--remote-only requires --install and --remote-adb")
    if args.install and not args.pixel_serial:
        p.error("--install requires --pixel-serial")
    if args.remote_adb and not re.fullmatch(r"(?:[a-zA-Z0-9.-]+|\[[0-9a-fA-F:]+\]):[0-9]{1,5}", args.remote_adb):
        p.error("--remote-adb must be host:port or [IPv6]:port")
    if args.hook_version is not None and not args.install:
        p.error("--hook-version requires --install")
    return args


def main():
    args = arguments()
    folder = ROOT / "build/deploy" / dt.datetime.now().astimezone().strftime("%Y%m%d-%H%M%S-%f")
    folder.mkdir(parents=True)
    run = Runner(folder)
    try:
        with (folder.parent / "pipeline.lock").open("a") as lock:
            with run.stage("preflight"):
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError as error:
                    raise PipelineError("Another deployment is already running.") from error
                name, code = version()
                tools, gradle = configure_tools(run, args)
                if not args.reference_apk.is_file():
                    raise PipelineError("Trusted reference APK was not found.")
            if args.analyze:
                with run.stage("Flutter analysis"):
                    run.command(["flutter", "analyze", "--no-pub", *args.analyze], timeout=300)
            if args.flutter_test:
                with run.stage("Flutter tests"):
                    run.command(["flutter", "test", "--no-pub", "-r", "expanded", *args.flutter_test], timeout=600)
            if args.python_test:
                with run.stage("Python tests"):
                    run.command([sys.executable, "-m", "unittest", *args.python_test], timeout=300)
            for spec in args.native_test:
                with run.stage(f"native test {spec}"):
                    task, split, target = spec.partition("=")
                    if not split or not re.fullmatch(r":(?:app|customization):test\w*UnitTest", task) or not target:
                        raise PipelineError("Expected a supported Gradle unit test task and a class or glob.")
                    native_test(run, gradle, task, target)

            if args.package_customization:
                with run.stage("customization assets"):
                    run.command([sys.executable, ROOT / "scripts/package_customization.py"], timeout=300)
            if args.apk:
                apk = args.apk.resolve()
            else:
                with run.stage("release build"):
                    build_release(run, gradle)
                    apk = ROOT / "build/app/outputs/apk/release/app-release.apk"
            with run.stage("APK identity, signing and packaging"):
                run.digest = verify_apk(run, tools, apk, name, code, args.reference_apk.resolve())
                if args.apk:
                    run.artifact = apk
                else:
                    ARTIFACTS.mkdir(exist_ok=True)
                    run.artifact = ARTIFACTS / f"Wirehelm-{name}-build{code}.apk"
                    temporary = run.artifact.with_suffix(".apk.tmp")
                    shutil.copyfile(apk, temporary)
                    if run.artifact.exists() and file_hash(run.artifact) != run.digest:
                        destination = run.folder / run.artifact.name
                        temporary.replace(destination)
                        run.artifact = destination
                        raise PipelineError("This version already has a different APK. Preserved the candidate. Bump the build number before installation.")
                    temporary.replace(run.artifact)
            if args.install:
                with run.stage("Pixel installation and APK readback"):
                    run.transport = install(run, args, run.artifact, code, run.digest)
            if args.hook_version is not None:
                with run.stage("SystemUI hook activation"):
                    verify_hook(run, args)
    except PipelineError:
        pass
    except Exception as error:
        if not run.stages or run.stages[-1].status != "failed":
            run.stages.append(Stage("pipeline", "failed", 0, str(error)))
    return int(run.summary() == "failed")


def verify_hook(run, args):
    serial = probe_transport(run, args, run.transport == "Remote ADB")
    if not serial:
        raise PipelineError("Pixel disconnected before the read-only hook check.")
    pid = result_text(run.adb("shell", "pidof", "com.android.systemui", serial=serial))
    boot = result_text(run.adb("shell", "settings", "get", "global", "boot_count", serial=serial))
    if not pid.isdigit() or not boot.isdigit():
        raise PipelineError("Could not identify the current SystemUI process and boot.")
    path = f"/data/user_de/0/{PACKAGE}/shared_prefs/local_customization_v1.xml"
    pattern = 'name="hook(Pid|Version|Boot|State)"'
    command = shlex.join(["grep", "-E", pattern, path])
    raw = result_text(run.adb("shell", f"su -c {shlex.quote(command)}", serial=serial))
    fields = {name: value or content for name, value, content in re.findall(
        r'name="(hookPid|hookVersion|hookBoot|hookState)"(?: value="([^"]+)".*?>|>([^<]+)</string>)',
        raw,
    )}
    if (fields.get("hookVersion"), fields.get("hookPid"), fields.get("hookBoot")) != (str(args.hook_version), pid, boot):
        run.hook = "unverified"
        raise PipelineError("No matching hook report for the current SystemUI PID and boot. No restart was attempted.")
    run.hook = f"verified version {args.hook_version} ({fields.get('hookState', 'unknown state')})"


if __name__ == "__main__":
    sys.exit(main())
