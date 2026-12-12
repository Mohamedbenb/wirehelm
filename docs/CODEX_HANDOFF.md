# Wirehelm handoff

## Linux diagnostic workflows

Build **1.43.0 (405)** adds **Devices → Linux host → Tools → Workflows** and optional Edge shortcuts for the selected CachyOS host. See [Workflows](INFRASTRUCTURE.md#workflows) for the action catalog and event triggers. The existing Pi wake and interactive desktop flows remain separate. The CachyOS recorder was updated to schema 3. Its service reported active and retained 19,323 samples. Manual and scheduled runs passed in an isolated database with health, service and process steps. No live workflows were configured.

Flutter analysis, 13 focused Flutter tests, 12 recorder tests, native Edge settings tests, release signing and APK packaging passed. Wireless ADB was unavailable and Remote ADB refused the connection. The last verified installed build is 404. Hook 211 activation, live Edge use and desktop notifications await validation.

## CachyOS display presets

Wirehelm **1.42.21 (404)** adds an opt-in **Display presets** picker under **Edge panel → Controls**. Enable it from the CachyOS device’s **Controls → Display configuration**. Tap Gaming, Work, or Watching to apply that PC’s preset directly. **Plasma text size** now lives inside **Display configuration**.

Gaming and Work both provide a taskbar on each display, with DP-1 at 180 Hz as primary and 10 pt Plasma text by default. Watching defaults to HDMI-A-3 only at 150% with 16 pt text. The advanced display editor offers 50–400% scale in 5% steps and **Apply and save to preset**. A preset’s menu can save the current settings or reset its override. Original and custom settings are stored separately under `~/.local/state/wirehelm/`. The display screen also offers a 15-second undo after applying settings. The PC worker retries transient KScreen query timeouts.

Flutter analysis, four widget tests, 18 worker tests, native Edge settings tests, release signing, and wireless Pixel installation with APK readback passed. Hook 210 is packaged and still requires a SystemUI reload. The deployment did not restart SystemUI or exercise the picker on the Pixel.

## Regular Firefox titles and encrypted backups

Mozilla approved extension **0.2.4**. The user confirmed it is working in Firefox.

Wirehelm **1.42.17 (400)** shows regular windows by active-tab title and adds a **Save regular window** action when Firefox advertises the capability. Regular backups share the encrypted library and restore only into regular windows. Private lists remain counts-only. Extension **0.2.4** (Mozilla version **6845391**) was submitted unlisted with zero validation errors and one warning. The PC helper is updated. Node, Python, Flutter, APK signing and wireless Pixel installation with APK readback passed. No SystemUI reload or live browser backup test was performed. To test before signing, load the add-on manifest temporarily in Firefox and make sure private-window access is allowed for its native host.

## Regular and private Firefox window counts

Wirehelm **1.42.16 (399)** renames Device Tools’ entry to **Firefox tabs**. It lists regular and private windows by tab count, and still shows the private list on older add-ons. Add-on **0.2.3** (Mozilla version **6845345**) was submitted as an unlisted update and is awaiting review with zero validation errors and one warning. It adds versioned capability metadata and scoped link commands for future phone-side controls. Browser permissions and the add-on ID match 0.2.2. The updated PC helper is installed. Node, Python, Flutter analysis and widget tests, APK signing and wireless ADB installation with readback passed. No SystemUI reload or live Firefox session test was performed. Regular window counts require installation of the signed add-on after approval.

## KDE clipboard history inside Device Tools

Wirehelm **1.42.15 (398)** moves **PC clipboard** to the connected CachyOS device’s **Tools → Remote access**. The screen reads Klipper’s existing history over verified SSH, refreshes in the foreground and opens or copies text up to 64 KiB by content ID. Images are listed with their KDE dimensions. There are no clipboard controls on the Devices list. The KDE interface was verified by introspection, and synthetic checks covered history order, Unicode, image labels, size limits, stale entries and locked sessions. Flutter analysis, seven focused tests, APK signing and wireless installation with APK readback passed. No SystemUI reload or hands-on Pixel check was performed.

## PC clipboard in Devices

Wirehelm **1.42.14 (397)** adds an opt-in Linux PC clipboard preview under the device card. It reads current text over verified SSH while Devices is in the foreground. It clears the preview on leave and pauses polling. The CachyOS-signed `wl-paste` binary is installed at `~/.local/bin/wl-paste`, and the compositor advertises Wayland clipboard data control. Flutter analysis, seven focused tests, synthetic PC clipboard checks, APK signing and wireless Pixel installation with APK readback passed. No SystemUI reload or on-device feature test was performed. The actual PC clipboard was left untouched during verification.

## Local model Chat compaction

Wirehelm **1.42.13 (396)** adds **Compact now** and opt-in **Auto-compact** to Chat. The selected Ollama model summarizes older turns while the last two exchanges stay verbatim and the transcript stays visible. Summaries are stored with encrypted history only when the user enables history. Flutter analysis, 12 focused tests, APK signing and wireless Pixel installation with APK readback passed. No SystemUI reload or live Qwen compaction test was performed.

## Local model text file insertion

Wirehelm **1.42.12 (395)** adds a paperclip to the Local model composer. It inserts a UTF-8 text file up to 32 KiB into the editable draft via Android's document picker. Flutter analysis, 10 focused tests, release signing and APK readback passed. Installed over wireless ADB. No SystemUI reload or on-device UI test was performed.

## Private Firefox pasted links

Wirehelm **1.42.11 (394)** encodes spaces in pasted links, preserves existing URL escapes, and checks a 32 KiB link limit before sending. The matching PC helper is installed. Disable and re-enable the signed Firefox add-on **0.2.2** to load it in a running Firefox session. Flutter analysis, widget tests, Python tests, the Node add-on test, APK signing, and Pixel installation with APK readback passed. No SystemUI reload was performed. Live link sending remains for the user to verify.

## Private tab link sending and game overlay suppression

Wirehelm **1.42.10 (393)** adds **Send link** to Private Firefox tabs and the opt-in **Hide in games** setting under Edge panel. Flutter analysis, widget tests, the native overlay policy tests and APK signing passed. Wireless ADB verified installation and the installed APK hash. Loading hook 209 requires a SystemUI reload. Automatic review blocked the reload pending approval, so game suppression is pending activation and hands-on testing.

Mozilla approved the unlisted Firefox add-on **0.2.2** (version **6842351**). The signed XPI is staged at `build/artifacts/Wirehelm-Private-Tabs-0.2.2-signed.xpi`. Its script and parsed manifest match the submitted package. The PC helper matches the updated source, and Python and Node tests passed with synthetic URLs and private windows. The Firefox profile still reports **0.2.1** active. Install the signed update from Firefox’s Add-ons Manager before testing link sending.

## Edge panel overlay exclusions

Wirehelm **1.42.9 (392)** adds **UI features → Edge panel → Hide in selected apps**. Selected foreground apps suppress both Edge overlay windows through the existing window guard. Flutter analysis and the native overlay policy tests passed. Wireless ADB verified the installed APK hash and active hook 208 after one controlled SystemUI reload. The app selector and affected-app behavior have yet to be checked hands-on. See [the Edge panel guide](EDGE_PANEL.md#apps-that-block-overlays).

## Shared OTA preparation and Custota bundles

Wirehelm **1.42.8 (391)** built with the same OTA pipeline for the PC worker and the Android foreground runner. Analysis, four focused Flutter tests, APK signing and byte-for-byte checks of the three pinned tools and packaged worker code passed. One Windows-only test was skipped on CachyOS. Installed over local wireless ADB on Dec 10. The deployment pipeline verified the installed APK hash and active SystemUI hook 207 for the current boot and PID. The hook check was corrected to quote its shell search pattern. No SystemUI reload was needed.

The Pixel verified the stock December ZIP with the Android avbroot binary. Its original Android KernelSU CLI used the running kernel’s KMI. The corrected ARM64 file-only tool detected the target `android16-6.12` under emulation and produced an init_boot patch byte-identical to the PC tool. The ARM64 Custota tool also verified the existing December csig and reproduced its manifest. The disposable-key command-line run passed on the Pixel using all three binaries packaged in installed build 391. It rechecked the stock ZIP checksum, derived the target KMI, patched init_boot, signed and verified the full OTA, and generated and verified its Custota signature and frankel.json. The PC independently checked the signature, manifest paths and sidecar hashes. Logs and public test metadata are under ignored `build/ota-android/pixel-proof391/`. The isolated phone scratch directory was removed. The app’s Android document-picker, job service and shared-folder export were outside this command-line check. Production keys were not transferred and no firmware was installed.

The PC’s existing setup now includes the verified Custota 6.12 metadata tool. All five December fixture tests passed with disposable keys, including independent verification of the signed OTA and its Custota signature, manifest paths and ZIP hard link. See [the OTA preparation guide](OTA_PREPARATION.md) for the shared workflow and release tool staging.

## December Pixel OTA and SystemUI compatibility

The Pixel 10 booted the production-signed December OTA `CP4A.261205.008.B3` (incremental `16940461`) on slot `_b`. ADB confirmed boot completion, KernelSU root, enforcing SELinux and SELinux Hide enabled after reboot. Custota 6.12 remains installed. Custota startup with Hide enabled on the new firmware has yet to be verified.

Wirehelm **1.42.6 (389)** adds the exact December fingerprint after checking 70 SystemUI and framework members. The focused policy tests, release build, APK signing and packaging checks passed. The deployment pipeline installed over local wireless ADB and verified the APK by readback. After one controlled SystemUI reload, hook 207 reported active for the current PID and boot, with an empty hook error and healthy, unquarantined recovery backend. The user confirmed the Edge panel works on the December build. See the [CP4A audit](compatibility/CP4A.md).

## Resumable OTA downloads

Wirehelm **1.42.5 (388)** built and passed analysis, eight focused Flutter tests, signing identity and APK packaging checks. Installed over Remote ADB and verified by APK hash readback. Hook activation and live pause/resume checks are pending.

Prepared OTA downloads use a pending Android Downloads entry and reopen SFTP at the saved byte offset. The transfer view offers Pause, Resume and Discard partial download. Wirehelm checks the completed file against the preparation job's SHA-256 before publishing.

## Prepared OTA download to Pixel

Wirehelm **1.42.4 (387)** installed through Remote ADB and verified by APK readback. Static analysis and six focused Flutter tests passed. **Download to Pixel** on a completed OTA job uses SFTP and checks SHA-256 before publishing to **Downloads → Node Cockpit**. The stock OTA source action is labeled **Get stock OTA**. SystemUI hook activation and a live OTA transfer were not checked.

## OTA downloads

Wirehelm **1.42.3 (386)** installed through Remote ADB with matching APK readback. Static analysis and three focused Flutter tests passed. The Windows-only test was skipped on Linux. **Prepare rooted OTA → Download OTA** reuses the connected computer's download worker. A verified ZIP can autofill the source and SHA-256 through **Use OTA**. The widget test checked the verified download handoff. SystemUI hook activation and live UI validation are pending.

## OTA preparation progress

Wirehelm **1.42.2 (385)** built and passed Flutter analysis, three focused Flutter tests, signing identity and packaging checks. The Windows-only test was skipped on Linux. A host check verified byte progress and phase transitions in the OTA journal. Installed on the Pixel through Remote ADB and verified by APK readback. Hook activation and phone UI checks are pending.

The December Pixel 10 OTA **CP4A.261205.008.B3** was prepared with the configured production keys and verified by the worker. Published ZIP `build/ota-validation/frankel-CP4A.261205.008.B3-wirehelm-kernelsu.zip` matched SHA-256 `c1a0be294ad2b84937ee12820767eec63c23cbf7bce3ccaf6bb1ab7e1c3370a4`. The firmware later booted successfully, as verified above.

## CachyOS OTA preparation

Wirehelm **1.42.1 (384)** built and signed against 383. Analysis, three Flutter checks and eight download tests passed. The Windows-only test was skipped on Linux. Installed on the Pixel over local wireless ADB and verified by APK readback. KernelSU Manager reported 3.3.1, matching the Linux tool. Hook activation and phone UI checks were not run.

The host setup at `~/avbroot-pixel10` contains verified Linux avbroot 3.37.0 and ksud 3.3.1 plus the original encrypted signing material and pinned references copied from recovery. Four OTA rejection and cancellation tests passed. Wirehelm Remote downloads fetched the full stock December Pixel 10 OTA CP4A.261205.008.B3 and matched Google's SHA-256. The integration test detected KMI android16-6.12, patched init_boot, and signed and verified the full OTA with disposable keys. An independent avbroot invocation verified the output again. Stock ZIP is in `build/ota-validation/`. Production signing and installation were subsequently completed as recorded above. See [OTA preparation](OTA_PREPARATION.md).

## Desktop workflows

Wirehelm **1.42.0 (383)** installed on the Pixel via Remote ADB. APK readback matched SHA-256 `a3ab105b328cd7ba82e17f6d00080854fa13aa519d730774a8898193d06b6453`. Analysis, 22 focused Flutter tests, signing identity against 382 and packaging checks passed. Hook activation and live workflow validation were not checked.

Pi health uses the sequential workflow runner for Wake PC and Open desktop. The initial read-only route check retries once on timeout. Step outcomes are saved for the last 20 runs per Pi and PC pair. Successful launch records navigation to Live desktop. Stream validation remains in the desktop screen.

## Peripherals layout

Wirehelm **1.41.3 (382)** built with the previous signing identity and installed on the Pixel through Remote ADB. APK readback matched SHA-256 `7863bda8c8a1e31fa6df8437df9caac845bb614654dad651c1e896ac81bb3e37`. Flutter analysis, the Peripherals widget test and ten deployment tests passed. Peripherals groups the Redmi page and gesture diagnostics under Audio devices. The Redmi page shows separate battery readings and a left/right gesture selector. SystemUI hook activation and live UI validation were not checked.

The Pixel recorded five posts with the same notification ID on Google Play services' `BATTERY_NOTIFICATION_CHANNEL`, consistent with Fast Pair reposting the battery card. The trigger for each repost was unconfirmed and notification settings were left as configured. The user reported that renaming in Xiaomi Earbuds did not persist, so a device rename control was not added.

## Redmi tap mappings

Wirehelm **1.41.2 (381)** built and verified with the 380 signing certificate. SHA-256 `24e3bfc4d8f2077063ac8a4cb42a54145554d41fe84bfed7587faf14d0e3093c`. Peripherals adds separate left/right single, double, and triple tap mappings with device readback. Both protocol checks and all seven pipeline tests passed. The install first tried wireless ADB, fell back to Remote ADB, and timed out during transfer. The reconnect did not verify the new version. A later run installed and hash-verified build 381 over local wireless ADB. It also recovered from the missing debug dependencies and passed the same Redmi suite through the automatic JVM fallback. Actual earbud gesture writes are unverified.

## Linux deployment pipeline

[Build and deployment](BUILD_AND_DEPLOY.md#linux-deployment-pipeline) documents the runner. The earlier Remote ADB build 381 transfer timed out. The runner now stages digest-verified 8 MiB parts and resumes them on retry. Ten pipeline tests passed. A fixture on the Pixel verified part reuse, complete-file reuse and cleanup over local wireless ADB. The Remote ADB run for build 382 verified a full replacement and APK readback.

## Redmi settings handshake

Wirehelm **1.41.1 (380)** installed and verified. Certificate matches 379. SHA-256 `f264f1a609c2d011b30cbd0bf2e5fd3590bb7f2e856a29c39e4ce4a87ec8611b`. A short Redmi-only trace showed peer authentication arriving as request type `0xc4`; 379 waited for `0xc0` and timed out. The parser now handles both request types. The JUnit regression and reference challenge vectors passed. Bluetooth logging was disabled and the temporary packet files removed. Physical readback is pending.

## Bottom navigation and Redmi Buds

Wirehelm **1.41.0 (379)** installed and confirmed by Android. APK signing identity matches 378. SHA-256 `50fb6c62a54920c79715cfebf03bac3ccd8a83415a1b1bcb37476a4266bfa16c`. Flutter analysis, five device and archive checks, Xposed packaging, 32 challenge vectors and a simulated single-side write and readback passed. Home, Devices and Peripherals were visible on the Pixel. The user archived the Windows Desktop entry and its persisted flag was verified. CachyOS and Raspberry Pi remain active. Archiving is reversible from the Devices toolbar. A physical earbud settings write has not been verified.

## Earbud gesture diagnostics

Wirehelm **1.40.2 (378)** installed and verified over wireless ADB. APK signature matches 377. Flutter analysis and Xposed packaging passed. **Home → Earbud gesture diagnostics** opens a two-minute local capture of media volume, playback activity, audio route and external input keys delivered to the activity. Compare marked attempts with playback active and paused. Android may handle commands before they reach the app. This feature does not capture raw Bluetooth packets. No live gesture test was run.

## Private Firefox window counts

Wirehelm **1.40.1 (377)** installed over local wireless ADB and confirmed by Android. The signing certificate matches build 376. SHA-256 `3369d0cfcf54794afb553cf04ae3a1f4b05d72e447c4022ca40b8ee9dc555680`. Xposed packaging verified. Flutter widget, Python and Node tests passed with synthetic windows. The updated PC helper matches source. Mozilla approved unlisted Firefox 0.2.1 (version 6815042) on December 7. The signed XPI matched the submitted code and manifest. Firefox reports 0.2.1 active and signed, and the user confirmed Private Tabs works in Wirehelm.

## Infrastructure release

Wirehelm **1.40.0 (376)** built and signed with the same certificate as 375. SHA-256 `189c3083f142c13cee42268db218776d4d0d1df8ebc2674c66b371564782fff5`. The APK passed Xposed packaging and bundled recorder/installer comparisons. Flutter analysis, 13 Flutter tests and 8 Python tests passed. [Infrastructure](INFRASTRUCTURE.md) is available from Home and Linux device tools. The CachyOS user service is enabled and active. Fish queries, incident samples, aggregate process/service listings and an isolated JSON export passed. During a 3,652-second measurement before the final update the service used 4.70 CPU seconds and 18.3 MiB collector RSS at the end. No automatic restarts. Phone UI, real service changes and Pi installation have not been tested. No changes to SystemUI hooks.

Installed over Remote ADB. Android confirmed versionCode 376 after the relay reconnected. Mozilla approved Private Tabs 0.2.0 and the signed XPI is in Downloads. Firefox 0.2.0 add-on installation verified. Wirehelm Private Tabs is active, matches the Mozilla download and has private-window permission. The native helper matches source. No private session was inspected or tested.

## Earlier builds

Wirehelm **1.38.69 (375)** is installed on the Pixel over local wireless ADB. The signed APK matches build 374's certificate and has SHA-256 `bb7363fb50290be09778c97ddf8c92fe97e32d89987aa3023ec05a6099da688b`. Xposed packaging, the bundled worker comparison, Flutter analysis, three widget tests, and eleven Python worker tests passed. CachyOS Display configuration now offers Extend, Mirror, and Use one display, plus a 15-second restore. The planner was checked against the connected HDMI-A-3 and DP-1 without applying a layout. KWin's top-left Overview mouse binding was disabled and the monitor layout was identical after KWin reloaded the configuration. A live layout change from the Pixel is pending.

Wirehelm **1.38.68 (374)** is installed on the Pixel through Remote ADB. Android reported build 374 after reconnecting. The PC's native Firefox helper matches source. With several private Firefox windows open, the app lists each window's tab count and saves the chosen one. Matching backups reuse an existing encrypted entry. The optional close waits for a successful save or duplicate match and applies only to the selected window if its tabs are unchanged. Flutter analysis, the widget test, two Python tests, the add-on test and Xposed packaging verification passed. The APK matches build 373's signing certificate and has SHA-256 `0006cb08342fb37610bf54c177712b8ea1367eed7ddc7548bef0a57a6c631853`. The window picker and close option need the unsigned add-on at `build/artifacts/Wirehelm-Private-Tabs-0.2.0-unsigned.xpi` signed and installed. The live private Firefox session was left untouched. [Private Firefox tabs](FIREFOX_PRIVATE_TABS.md)

Wirehelm **1.38.67 (373)** was installed on the Pixel through Remote ADB. Android reported build 373 after reconnecting. Photos was left unopened. On build 370, the user confirmed Sources was visible and showed a batch that paused after 65 verified saves out of 1,307.

Build 370 restores the provider's exported declaration and retains its calling-package and UID checks. Wirehelm grants URI visibility specifically to Google Photos on app startup, boot completion, and app replacement. Photos 8.2.1 support is keyed to build 52721964, alongside build 52617560. Four focused tests and Xposed package verification passed. The APK at `build/artifacts/Wirehelm-1.38.64-build370.apk` matches build 367's signing certificate and has SHA-256 `ac35c08f1c13ba828a38b0fdb70f51a42b37c5fdda712b41ca972497578b8214`.

Local build **1.38.65 (371)** retries an original read once and reports source reads, size mismatches, and destination writes separately. It retains the existing download journal and publishes only files of the expected size. Seven focused tests, certificate comparison, and Xposed package verification passed. The APK at `build/artifacts/Wirehelm-1.38.65-build371.apk` has SHA-256 `69096bddc448648026033bd1181294b11e0544a069412002b9d91a7f835a3c16`. Build 371 is local only.

Build **1.38.66 (372)** verifies transfers against the original file descriptor's length when available, with the indexed size as a fallback. The destination picker reuses matching folders and asks the user to choose when multiple paths match. On build 370, a read-only Pixel probe found 207,178 bytes in the current item's pending file versus 239,385 bytes in Photos' index. MediaStore confirmed the existing Screenshots folder. Nine focused tests, certificate comparison, and Xposed package verification passed. The APK at `build/artifacts/Wirehelm-1.38.66-build372.apk` has SHA-256 `18a32c311608e7a8b3aa3185f34c2e2860ea6325eeab63e5627cd5d17729a7b9`. The user confirmed a save and reported that Sources still offered the saved item.

Build **1.38.67 (373)** refreshes Sources after a save and records the published MediaStore URI by Photos account and item. Sources filters those items while their saved rows remain published. When retrying a download from an older build, the destination is checked for a byte-identical previous copy before writing a new file. Eleven focused tests, certificate comparison, and Xposed package verification passed. The APK at `build/artifacts/Wirehelm-1.38.67-build373.apk` has SHA-256 `73d59c63b59ef3386660d95df7a11a0d93851533f7ff6c39f59294fda8fbd7b5`. The Sources behavior still needs a phone check.

## Previous builds

Wirehelm **1.38.61 (367)** was installed in place over local wireless ADB on the Pixel 10. The installed APK matched `build/artifacts/Wirehelm-1.38.61-build367.apk` with SHA-256 `b32a73e2771c2e0591f59feb6a0023bd110c239710eb884d9474b8531229f188`. The signing certificate matched build 366, the Xposed entry check passed, and SystemUI stayed on PID 22486.

**Local model → OpenCode** opens a project in a dedicated terminal over the PC’s verified SSH connection. It remembers the folder and starts the PC’s eight-thousand-token Nemotron 3.5 Bolt E4B profile. Focused analysis and 11 tests passed, including path quoting under Fish and launching without replacing the regular terminal. OpenCode 1.19.6 read and edited a temporary PC fixture using the local model. Ollama reported 100% GPU at 8192 tokens. A hands-on launch on the Pixel is pending. [OpenCode setup](CACHYOS_DESKTOP.md#opencode-on-the-pc)

Wirehelm **1.38.60 (366)** was installed in place over local wireless ADB on the Pixel 10. The installed APK matched `build/artifacts/Wirehelm-1.38.60-build366.apk` with SHA-256 `adc429d6e5fba22552c0cc0cce9756edc6c4ab33ca5677c669a7e67fb16caa11`. The signing certificate matched build 365, the Xposed entry check passed, and SystemUI stayed on PID 22486.

Build 366 sends physical keycodes from Plasma’s active Wayland keyboard map for **Verify administrator prompt**. A controlled masked Qt field reproduced incorrect text with the old worker and received all 11 sample characters plus Enter with the updated worker. KDE authorized the test prompts from both the Wirehelm screen and Edge panel biometric approval. The password visibility toggle also covers administrator passwords, OTA signing passphrases, and the smart bulb key. Eight worker tests and 15 focused Flutter tests passed.

Wirehelm **1.38.59 (365)** was installed in place over local wireless ADB on the Pixel 10. Android reported version 1.38.59 and build 365. The installed base APK matched `build/artifacts/Wirehelm-1.38.59-build365.apk` with SHA-256 `54913195080fad5742902b443e806eb6af14d74441ea067beb8f9fc99e2c9e31`. The signing certificate matched build 364, the APK passed the Xposed entry check, and SystemUI stayed on PID 22486. The updater serves build 350.

Flutter analysis, 231 Flutter tests, host checks, and the ARM64 release build passed. The new layout still needs a hands-on check on the Pixel.

The app exposes **Remote devices** directly on the home screen. A device’s **Tools** tab groups SSH and desktop actions under **Remote access**, with **Security & privacy** for administrator credentials, KDE prompts and private Firefox backups. PC power tiles have full-size tap targets and reflow for narrower screens and larger text.

**Network & Pi health** places the target PC and the primary desktop action above setup and diagnostics. Clipboard search keeps a fixed page title during transfers.

## Earlier builds

Wirehelm **1.38.58 (364)** was installed in place over local wireless ADB on the Pixel 10. Android reported version 1.38.58 and build 364. The installed base APK matched `build/artifacts/Wirehelm-1.38.58-build364.apk` with SHA-256 `543741bf30a1feeaccdc9824202405742f5ef2b6e8ca7a200f01a5d262fa31c4`. The updater serves build 350.

Build 364 lets **Send to PC** in Clipboard shelf connect to a dimmed saved PC using its saved SSH settings and the Devices host key verification dialog. The selected clip is read after the connection is verified. Flutter analysis and eight focused tests passed, including connect-before-send with synthetic text. APK signing and Xposed entry checks passed, and SystemUI stayed on PID 22486. A live send from a disconnected Pixel session is pending.

Build 363 adds failure-stage details and **Retry**, **Remote keyboard**, and **Terminal** actions to Live desktop and the Pi’s wake flow. Flutter analysis and 14 focused tests passed, with one existing test skipped. The release passed signature and Xposed entry checks. SystemUI stayed on PID 22486. A real failure on the Pixel has yet to exercise the new screen.

Build 362 adds **Administrator password** under a Linux device’s Remote access tools. The existing per-account biometric password works for Wirehelm sudo commands, KDE administrator prompts, cold-boot sign-in, and Edge power actions that require sudo. Flutter analysis and 19 focused tests passed. APK signing and Xposed entry checks passed. SystemUI reloaded once and reported hook 206 on PID 22486 with no hook error. The user confirmed the live biometric power approval works.

Build 361 uses unified Unlock PC in the Pi’s **Wake & open desktop** flow and adds **Check remote access** for Pi-to-PC reachability, greeter helper setup, and saved KDE approval. **Private Firefox tabs** adds per-backup rename, including the original biometric backup. Flutter analysis, 19 focused Flutter tests, seven Python tests, and one JavaScript test passed. Android signing and Xposed entry verification passed, SystemUI kept PID 14516, and the updated Firefox helper is installed on the PC. On December 3, the user confirmed **Open desktop** from the Pi screen worked after rebooting to the Plasma login screen. The user also confirmed **Wake & open desktop** works from sleep on the current installation. The readiness check and backup rename still await live validation.

Build 360 combines **Sign in to PC** and **Unlock PC** into one **Unlock PC** control in device Power controls and the Edge panel. The existing SSH helper handles the cold-boot greeter, Plasma unlock handles an existing locked session, and an unlocked session only checks and wakes the display. Flutter analysis, 12 routing and widget tests, and six Python helper tests passed. APK signing and Xposed entry checks passed. SystemUI kept PID 14516. On December 3, the user confirmed that **Edge panel → Controls → PC power → Unlock PC** signed in after a reboot with no physical interaction at the PC.

Build 359 adds an encrypted private Firefox session library with optional names, dates, and per-backup restore and delete actions. An existing biometric backup appears as **Previous backup**. Flutter analysis and focused Flutter, Python, and JavaScript tests passed with synthetic data. The APK signature matched build 358 and the Xposed entry checks passed. SystemUI stayed on PID 14516. The updated PC helper is installed and matches source. The same signed Firefox add-on works with this update after it reloads its native host. A hands-on Pixel test of the new library is pending. [Private Firefox tabs](FIREFOX_PRIVATE_TABS.md)

Build 358 adds **Controls → Power controls → Sign in to PC** over SSH. The PC helper verifies the physical Plasma greeter before filling its password field and pressing Enter. Static analysis, fourteen focused Flutter tests, and four helper tests passed. The APK signature and Xposed entry checks passed. No SystemUI reload was required. The PC helper is installed and a no-input probe correctly reported the desktop was already signed in. The experimental RDP service, configuration, TLS files, and KRdp package were removed. Cold-boot sign-in still needs a hands-on test. [First sign-in setup](CACHYOS_DESKTOP.md#first-sign-in-after-a-cold-boot-experimental)

The first hands-on attempt filled the password field, but Plasma did not confirm sign-in. The updated PC helper wakes the greeter display, acquires field focus, and tries the greeter’s login action before falling back to Enter. Five helper tests passed, and the installed helper matched the updated source and passed a no-input status probe. The idle-greeter end-to-end retest is pending.

The idle-greeter retest showed a wallpaper cover that remained in front until the physical mouse moved. The installed helper now waits for udev to classify its temporary pointer and keyboard, then sends small pointer movements on the verified greeter before attempting sign-in. Six helper tests and the installed no-input status probe passed. A hands-on retest with the cover visible is pending.

Build 357 uses biometric approval and a phone-generated key for private Firefox tab backups. The updated PC helper is installed and keeps older passphrase archives separate. Flutter analysis, seven focused widget tests, and synthetic Python and JavaScript checks passed. APK signing and Xposed entry checks passed. No SystemUI hook reload was required. Firefox add-on signing and live validation with the Pixel are pending. [Private Firefox tabs](FIREFOX_PRIVATE_TABS.md)

Build 356 adds **Tools → Remote access → Private Firefox tabs** to CachyOS devices. The native PC helper is installed, and the unsigned XPI is staged in `build/artifacts`. Flutter analysis and isolated Python and JavaScript save-and-restore tests passed. The APK passed signature and Xposed-entry checks. This feature runs independently of the SystemUI hook. The add-on has yet to be loaded in Firefox or signed by Mozilla. Verification used synthetic tabs and temporary directories. [Private Firefox tabs](FIREFOX_PRIVATE_TABS.md)

Build 355 launches Android biometric approval from Edge using a translucent, private activity and the shared Edge SSH worker. The current app stays visible. Password setup remains in Wirehelm. Static analysis, thirteen focused Flutter tests, and seven Wayland worker tests passed. Two Flutter tests were skipped. Signature, manifest, and Xposed entry checks passed. SystemUI stayed on PID 14516 and no hook reload was required. The live fingerprint flow from Edge still awaits a hands-on check. [Verify an administrator prompt](CACHYOS_DESKTOP.md#verify-an-administrator-prompt)

Build 354 adds **Show in Edge panel** for **Verify administrator prompt**. Edge opens biometric approval for the selected PC when a password is configured. Setup stays in the device tool. Static analysis, fourteen focused Flutter tests, and eight Java Edge settings tests passed. Two Flutter tests were skipped. SystemUI loaded hook 205 after one reload. The app and hook reported revision 5965 with zero Edge failures. A real fingerprint approval from the Edge panel still awaits hands-on verification. [Verify an administrator prompt](CACHYOS_DESKTOP.md#verify-an-administrator-prompt)

Build 353 replaces the streamed administrator view with **Verify administrator prompt** and optional **Set biometric password**. It uses the shared KDE keyboard approval. The worker checks the focused KDE authentication window, then types the password and Enter. Static analysis, twelve Flutter tests, and seven Wayland worker tests passed, with two Flutter tests skipped. The KWin focus check accepted a live KDE dialog and rejected a regular window. Signing, packaged worker, and Xposed entry checks passed. The workflow requires no SystemUI hook activation. A live submission with the actual password still awaits phone-side verification. [Verify an administrator prompt](CACHYOS_DESKTOP.md#verify-an-administrator-prompt)

Build 352 adds optional biometric password reuse to CachyOS **Administrator prompts**. The user can save the password when first typing it. Android requires a fresh strong biometric check to retrieve it for the verified SSH host and account. The user submits the KDE dialog. Static analysis, twelve focused Flutter tests, and five Wayland worker tests passed. Two Flutter tests were skipped. The release passed signature, worker asset, and Xposed entry checks. This flow runs through the app and the KDE session independently of the SystemUI hook. Fingerprint and KDE prompt interaction still await hands-on verification. [CachyOS desktop](CACHYOS_DESKTOP.md#remember-kde-approval)

Build 351 adds **Tools → Remote access → Administrator prompts** to CachyOS devices. It uses the approved Live desktop session and types a masked password as KDE Wayland key events. The user submits the existing desktop dialog. Static analysis, eleven focused Flutter tests, and five Wayland worker tests passed. The release passed signature, worker asset, and Xposed entry verification. No SystemUI hook change was required. A real administrator prompt still awaits hands-on verification from the Pixel. [CachyOS desktop](CACHYOS_DESKTOP.md#remember-kde-approval)

Build 350 adds **Stop**, **Retry**, per-job model and maximum context selection, and **Request second opinion** to Agent jobs. Static analysis, ten focused Flutter tests, and six worker tests passed. A live PC job successfully requested a second opinion with Qwen2.5-Coder after an answer from Qwen3.5. This update did not change the SystemUI hook. The new controls still await hands-on verification on the Pixel. [Agent jobs](CACHYOS_DESKTOP.md#local-model)

Build 349 puts the **Max context** dropdown in the model picker. Static analysis and ten focused tests passed. The signed release passed signature and Xposed entry verification. The dropdown has not been exercised on the Pixel.

Build 348 adds an exact **Max context** token setting in the model picker. Wirehelm saves the limit per PC and sends it to Ollama for Chat, Agent jobs and manual preload. Static analysis, ten Flutter tests and five Python worker tests passed. The field has not been exercised on the Pixel.

Build 347 replaces path-specific routing with **Local model → Agent**. In live jobs, Qwen listed the Wirehelm checkout, called the file reader for its README, and used public search for a Firefox query. Brave Search rate-limited the PC and the Wikipedia fallback supplied the cited source. The signed APK passed signature and Xposed entry checks, and the bundled worker matched source. Ten focused Flutter tests and five Python tests passed. Hands-on Agent navigation on the Pixel remains unverified.

Build 346 routes explicit absolute-path inspection prompts in Local model to PC jobs. The PC records the directory listing and reads excerpts from conventional project files before asking Qwen to answer. A live job against the Wirehelm checkout cited its README and Flutter manifest. Static analysis, 10 Flutter tests and five worker tests passed. Phone UI interaction awaits hands-on verification.

Build 345 includes detached PC diagnostic jobs, context compaction, model memory controls and support for Qwen's standalone JSON diagnostic calls. The packaged worker ran the installed Qwen model on CachyOS, logged disk space, and read back Pixel build 345 through ADB. Live checks also verified unload, preload at 16K, and compaction of a synthetic conversation with the originals retained. Static analysis, 12 focused Flutter tests and four worker tests passed. Phone UI navigation still awaits hands-on verification. [Local model](CACHYOS_DESKTOP.md#local-model)

Live desktop now remembers capture width and FPS per device, keeps capture through temporary focus loss, and gives fullscreen controls a separate strip. Build 339 fixes a scaler overflow that could stop KDE capture during startup. Generated frames streamed to completion through a private PipeWire server at both 1920 × 1080 and 1280 × 720. The ARM64 release passed signing and Xposed entry checks. Build 340 reports when the SSH account has no graphical desktop at first login. Seventeen focused Flutter tests passed and three platform-specific tests were skipped. [Live desktop](REMOTE_DESKTOP.md#stream-and-controls)

Build 341 fixes **Send text** in KDE terminals. In an isolated Plasma session, the previous default delivered the Ctrl+V control character to Konsole and Alacritty. Both terminals received the exact Unicode draft with both paste buttons in build 341. A GTK text field also received the draft. Three worker regression checks passed. [Keyboard behavior](CACHYOS_DESKTOP.md#remote-keyboard)

## Hands-on checks

The last runtime hook check was on build 336. SystemUI reported hook 204, settings revisions matched at 5961, and the Edge panel reported zero errors. The network indicator was off in saved settings. [Settings delivery](BEHAVIOR_GUIDE.md#2-settings-accepted-delivered-drawn-and-reported)

On build 336, the user confirmed that the Edge remote keyboard shows one readable placeholder and PC power → Unlock PC displays the phone authentication prompt. [Edge controls](EDGE_PANEL.md#controls-page)

After the user approved the monitor chooser, the production worker captured and discarded 159 complete frames from the physical KDE desktop and remained active for the five-second check. The automated tests also covered generated frames and Android lifecycle events. End-to-end quality, FPS and overlay behavior on the Pixel await hands-on confirmation. The status-bar network-speed readout and SSH session reuse across Edge controls also await on-device confirmation. First sign-in to the physical desktop from the Pixel after a cold boot is requested. The current KDE portal requires an existing user session.

## Device and release constraints

- Pixel 10 `frankel` runs Android 17, SDK 37, build `CP4A.261205.008.B3`. Preserve KernelSU, ReSuSFS, signing keys and recovery points. [OTA preparation](OTA_PREPARATION.md) · [Custota notes](CUSTOTA.md)
- Preserve the package `com.example.remote_control`, signing identity and stored settings. The Edge panel uses Card Glass, the handle uses Native Glass and the standalone engine is active. Android owns notification, Quick Settings, brightness and volume styling.
- The CachyOS updater serves `build/app/outputs/flutter-apk/node-cockpit-update.apk` and its adjacent version JSON. [Remote updates](REMOTE_UPDATES.md)
- Photos work is on hold after the user verified background downloads. The Pixel controls which notifications can be dismissed on its lock screen.

See the [code map](CODE_MAP.md) for feature owners and the [deployment guide](BUILD_AND_DEPLOY.md) for release checks. Earlier device results and open checks are in the archived handoffs for [builds 308–335](history/HANDOFF_BUILDS_308-335.md) and [builds 274–297](history/HANDOFF_BUILDS_274-297.md).
