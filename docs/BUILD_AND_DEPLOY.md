# Build and deployment

## Fresh Android checkout

Install Flutter with the Dart version required by pubspec.yaml, Android SDK 37 and the NDK, a Gradle-compatible JDK, Python 3, and the Go version pinned in native/tsnet/go.mod. Set your local Android and Flutter SDK paths in android/local.properties before running Gradle directly.

```powershell
flutter pub get
.\scripts\build_tsnet.ps1 -AndroidSdk <sdk-path> -JavaDirectory <jdk-path>
python scripts/package_customization.py
flutter build apk --debug
```

The generated tsnet AAR, carrier patcher DEX and root module ZIPs are local build outputs. The carrier backend packages code only and derives its database from the target firmware on the phone. No vendor database is needed in the checkout. See [carrier override](CARRIER_OVERRIDE.md) for compatibility and local fixture checks.

Wirehelm retains the Android application ID and updater compatibility of Node Cockpit. Updating an installed copy still requires the original signing certificate.

If the Flutter JIT launcher crashes on Windows, use the [AOT build workaround](WINDOWS_FLUTTER_AOT_BUILD.md). After Flutter changes, build a fresh app library with the Android target and Dart plugin registration.

See [code map](CODE_MAP.md) for ownership and [current handoff](CODEX_HANDOFF.md) for the latest tested build. Version numbers below are examples; choose the next build code above the installed app. Keep the package and signing key unchanged.

## Standard update build

From the project root:

```powershell
.\scripts\build_update.ps1 -BuildNumber <next-code>
```

The script packages customization backend assets, builds an ARM64 release, verifies Xposed metadata, and publishes the downloader alias plus version sidecars. See [remote updates](REMOTE_UPDATES.md) for the phone workflow.

## Linux deployment pipeline

Run the pipeline after updating `pubspec.yaml` and `android/local.properties` together. Pass the checks that cover the change and a trusted APK from the previous signed release. For example:

```sh
python3 scripts/deploy_android.py \
  --reference-apk build/artifacts/Wirehelm-1.41.0-build379.apk \
  --analyze lib/screens/peripherals_screen.dart \
  --native-test :app:testDebugUnitTest=com.example.remote_control.RedmiBudsProtocolTest \
  --install --pixel-serial PIXEL_HARDWARE_SERIAL \
  --remote-adb WIREHELM_HOST:PORT
```

Use Python 3.11 or later. The runner reuses the existing offline Gradle and Android setup. Set `--toolchain` for a different local installation. `--flutter-test`, `--native-test`, and `--python-test` select focused checks. Use `--package-customization` when root backend assets need regenerating. Use `--apk` to verify or deploy an existing signed artifact. Omit `--install` for a build and package check only.

For deployment, it checks the hardware serial before trying local wireless ADB. If the local path is unavailable or installation cannot be confirmed, it can use the authorized Remote ADB endpoint. Remote ADB uploads and verifies 8 MiB parts before opening the Android installer. If the transfer is interrupted, rerun with the same signed APK to reuse parts that already match. The installer only runs after the assembled APK matches the host hash. If the relay drops during replacement, the runner reconnects and checks the installed build and hash. The staging directory is cleaned after verification succeeds. An installed APK with the same hash is left in place. A different APK with the same build number or a downgrade requires a version correction. The runner never clears app data. Use `--remote-only` to skip local wireless ADB when checking the relay directly.

Each run prints a short result and saves `summary.json` and `commands.log` under `build/deploy/`. The summary records the test stages, artifact digest, attempted transports, and installation verification. `--hook-version` optionally checks the recorded hook version against the current SystemUI PID and boot with existing root access. A hook mismatch remains unverified until an authorized reload. The pipeline does not restart SystemUI, simulate phone input, publish the updater alias, or push to Git.

## Direct Gradle build

### CachyOS

With the Android SDK, JDK and Flutter configured and the native dependencies already built, run from the repository root:

```sh
sh android/gradlew -p android --max-workers=1 -Ptarget-platform=android-arm64 :app:assembleRelease
python3 scripts/verify_customization_apk.py build/app/outputs/apk/release/app-release.apk
```

The installed Gradle version matching the wrapper can also run these tasks. Specifying ARM64 selects the Flutter engine for the Pixel. A direct build leaves updater publication as a separate step.

### Windows

Use this when only Flutter/Java/Kotlin changed and existing backend assets/native libraries are current:

