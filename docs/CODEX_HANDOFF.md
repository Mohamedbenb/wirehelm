# Wirehelm handoff

## Installed build

Wirehelm **1.38.32 (338)** was installed in place over Remote ADB on the Pixel 10. Android reported version 1.38.32 and build 338. The installed base APK matched `build/artifacts/Wirehelm-1.38.32-build338.apk` with SHA-256 `9a1152fefbb01adbe566a66f3c10773b222fcebc13de4c4073de89017036f006`.

Live desktop now remembers capture width and FPS per device, keeps capture through temporary focus loss, and gives fullscreen controls a separate strip. The ARM64 release passed signing and Xposed entry checks. Static analysis was clean and 203 Flutter tests passed with 13 skipped. The CachyOS libav encoder passed synthetic motion, quality, scaling and rate-limit checks. The alternate GStreamer JPEG encoder was unavailable on this host. [Live desktop](REMOTE_DESKTOP.md#stream-and-controls)

## Hands-on checks

The last runtime hook check was on build 336. SystemUI reported hook 204, settings revisions matched at 5961, and the Edge panel reported zero errors. The network indicator was off in saved settings. [Settings delivery](BEHAVIOR_GUIDE.md#2-settings-accepted-delivered-drawn-and-reported)

On build 336, the user confirmed that the Edge remote keyboard shows one readable placeholder and PC power → Unlock PC displays the phone authentication prompt. [Edge controls](EDGE_PANEL.md#controls-page)

The live desktop changes were verified with generated frames and simulated Android lifecycle events. End-to-end quality, FPS and overlay behavior on the Pixel await hands-on confirmation. The status-bar network-speed readout and SSH session reuse across Edge controls also await on-device confirmation.

## Device and release constraints

- Pixel 10 `frankel` runs Android 17, SDK 37, build `CP4A.261105.040.A1`. Preserve KernelSU, ReSuSFS, signing keys and recovery points. Custota work is on hold. [OTA preparation](OTA_PREPARATION.md) · [Custota notes](CUSTOTA.md)
- Preserve the package `com.example.remote_control`, signing identity and stored settings. The Edge panel uses Card Glass, the handle uses Native Glass and the standalone engine is active. Android owns notification, Quick Settings, brightness and volume styling.
- The CachyOS updater serves build 338 at `build/app/outputs/flutter-apk/node-cockpit-update.apk` under the checkout. Its APK matches the installed hash above, and its adjacent JSON advertises 1.38.32 (338). [Remote updates](REMOTE_UPDATES.md)
- Photos work is on hold after the user verified background downloads. The Pixel controls which notifications can be dismissed on its lock screen.

See the [code map](CODE_MAP.md) for feature owners and the [deployment guide](BUILD_AND_DEPLOY.md) for release checks. Earlier device results and open checks are in the archived handoffs for [builds 308–335](history/HANDOFF_BUILDS_308-335.md) and [builds 274–297](history/HANDOFF_BUILDS_274-297.md).
