# Rooted OTA preparation

Open **Home → Prepare rooted OTA** to run on the Pixel. Open a connected computer’s **Tools → Prepare rooted OTA** to run on that computer, or choose **Prepare OTA** on a completed ZIP in Remote downloads. The same pipeline checks the full OTA, patches the target build, signs and verifies it, then prepares Custota metadata when the tool is available. Custota installs firmware separately.

When a preparation job shows **Verified OTA ready**, tap **Download to Pixel**. The SFTP transfer view shows progress and offers **Pause**, **Resume download**, and **Discard partial download**. Reopen the same preparation job and tap **Download to Pixel** after a disconnect, app restart, or phone reboot to pick up the partial ZIP. Wirehelm checks the remote file's size and modification time and compares the completed ZIP against the job's SHA-256 before publishing it under **Downloads → Node Cockpit**. If Android has removed the pending download, Wirehelm starts a new copy.

To fetch a stock ZIP onto the computer, use **Get stock OTA → New OTA download** and supply Google's full OTA link and SHA-256. After the checksum passes, tap **Use OTA** to fill in the source ZIP and checksum.

## On the Pixel

Choose a local OTA ZIP or paste Google’s full OTA ZIP URL. Enter the matching official SHA-256 and select the folder containing encrypted `avb.key`, `ota.key`, `ota.crt`, and `avb_pkmd.bin`. Wirehelm checks that the selected OTA certificate is in the running firmware’s trust store. Supply both passphrases for each run. Working copies of the keys are kept in private scratch storage and removed after preparation. Keep the original encrypted keys and recovery copies.

Wirehelm runs the shared worker with its packaged Android ARM64 tools. The initial tool set targets Pixel 10 (`frankel`) with official KernelSU Manager 3.3.1. It uses KernelSU’s static ARM64 file-only tool so KMI detection reads the target OTA boot image even while an older kernel is running. Allow six times the source ZIP size plus 2 GiB of free space. The Android foreground service runs while the screen is off and reports progress in the preparation page. If Android stops the process or reboots, start a new preparation.

Wirehelm verifies the ZIP and metadata again after copying them to a new bundle folder under **Download → Pixel-OTA**. The completed job shows the folder name. Select that folder in Custota’s local update settings and use Custota to review and install the update. A new folder preserves any source already configured in Custota.

## Computer setup

Use Python 3.9 or newer and a local output filesystem supporting hard links (such as NTFS or ext4). Put the platform’s `custota-tool` (`custota-tool.exe` on Windows) alongside avbroot to create a complete bundle. The worker publishes a sibling `<output-name>.custota` folder with all three files, using a hard link for the verified ZIP so it occupies disk space once. A legacy setup without the tool continues to produce a verified ZIP. The setup folder contains `avbroot.exe`, `ksud-v<version>.exe` (or `ksud.exe`), `avb.key`, `ota.key`, `ota.crt`, and `avb_pkmd.bin`. On Unix, omit `.exe`. KernelSU's host utility must match the phone's installed official manager version. The CachyOS setup uses `~/avbroot-pixel10` in the SSH account’s home directory, with avbroot 3.37.0 and ksud 3.3.1. Keep the directory and Linux executables owner-only (0700) and key files private (0600). The worker reports the absolute default path to Wirehelm. Windows uses `C:/avbroot-pixel10`. Saved custom folders take precedence over the default.

Tap **Choose OTA ZIP** to browse folders and ZIP files on the computer. The picker lists files through the preparation worker's SSH command and starts in the selected ZIP's folder or the signing setup folder. If that starting folder is missing, it opens the remote account's home folder. A stalled request offers **Retry**. Select a full A/B OTA targeting the phone's device codename. Incremental packages and builds older than the phone's Build.TIME are rejected. Supply the original ZIP's SHA-256 from its official download page. A completed remote download carries its expected checksum into the form.

