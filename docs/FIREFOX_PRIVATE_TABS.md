# Private Firefox tabs

On a connected CachyOS PC, open **Tools → Security & privacy → Private Firefox tabs**. Tap **Save private window**, optionally name it, and confirm with biometrics. Each save adds a separate backup. Tap **View saved sessions** to open the library, then use a backup’s menu to restore, rename, or delete it. Listing and all backup actions require biometric approval. Renaming changes the encrypted label and works while Firefox is closed. After reboot, sign in to Plasma and use the same phone and saved PC entry.

## PC setup

1. As the same Linux account that runs Firefox and accepts the Wirehelm SSH connection, run `sh scripts/firefox-private-session/install.sh`. It needs system Python with `cryptography` (`python-cryptography` on CachyOS). The installer registers a local native messaging host and copies its helper.
2. Install the **Wirehelm Private Tabs** add-on in the intended Firefox profile, then give it **Run in Private Windows** permission. A persistent installation on release Firefox needs a Mozilla-signed XPI. For a temporary installation, load `scripts/firefox-private-session/addon/manifest.json` from `about:debugging` → **This Firefox** → **Load Temporary Add-on**. Firefox removes a temporary add-on on restart. Reload it and allow private-window access again before trying a restore, or use a signed XPI to restore directly from the phone.
3. Open the private window to save. If several private windows are open, focus the one you want before tapping **Save private window**. Verify the result with a dummy window before relying on it for a reboot.

When updating an existing installation, rerun the helper installer and disable and re-enable the signed add-on in Firefox to reload its native host. The same signed XPI supports the session library.

## Sign for a permanent installation

In the [Mozilla Add-ons Developer Hub](https://addons.mozilla.org/developers/), sign in, submit a new add-on, choose **On your own**, and upload `build/artifacts/Wirehelm-Private-Tabs-0.1.0-unsigned.xpi`. Choose the unlisted download after Mozilla signs it. Open Firefox’s `about:addons`, use the gear menu’s **Install Add-on From File**, select the signed XPI, and enable **Run in Private Windows**. Submit only the add-on package. It contains the extension code and manifest.

## Backup contents

The helper stores names, save times, URL order and the selected tab in `~/.local/share/wirehelm/firefox-private-tabs-library.enc`. It uses AES-256-GCM and derives the encryption key with scrypt from the random 32-byte secret protected by the phone’s Android Keystore. The file is created with mode `0600`. The phone sends the secret over SSH stdin and receives status and backup labels, IDs and dates. Tab addresses stay between Firefox and the native helper on the PC. The library holds up to 64 named or unnamed backups and 32 MiB of serialized data. An existing biometric backup stays in its original file and appears as **Previous backup** in the library. Clearing Wirehelm’s app data or changing biometric enrollment can make backups unreadable.

Build 356 passphrase backups remain in `~/.local/share/wirehelm/firefox-private-tabs.enc`. To recover one, open Firefox with the add-on and run `read -rs old_backup_passphrase && printf '%s' "$old_backup_passphrase" | /usr/bin/python3 "$HOME/.local/lib/wirehelm/firefox-private-session/bridge.py" restore` from Bash on the PC, then `unset old_backup_passphrase`. Save the reopened window from Wirehelm to create a biometric backup.

Restoration opens fresh pages. A search encoded in a URL opens the same query again. Private cookies, logged-in sessions, form text, back and forward history, and live page state are discarded by Firefox. The helper accepts HTTP and HTTPS tabs and blank tabs. A window with pages the add-on cannot reopen fails before replacing the last backup.
