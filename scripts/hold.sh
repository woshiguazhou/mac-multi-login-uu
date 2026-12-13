#!/usr/bin/env bash
# Keep the macOS runner session alive so the remote desktop stays reachable.
set -uo pipefail
M="${1:-330}"
case "$M" in ''|*[!0-9]*) M=330;; esac
[ "$M" -gt 350 ] && M=350
echo "holding session for $M minutes (job hard limit 360 min)"
END=$(( $(date +%s) + M*60 ))
while [ "$(date +%s)" -lt "$END" ]; do
  sleep 60
  printf '[%s] alive, GUI owner=%s, UU procs=%s\n' \
    "$(date '+%H:%M:%S')" \
    "$(stat -f '%Su' /dev/console 2>/dev/null || echo none)" \
    "$(pgrep -fl 'UU|uuyc|uuremote' 2>/dev/null | wc -l | tr -d ' ')"
done
echo "hold finished"