```powershell
$env:JAVA_HOME='C:\Program Files\Android\Android Studio\jbr'
$env:Path="$env:JAVA_HOME\bin;$env:Path"
Push-Location android
try {
  .\gradlew.bat --no-daemon --max-workers=1 --console plain `
    '-Dorg.gradle.jvmargs=-Xmx2g -XX:MaxMetaspaceSize=1g -XX:TieredStopAtLevel=1 -Dfile.encoding=UTF-8' `
    -q :app:assembleRelease
} finally { Pop-Location }
```

Update pubspec.yaml and android/local.properties versionName/versionCode together. Do not edit production sources while a build is running. Root backend asset changes require scripts/package_customization.py first. A direct Gradle build does not publish the update alias automatically.

Artifacts:

- build/app/outputs/apk/release/app-release.apk
- build/app/outputs/flutter-apk/node-cockpit-update.apk (the in-app downloader's normal path)
- Wirehelm-<version>-build<code>.apk (reviewable named release)

Copy the verified final APK to the named release and downloader alias. If using the updater's lightweight availability check, publish its matching .apk.json sidecar as scripts/build_update.ps1 does. Avoid publishing an incomplete build.

```powershell
python scripts/verify_customization_apk.py build/app/outputs/apk/release/app-release.apk
```

Inspect the actual APK version with Android SDK aapt and compare hashes when copying/transferring. Never bypass the updater's downgrade or certificate checks to mask a stale artifact.

## Native Tailscale changes

Use scripts/build_tsnet.ps1 after editing native/tsnet/bridge. Inspect native/tsnet/README.md for pinned tool/runtime requirements. The Android AAR is android/app/libs/tsnet.aar; generated source bindings must expose any new Go API before Kotlin callers can build. Cached tools live under .tools/ in this workspace. Go-only changes still need a new APK after replacing the AAR. Flutter-only/native-customization-only changes do not require rebuilding Go.

## Narrow checks when authorized

```powershell
flutter analyze --no-pub lib/screens/network_speed_screen.dart lib/screens/local_customization_screen.dart lib/customization/network_indicator_preview.dart
flutter test --no-pub test/network_speed_screen_test.dart test/network_indicator_preview_test.dart test/saved_device_setups_test.dart
```

Native tests: from android/, run :customization:testDebugUnitTest with --tests naming the relevant class. Apply the JAVA_HOME/JVM limits above. Do not claim phone graphics are validated by a successful unit test.

Use --no-pub for focused Flutter checks when dependencies are already resolved. If direct Gradle compilation fails on a generated reference to `IntegrationTestPlugin` after running tests, run `flutter build apk --release --config-only --target-platform android-arm64` from the repository root, then rerun Gradle. Let this command run its default pub step so Flutter regenerates the Android plugin list for release.

## Phone deployment

```powershell
adb devices -l
adb mdns services
adb -s <connected-serial> install -r <absolute-final-apk>
adb -s <connected-serial> shell dumpsys package com.example.remote_control
```

App-only code updates do not require a SystemUI restart. Injected renderer code changes require a HOOK_VERSION bump and one controlled reload; verify the loaded version after restart. A reload can require the user to unlock normally. Do not uninstall/clear data to update: that destroys settings and the embedded tailnet identity.

Regular wireless ADB and app-hosted remote ADB have different lifetimes. An app update can terminate its own temporary remote relay; regular wireless ADB avoids that dependency. For remote-only deployment, follow REMOTE_ADB.md and read the latest handoff rather than inventing listener ports or weakening authorization/firewall protection.

## What each success proves

Build success proves compilation/packaging, not installed state. APK verification checks the artifact; adb install success plus package inspection establishes installation. A loaded HOOK_VERSION/PID check establishes injected code activation; matching settings revisions establish reported synchronization. Actual graphics/input require a scoped phone reproduction. Keep these checkpoints separate when reporting results. See [behavior guide section9](BEHAVIOR_GUIDE.md#9-update-and-deployment-success-boundaries). Documentation-only updates require no APK build or phone mutation.

## Release record

Record the current source build, updater build, most recent device verification and active follow-ups in CODEX_HANDOFF.md. Keep older release evidence in the archive. See [artifact retention](BUILD_ARTIFACT_RETENTION.md) before pruning generated files.

### JBR25 collector crash workaround (121)

If the bundled JBR25 build daemon crashes in a parallel G1 GC thread with EXCEPTION_ACCESS_VIOLATION (for example android/hs_err_pid10368.log), adding `-XX:+UseSerialGC` to the existing Gradle JVM arguments completed the121 builds on this PC. This is a host build workaround, not an Android/runtime policy change. Preserve the crash evidence and distinguish JVM crashes from source compilation errors.
