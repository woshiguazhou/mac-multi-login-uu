#!/usr/bin/env bash
# Install UU Remote (网易UU远程) controlled-side on the macOS runner.
# Official macOS package endpoint resolved from uuyc.163.com download page:
#   https://api.nrd.nie.163.com/api/v1/release/dl/4?channel=gwqd -> uuyc_4.51.0.pkg
set -uo pipefail

PKG_URL="https://api.nrd.nie.163.com/api/v1/release/dl/4?channel=gwqd"
WORK="$RUNNER_TEMP/uu"; mkdir -p "$WORK"

echo "=== 1. download ==="
curl -fL --retry 3 --retry-delay 2 --max-time 300 "$PKG_URL" -o "$WORK/uuyc.pkg" || {
  echo "FATAL: download failed"; exit 1; }
ls -lh "$WORK/uuyc.pkg"
file "$WORK/uuyc.pkg"
shasum -a 256 "$WORK/uuyc.pkg"

echo "=== 2. inspect package payload BEFORE installing ==="
pkgutil --expand "$WORK/uuyc.pkg" "$WORK/expanded" 2>/dev/null || true
find "$WORK/expanded" -maxdepth 2 -name "PackageInfo" -o -name "*.app" 2>/dev/null | head -20
pkgutil --check-signature "$WORK/uuyc.pkg" 2>&1 | head -20 || true

echo "=== 3. install (passwordless sudo on GitHub macOS runners) ==="
sudo installer -pkg "$WORK/uuyc.pkg" -target / 2>&1 | tail -30
INSTALL_RC=${PIPESTATUS[0]}
echo "installer RC=$INSTALL_RC"

echo "=== 4. locate app / helper ==="
find /Applications /Library -maxdepth 3 -iname "*uu*" -print 2>/dev/null | head -30
APP=$(find /Applications -maxdepth 2 -iname "*UU*.app" -print -quit 2>/dev/null)
echo "APP=${APP:-NONE}"

echo "=== 5. launch controlled side ==="
if [ -n "${APP:-}" ]; then
  open -a "$APP" 2>&1 || echo "open failed (headless GUI session?)"
  sleep 8
  pgrep -fl "UU|uuyc|uuremote" | head -20 || echo "no process yet"
else
  echo "NOT RUN: app launch (app not found)"
fi

echo "=== 6. TCC permissions (Screen Recording / Accessibility) ==="
# macOS gates remote-control capture behind TCC. On headless CI there is no UI to click,
# so attempt direct TCC.db grant. BEST EFFORT: on SIP-protected images this fails.
TCC="$HOME/Library/Application Support/com.apple.TCC/TCC.db"
if sudo sqlite3 "$TCC" "SELECT count(*) FROM access;" >/dev/null 2>&1; then
  echo "user TCC.db writable"
  for svc in kTCCServiceScreenCapture kTCCServiceAccessibility; do
    BID=$(defaults read "${APP:-/dev/null}/Contents/Info" CFBundleIdentifier 2>/dev/null || echo "")
    [ -n "$BID" ] && sudo sqlite3 "$TCC" \
      "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version) \
       VALUES ('$svc','$BID',0,2,4,1);" 2>&1 | head -5
  done
else
  echo "NOT RUN: TCC grant (SIP-protected TCC.db, sudo sqlite3 denied)"
  echo "-> remote desktop capture will need manual GUI authorization, i.e. UU Remote may install but not be controllable headlessly"
fi

echo "=== 7. device id / verification code probe ==="
# UU Remote exposes 设备ID+验证码 in the app UI. Only probe local config/log files,
# never print to public logs unmasked.
CANDIDATES=(
  "$HOME/Library/Preferences"
  "$HOME/Library/Application Support"
  "/Library/Application Support"
)
for d in "${CANDIDATES[@]}"; do
  [ -d "$d" ] && grep -rilsE 'deviceid|device_id|verifycode|verification|uuyc|uuremote' "$d" 2>/dev/null | head -10
done
echo "NOT RUN: 设备ID/验证码 extraction (requires GUI session; probe paths listed above)"

echo "=== install_uu.sh done RC=$INSTALL_RC ==="
