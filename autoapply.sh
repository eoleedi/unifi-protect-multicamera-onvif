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
MAX_STARTS=3          # starts without reaching ready before the patch is undone
MIN_FREE_KB=102400    # each run writes about five 12 MB copies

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

sha() { sha256sum "$1" | cut -d' ' -f1; }
patched() { grep -qF "$MARKER" "$SVC"; }
# Copy next to the target, then rename, so an interruption never leaves half a file.
replace() { cp -p "$1" "$2.tmp" && mv -f "$2.tmp" "$2" || { rm -f "$2.tmp"; return 1; }; }

if patched; then
  [ -f "$STATE/pending" ] || exit 0
  # The last patch has not been confirmed: earlier starts with it never reached ready.
  read -r key bundle starts < "$STATE/pending"
  if [ "$(sha "$SVC")" != "$bundle" ]; then
    rm -f "$STATE/pending"   # not the bundle this hook patched, so its stock copy may not match
  elif [ "$starts" -lt "$MAX_STARTS" ]; then
    # One such start proves little: it may just have been interrupted.
    echo "$key $bundle $((starts + 1))" > "$STATE/pending"
    log "Protect has not reached ready since patching; start $((starts + 1)) of $MAX_STARTS before undoing it"
  elif replace "$STATE/service.js.stock" "$SVC"; then
    echo "$key" >> "$STATE/failed"
    rm -f "$STATE/pending"
    log "Protect failed to start $MAX_STARTS times after patching; restored the unpatched service.js"
    log "this build is skipped until the patch changes; to retry now: rm $STATE/failed"
  else
    log "Protect failed to start after patching, but restoring $STATE/service.js.stock failed"
  fi
  exit 0
fi

rm -f "$STATE/pending"   # an update replaced the bundle it was about
# The same build is worth another try once the patch itself changes.
key=$(cat "$SVC" "$MD/patch_onvif.py" "$MD/apply.sh" | sha256sum | cut -d' ' -f1)
if grep -qxF "$key" "$STATE/failed" 2>/dev/null; then
  log "service.js is unpatched, but this patch failed on this build before; skipping"
  exit 0
fi

version=$(dpkg-query -W -f='${Version}' unifi-protect 2>/dev/null || echo unknown)
free=$(df -Pk "$APP" | awk 'NR==2 {print $4}')
if [ "${free:-0}" -lt "$MIN_FREE_KB" ] || ! replace "$SVC" "$STATE/service.js.stock"; then
  log "not enough disk space to patch Protect $version safely; it starts unpatched, next start tries again"
  exit 0
fi

log "service.js is unpatched (Protect $version); applying the mod"
output=$(ONVIFMOD_APP="$APP" "$MD/apply.sh" 2>&1)
# Judge by the result, not the exit code: apply.sh can fail after the swap (helper page copy).
if patched; then
  echo "$key $(sha "$SVC") 1" > "$STATE/pending"
  log "patched Protect $version"
else
  rm -f "$SVC.new"
  echo "$key" >> "$STATE/failed"
  log "apply.sh failed; Protect $version starts unpatched, and this build is skipped until the patch changes"
  printf '%s\n' "$output" | tail -n 5 | sed 's/^/onvifmod-autoapply:   /'
fi
exit 0
