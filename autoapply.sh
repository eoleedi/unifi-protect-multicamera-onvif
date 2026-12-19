#!/bin/bash
# Re-apply the mod when Protect starts with an unpatched service.js (after a Protect update).
# systemd runs this through the drop-in that install-autoapply.sh writes:
#   autoapply.sh pre      before Protect starts: patch if needed, or undo a patch that kept Protect from starting
#   autoapply.sh started  once Protect reports ready: the last patch is confirmed good
# It never makes Protect fail to start: on any problem it logs and leaves service.js as it is.
set -uo pipefail

MD="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
APP=${ONVIFMOD_APP:-/usr/share/unifi-protect/app}
SVC="$APP/service.js"
STATE=${ONVIFMOD_STATE:-/var/lib/onvifmod}
MARKER='third-party-cameras/onvif-helper'   # route that only the patched bundle has

log() { echo "onvifmod-autoapply: $*"; }

mkdir -p "$STATE"

case "${1:-pre}" in
  started)
    rm -f "$STATE/pending"
    exit 0
    ;;
  pre) ;;
  *)
    echo "usage: $0 [pre|started]" >&2
    exit 2
    ;;
esac

[ -f "$SVC" ] || { log "$SVC not found; nothing to do"; exit 0; }

# The last start after a patch never reached ready: put the unpatched bundle back.
if [ -f "$STATE/pending" ]; then
  read -r stock_hash < "$STATE/pending"
  rm -f "$STATE/pending"
  if [ -f "$STATE/service.js.stock" ]; then
    cp -p "$STATE/service.js.stock" "$SVC"
    echo "$stock_hash" >> "$STATE/failed"
    log "Protect did not start after patching; restored the unpatched service.js and will not patch this build again"
    log "to allow another try: remove $STATE/failed"
  else
    log "Protect did not start after patching, but $STATE/service.js.stock is missing; left service.js as it is"
  fi
  exit 0
fi

grep -qF "$MARKER" "$SVC" && exit 0

hash=$(sha256sum "$SVC" | cut -d' ' -f1)
if grep -qxF "$hash" "$STATE/failed" 2>/dev/null; then
  log "service.js is unpatched, but patching this build failed before; skipping"
  exit 0
fi

version=$(dpkg-query -W -f='${Version}' unifi-protect 2>/dev/null || echo unknown)
log "service.js is unpatched (Protect $version); applying the mod"
cp -p "$SVC" "$STATE/service.js.stock"

output=$(ONVIFMOD_APP="$APP" "$MD/apply.sh" 2>&1)
# Judge by the result, not the exit code: apply.sh can fail after the swap (helper page copy).
if grep -qF "$MARKER" "$SVC"; then
  echo "$hash" > "$STATE/pending"
  log "patched Protect $version"
else
  rm -f "$SVC.new"
  echo "$hash" >> "$STATE/failed"
  log "apply.sh failed; Protect $version starts unpatched and this build will not be tried again"
  printf '%s\n' "$output" | tail -n 5 | sed 's/^/onvifmod-autoapply:   /'
fi
exit 0
