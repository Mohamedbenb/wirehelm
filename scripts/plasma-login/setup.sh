#!/bin/sh
set -eu
src=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
[ "$(id -u)" = 0 ] || { echo 'Run this installer as administrator.' >&2; exit 1; }
account=${1:?Usage: setup.sh ACCOUNT or setup.sh remove}
helper=/usr/local/libexec/wirehelm-plasma-sign-in
rule=/etc/sudoers.d/wirehelm-plasma-sign-in
dropin=/etc/systemd/user/plasma-login.service.d
legacy=/etc/wirehelm/plasma-login

if [ "$account" = remove ]; then
  rm -f -- "$rule" "$helper" "$dropin/wirehelm-accessibility.conf"
  exit 0
fi
printf '%s\n' "$account" | grep -Eq '^[a-z_][a-z0-9_-]*$'
[ "$(id -u "$account")" -ge 1000 ]
[ "$(basename "$(readlink -f /etc/systemd/system/display-manager.service)")" = plasmalogin.service ]
test -x /usr/lib/plasma-login-greeter
test -c /dev/uinput
/usr/bin/python3 -I -c 'import gi; gi.require_version("Atspi", "2.0"); from gi.repository import Atspi'

staging=$(mktemp -d /etc/sudoers.d/.wirehelm-sign-in.XXXXXX)
trap 'rm -f -- "$staging/rule"; rmdir -- "$staging"' EXIT
printf '%s ALL=(root) NOPASSWD: %s ""\n' "$account" "$helper" > "$staging/rule"
chmod 0440 "$staging/rule"
/usr/bin/visudo -cf "$staging/rule"
install -d -m 0755 "$(dirname -- "$helper")" "$dropin"
install -o root -g root -m 0755 "$src/sign-in.py" "$helper"
printf '[Service]\nEnvironment=QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1\n' > "$dropin/wirehelm-accessibility.conf"
chmod 0644 "$dropin/wirehelm-accessibility.conf"
mv -fT -- "$staging/rule" "$rule"

rm -f -- /etc/systemd/user/plasma-login-wayland.target.wants/wirehelm-greeter-rdp.service \
  /etc/systemd/user/wirehelm-greeter-rdp.service "$legacy/krdpserverrc" \
  "$legacy/tls/server.crt" "$legacy/tls/server.key"
for directory in "$legacy/tls" "$legacy"; do
  if [ -d "$directory" ]; then rmdir -- "$directory" 2>/dev/null || true; fi
done
printf '%s\n' 'SSH sign-in helper installed. Experimental login-screen RDP configuration removed.'
