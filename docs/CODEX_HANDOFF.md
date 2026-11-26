# Wirehelm handoff

## Installed build

Wirehelm **1.38.34 (340)** was installed in place over local wireless ADB on the Pixel 10. Android reported version 1.38.34 and build 340. The installed base APK matched `build/artifacts/Wirehelm-1.38.34-build340.apk` with SHA-256 `bfc4ce0d0e48b828a37f48739c27a7ac916ecc574d4b587c854bc4c959fd3cd5`.

Live desktop now remembers capture width and FPS per device, keeps capture through temporary focus loss, and gives fullscreen controls a separate strip. Build 339 fixes a scaler overflow that could stop KDE capture during startup. Generated frames streamed to completion through a private PipeWire server at both 1920 × 1080 and 1280 × 720. The ARM64 release passed signing and Xposed entry checks. Build 340 reports when the SSH account has no graphical desktop at first login. Seventeen focused Flutter tests passed and three platform-specific tests were skipped. [Live desktop](REMOTE_DESKTOP.md#stream-and-controls)

## Hands-on checks

The last runtime hook check was on build 336. SystemUI reported hook 204, settings revisions matched at 5961, and the Edge panel reported zero errors. The network indicator was off in saved settings. [Settings delivery](BEHAVIOR_GUIDE.md#2-settings-accepted-delivered-drawn-and-reported)

On build 336, the user confirmed that the Edge remote keyboard shows one readable placeholder and PC power → Unlock PC displays the phone authentication prompt. [Edge controls](EDGE_PANEL.md#controls-page)

After the user approved the monitor chooser, the production worker captured and discarded 159 complete frames from the physical KDE desktop and remained active for the five-second check. The automated tests also covered generated frames and Android lifecycle events. End-to-end quality, FPS and overlay behavior on the Pixel await hands-on confirmation. The status-bar network-speed readout and SSH session reuse across Edge controls also await on-device confirmation.

## Device and release constraints

- Pixel 10 `frankel` runs Android 17, SDK 37, build `CP4A.261105.040.A1`. Preserve KernelSU, ReSuSFS, signing keys and recovery points. Custota work is on hold. [OTA preparation](OTA_PREPARATION.md) · [Custota notes](CUSTOTA.md)
- Preserve the package `com.example.remote_control`, signing identity and stored settings. The Edge panel uses Card Glass, the handle uses Native Glass and the standalone engine is active. Android owns notification, Quick Settings, brightness and volume styling.
- The CachyOS updater serves build 340 at `build/app/outputs/flutter-apk/node-cockpit-update.apk` under the checkout. Its APK matches the installed hash above, and its adjacent JSON advertises 1.38.34 (340). [Remote updates](REMOTE_UPDATES.md)
- Photos work is on hold after the user verified background downloads. The Pixel controls which notifications can be dismissed on its lock screen.

See the [code map](CODE_MAP.md) for feature owners and the [deployment guide](BUILD_AND_DEPLOY.md) for release checks. Earlier device results and open checks are in the archived handoffs for [builds 308–335](history/HANDOFF_BUILDS_308-335.md) and [builds 274–297](history/HANDOFF_BUILDS_274-297.md).