Inspect inputs, choose a new output name, and enter each encrypted key's passphrase. Keys remain on the computer. Passphrases travel through SSH stdin, bypassing the Windows command helper's disk-backed request queue. They are passed to signing subprocesses through environment variables and are not saved in job JSON or worker files. The fields clear after submission; retry requires entering them again. Local administrators can inspect a running signing process's memory/environment.

## Pipeline and ownership

The preparation job shows the current step and time spent in it. The input and output checksum steps show how many bytes have been read. Signature verification, extraction, patching and signing show activity while their tools run.

`remote_downloads.dart` installs the Python workers. `remote_ota_worker.dart` owns persistent jobs in `~/.wirehelm/ota-preparation`; it reuses atomic JSON and locking from the download worker. `ota_preparation_screen.dart` displays status. The Android `otaDevice` bridge supplies device codename, build timestamp and KernelSU manager version.

Both environments use [the same Python preparation pipeline](../assets/ota/ota_pipeline.py). The computer runner supplies SSH job management and filesystem publication. The Android runner supplies document access, foreground work and MediaStore publication.

The worker checks source SHA-256, source signatures, private/public key consistency and available disk space. If the setup includes `embedded-avb-pkmd.bin` or `embedded-ota.crt`, each must match its configured counterpart. It pins copies of the public AVB key and OTA certificate, extracts this OTA's boot/init_boot images, and uses KernelSU's scratch boot patch to detect KMI. It discards that probe and patches this OTA's init_boot with the detected KMI. avbroot signs the full OTA, then verifies its OTA and AVB signatures against the pinned public identities. Host-tool execution runs serially after inconsistent results with parallel verification on Windows. A verified output receives a SHA-256 and is published without overwriting an existing file.

Cancellation terminates the owned child and removes only the job's checked scratch directory. Host interruption leaves an interrupted job requiring a new preparation. There is no firmware flashing, bootloader mutation, automatic key generation, or persistent passphrase storage. Matching saved public keys does not independently prove which key is enrolled on the phone; the operator must retain the correct signing setup.

## After a firmware update

Successful OTA signature verification does not validate installed root modules against the new firmware. In particular, the optional Tunisia 5G backend 2.0.0 bundles an older vendor carrier database. Leave it disabled on CP4A.261105.040.A1 because it uses an older vendor configuration; its source checksum alone does not establish compatibility. The replacement v3 backend generates from the current firmware at boot and rejects unsupported layouts; see [carrier override](CARRIER_OVERRIDE.md). Validate cellular service separately after each firmware change. See the [current handoff](CODEX_HANDOFF.md) for the phone's carrier compatibility and recovery state.

## Building Android OTA support

Run `python3 scripts/stage_android_ota_tools.py` before the normal Android release build. The script stages the pinned, SHA-256-checked ARM64 tools under ignored `build/ota-android/jniLibs`. The build packages the shared Python worker with the pinned Chaquopy runtime. A fresh build cache needs one online Gradle dependency resolution before running the offline deployment pipeline. Builds with no staged tool payload keep the computer workflow available.

## Focused checks

`test/remote_ota_worker_test.py` is opt-in: set `WIREHELM_OTA_FIXTURE` to a full stock OTA. On Linux use a disk-backed `TMPDIR` with room for the output and working files. The test defaults to the host setup above. Override tool paths with `WIREHELM_AVBROOT` and `WIREHELM_KSUD`. Set `WIREHELM_OTA_EXPECTED_KMI` to assert a fixture-specific kernel module interface. The test generates temporary encrypted keys and tests rejection, cancellation, patch/sign/verify, and credential-free journals. Real setup keys and source ZIP are unchanged. `remote_downloads_test.dart` covers both worker bootstraps and the Windows private stdin path. Device UI and actual firmware installation are separate validation boundaries.

Tool references: [avbroot](https://github.com/chenxiaolong/avbroot), [KernelSU installation](https://kernelsu.org/guide/installation.html).
