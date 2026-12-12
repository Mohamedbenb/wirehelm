#!/bin/sh
# The Python source arrives over SSH stdin.
set -eu
umask 077
command -v python3 >/dev/null
systemctl --user show-environment >/dev/null
dir="$HOME/.local/lib/wirehelm/recorder"
units="$HOME/.config/systemd/user"
unit=wirehelm-recorder.service
mkdir -p "$dir" "$units"
tmp=$(mktemp "$dir/.install.XXXXXX")
trap 'rm -f "$tmp"' EXIT
cat > "$tmp"
python3 -c 'import sys,sqlite3; assert sys.version_info >= (3,9); compile(open(sys.argv[1]).read(), "recorder.py","exec")' "$tmp"
if test -f "$units/$unit" && ! grep -qx '# Managed by Wirehelm' "$units/$unit"; then exit 1; fi
mv "$tmp" "$dir/recorder.py"
cat > "$units/$unit" <<'EOF'
# Managed by Wirehelm
[Unit]
Description=Wirehelm flight recorder
[Service]
ExecStart=/usr/bin/python3 -I %h/.local/lib/wirehelm/recorder/recorder.py collect
Restart=on-failure
RestartSec=20
Nice=10
UMask=0077
NoNewPrivileges=true
[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user --quiet enable "$unit"
systemctl --user restart "$unit"
systemctl --user is-active --quiet "$unit"
echo WH_INSTALLED
