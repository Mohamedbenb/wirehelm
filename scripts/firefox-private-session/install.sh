#!/bin/sh
set -eu
umask 077
src=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
dest="$HOME/.local/lib/wirehelm/firefox-private-session"
registry="$HOME/.mozilla/native-messaging-hosts"
if [ "$(id -u)" -eq 0 ]; then
  printf '%s\n' 'Run this as your Firefox user.' >&2
  exit 1
fi
/usr/bin/python3 -c 'from cryptography.hazmat.primitives.ciphers.aead import AESGCM'
mkdir -p -- "$dest" "$registry"
staged=$(mktemp "$dest/.bridge.XXXXXX")
trap 'rm -f -- "$staged"' EXIT
install -m 0600 "$src/bridge.py" "$staged"
mv -f -- "$staged" "$dest/bridge.py"
cat > "$dest/native-host" <<'WIREHELM_HOST'
#!/bin/sh
exec /usr/bin/python3 "$(dirname -- "$0")/bridge.py" serve
WIREHELM_HOST
chmod 0700 "$dest/native-host"
/usr/bin/python3 - "$registry" "$dest/native-host" <<'WIREHELM_MANIFEST'
import json
from pathlib import Path
import sys

manifest = {
    "name": "com.wirehelm.private_tabs",
    "description": "Local Wirehelm Private Tabs helper",
    "path": sys.argv[2],
    "type": "stdio",
    "allowed_extensions": ["private-tabs@wirehelm.local"],
}
(Path(sys.argv[1]) / "com.wirehelm.private_tabs.json").write_text(json.dumps(manifest) + "\n")
WIREHELM_MANIFEST
printf '%s\n' 'Wirehelm’s local Firefox helper is installed. Enable the add-on in the Firefox profile you want to use.'
