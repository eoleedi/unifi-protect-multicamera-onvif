#!/bin/bash
# Install (or remove with --uninstall) the systemd drop-in that re-applies the mod
# whenever Protect starts with an unpatched service.js, such as after a Protect update.
# Does not restart Protect.
set -euo pipefail

MD="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
DIR=/etc/systemd/system/unifi-protect.service.d
CONF="$DIR/onvifmod-autoapply.conf"

if [ "${1:-}" = "--uninstall" ]; then
  rm -f "$CONF"
  systemctl daemon-reload
  echo "Removed $CONF. Protect updates will no longer re-apply the mod."
  exit 0
fi

chmod 755 "$MD/autoapply.sh" "$MD/apply.sh"
mkdir -p "$DIR"
# "+" runs the hook as root (Protect itself runs as unifi-protect); "-" means a
# failing hook can never stop Protect from starting.
cat > "$CONF" <<EOF
[Service]
ExecStartPre=-+$MD/autoapply.sh pre
ExecStartPost=-+$MD/autoapply.sh started
EOF
systemctl daemon-reload
echo "Installed $CONF"
echo "Protect now re-applies the mod from $MD when it starts unpatched."
echo "Its messages:   journalctl -u unifi-protect | grep onvifmod-autoapply"
echo "Remove it:      $MD/install-autoapply.sh --uninstall"
