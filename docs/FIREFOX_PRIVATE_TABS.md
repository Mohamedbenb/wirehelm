# Private Firefox tabs

On a connected CachyOS PC, open **Tools → Security & privacy → Private Firefox tabs**. With add-on 0.2.1 and the updated PC helper, the screen checks open private windows when opened or when the app resumes. Tap **Refresh windows** to check again. The list shows tab counts without page titles or addresses and requires no biometric approval. Tap a window to save it, optionally name it, and confirm with biometrics. Older versions offer **Save private window** and prompt for a window during save when supported. A window with the same URLs in the same order as an existing backup reuses that backup and keeps its name. Choose **Close private window after saving** to close the captured window after a backup is ready. The picker and close option need add-on 0.2.0 and the updated PC helper. If tabs change during saving, the window stays open. Tap **View saved sessions** to open the library, then use a backup’s menu to restore, rename, or delete it. Viewing the saved library and managing backups require biometric approval. Renaming changes the encrypted label and works while Firefox is closed. After reboot, sign in to Plasma and use the same phone and saved PC entry.

## Send a link from the phone

Open **Firefox tabs** in the connected CachyOS device’s Tools. With add-on 0.2.4 and the current PC helper, regular windows display the active tab’s title and the total tab count. Tap the save icon to encrypt a regular window backup. The library labels regular and private backups and restores them in the corresponding window type. Private window lists show tab counts only. The window list sends no URLs, and backup URLs stay on the PC. Firefox’s Home and New Tab pages are saved as blank tabs.

Tap **Send link** and paste an HTTP or HTTPS link. Wirehelm uses the single private window if one is open, asks you to choose by tab count if there are several, and opens a new private window if there are none. **Send link** requires add-on 0.2.2 or later. If the selected window or its tab count changes, refresh and choose again.

Wirehelm encodes spaces in pasted links before sending them and supports links up to 32 KiB with the current PC helper. After updating the helper, disable and re-enable **Wirehelm Private Tabs** in Firefox’s Add-ons Manager to load the new helper in the current browser session.

The link travels over the existing SSH connection to Firefox and is not added to the backup library. The phone receives a status only. Existing private tab titles and addresses stay on the PC.

## PC setup

1. As the same Linux account that runs Firefox and accepts the Wirehelm SSH connection, run `sh scripts/firefox-private-session/install.sh`. It needs system Python with `cryptography` (`python-cryptography` on CachyOS). The installer registers a local native messaging host and copies its helper.
2. Install the **Wirehelm Private Tabs** add-on in the intended Firefox profile, then give it **Run in Private Windows** permission. A persistent installation on release Firefox needs a Mozilla-signed XPI. For a temporary installation, load `scripts/firefox-private-session/addon/manifest.json` from `about:debugging` → **This Firefox** → **Load Temporary Add-on**. Firefox removes a temporary add-on on restart. Reload it and allow private-window access again before trying a restore, or use a signed XPI to restore directly from the phone.
3. Open the private window to save. On add-on 0.1.0, focus the window you want before tapping **Save private window**. Verify the result with a dummy window before relying on it for a reboot.

When updating an existing installation, rerun the helper installer and install the updated signed XPI to reload the native host. Add-on 0.1.0 supports the session library and duplicate detection with the updated helper. Closing the saved window requires 0.2.0.

## Sign for a permanent installation

In the [Mozilla Add-ons Developer Hub](https://addons.mozilla.org/developers/), open the existing **Wirehelm Private Tabs** entry and upload `build/artifacts/Wirehelm-Private-Tabs-0.2.4-unsigned.xpi` as a new version. For a first submission, choose **On your own** to keep it unlisted. Download the signed XPI, then use **Install Add-on From File** in Firefox’s `about:addons` and enable **Run in Private Windows**. The XPI contains the extension code and manifest. [Mozilla’s signing guide](https://extensionworkshop.com/documentation/publish/signing-and-distribution-overview/)

## Native messaging compatibility

The `windows` response retains the original private `windows` array and adds `regularWindows` and versioned capability metadata. An absent regular array means an older component did not report regular windows. The legacy `openTab` command targets private windows. Clients can check `protocol.linkScopes` before using `openScopedTab` with an explicit scope. This gives future Wirehelm releases a way to offer regular-window link sending using the existing signed extension. Both commands verify the target window type and tab count. Firefox-side behavior changes still require a new signed XPI.

## Backup contents

The helper stores names, save times, URL order and the selected tab in `~/.local/share/wirehelm/firefox-private-tabs-library.enc`. It uses AES-256-GCM and derives the encryption key with scrypt from the random 32-byte secret protected by the phone’s Android Keystore. The file is created with mode `0600`. The phone sends the secret over SSH stdin and receives status and backup labels, IDs and dates. Tab addresses stay between Firefox and the native helper on the PC. The library holds up to 64 named or unnamed backups and 32 MiB of serialized data. An existing biometric backup stays in its original file and appears as **Previous backup** in the library. Clearing Wirehelm’s app data or changing biometric enrollment can make backups unreadable.

Build 356 passphrase backups remain in `~/.local/share/wirehelm/firefox-private-tabs.enc`. To recover one, open Firefox with the add-on and run `read -rs old_backup_passphrase && printf '%s' "$old_backup_passphrase" | /usr/bin/python3 "$HOME/.local/lib/wirehelm/firefox-private-session/bridge.py" restore` from Bash on the PC, then `unset old_backup_passphrase`. Save the reopened window from Wirehelm to create a biometric backup.

Restoration opens fresh pages. A search encoded in a URL opens the same query again. Private cookies, logged-in sessions, form text, back and forward history, and live page state are discarded by Firefox. The helper accepts HTTP and HTTPS tabs and blank tabs. A window with pages the add-on cannot reopen fails before replacing the last backup.
