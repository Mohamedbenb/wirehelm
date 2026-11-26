# Wirehelm handoff

## Installed build

Wirehelm **1.38.35 (341)** was installed in place over local wireless ADB on the Pixel 10. Android reported version 1.38.35 and build 341. The installed base APK matched `build/artifacts/Wirehelm-1.38.35-build341.apk` with SHA-256 `e3eb58c76f62a30f3176b21f4bff07f776a30b86cd030bc51d5567d4d93eb86c`.

Live desktop now remembers capture width and FPS per device, keeps capture through temporary focus loss, and gives fullscreen controls a separate strip. Build 339 fixes a scaler overflow that could stop KDE capture during startup. Generated frames streamed to completion through a private PipeWire server at both 1920 × 1080 and 1280 × 720. The ARM64 release passed signing and Xposed entry checks. Build 340 reports when the SSH account has no graphical desktop at first login. Seventeen focused Flutter tests passed and three platform-specific tests were skipped. [Live desktop](REMOTE_DESKTOP.md#stream-and-controls)

Build 341 fixes **Send text** in KDE terminals. In an isolated Plasma session, the previous default delivered the Ctrl+V control character to Konsole and Alacritty. Both terminals received the exact Unicode draft with both paste buttons in build 341. A GTK text field also received the draft. Three worker regression checks passed. [Keyboard behavior](CACHYOS_DESKTOP.md#remote-keyboard)

## Hands-on checks

The last runtime hook check was on build 336. SystemUI reported hook 204, settings revisions matched at 5961, and the Edge panel reported zero errors. The network indicator was off in saved settings. [Settings delivery](BEHAVIOR_GUIDE.md#2-settings-accepted-delivered-drawn-and-reported)

On build 336, the user confirmed that the Edge remote keyboard shows one readable placeholder and PC power → Unlock PC displays the phone authentication prompt. [Edge controls](EDGE_PANEL.md#controls-page)

After the user approved the monitor chooser, the production worker captured and discarded 159 complete frames from the physical KDE desktop and remained active for the five-second check. The automated tests also covered generated frames and Android lifecycle events. End-to-end quality, FPS and overlay behavior on the Pixel await hands-on confirmation. The status-bar network-speed readout and SSH session reuse across Edge controls also await on-device confirmation. First sign-in to the physical desktop from the Pixel after a cold boot is requested. The current KDE portal requires an existing user session.

## Device and release constraints

- Pixel 10 `frankel` runs Android 17, SDK 37, build `CP4A.261105.040.A1`. Preserve KernelSU, ReSuSFS, signing keys and recovery points. Custota work is on hold. [OTA preparation](OTA_PREPARATION.md) · [Custota notes](CUSTOTA.md)
- Preserve the package `com.example.remote_control`, signing identity and stored settings. The Edge panel uses Card Glass, the handle uses Native Glass and the standalone engine is active. Android owns notification, Quick Settings, brightness and volume styling.
- The CachyOS updater serves build 341 at `build/app/outputs/flutter-apk/node-cockpit-update.apk` under the checkout. Its APK matches the installed hash above, and its adjacent JSON advertises 1.38.35 (341). [Remote updates](REMOTE_UPDATES.md)
- Photos work is on hold after the user verified background downloads. The Pixel controls which notifications can be dismissed on its lock screen.

See the [code map](CODE_MAP.md) for feature owners and the [deployment guide](BUILD_AND_DEPLOY.md) for release checks. Earlier device results and open checks are in the archived handoffs for [builds 308–335](history/HANDOFF_BUILDS_308-335.md) and [builds 274–297](history/HANDOFF_BUILDS_274-297.md).
