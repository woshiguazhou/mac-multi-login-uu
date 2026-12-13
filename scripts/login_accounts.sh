#!/usr/bin/env bash
# Batch Apple ID login on GitHub-hosted macOS runner.
#
# Secret APPLE_ACCOUNTS_JSON = JSON array:
#   [{"email":"...","password":"...","auth_code":"","keychain_passphrase":"..."}]
#   auth_code: 6-digit 2FA code; "" = try without one.
#   keychain_passphrase: LOCAL ipatool state unlock passphrase, NOT the Apple ID password.
# Secret REPORT_PASSPHRASE = passphrase used to ENCRYPT exported login states.
#   If unset, nothing sensitive is written to artifacts (public repo / public logs).
#
# Why per-account isolation: ipatool 2.8.1 stores a SINGLE "account" entry in its
# keychain, so logging in account B overwrites account A. We therefore export the
# state after every login and clear the keychain entry before the next one.
# XDG_STATE_HOME isolates the cookie jar per account (see cmd/state_directory.go).
set -uo pipefail

IPATOOL="${IPATOOL:-$RUNNER_TEMP/bin/ipatool}"
WORK="$RUNNER_TEMP/accts"
OUT="$RUNNER_TEMP/login-states"
STATE_ROOT="$WORK/state"
KC_SERVICE="ipatool-auth.service"

mkdir -p "$WORK" "$OUT" "$STATE_ROOT"
chmod 700 "$WORK"

if [ ! -x "$IPATOOL" ]; then
  echo "FATAL: ipatool missing at $IPATOOL (setup_ipatool.sh did not run?)"
  echo "NOT RUN: batch login"
  exit 1
fi

if [ -z "${ACCOUNTS_JSON:-}" ]; then
  echo "FATAL: secret APPLE_ACCOUNTS_JSON is not set"
  echo "NOT RUN: batch login"
  exit 1
fi

printf '%s' "$ACCOUNTS_JSON" > "$WORK/accounts.json"
chmod 600 "$WORK/accounts.json"

N=$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$WORK/accounts.json" 2>/dev/null || echo 0)
if [ "$N" = "0" ]; then
  echo "FATAL: APPLE_ACCOUNTS_JSON is empty or invalid JSON"
  echo "NOT RUN: batch login"
  exit 1
fi
echo "accounts to process: $N"
echo "export encryption: $([ -n "${REPORT_PASSPHRASE:-}" ] && echo ENABLED || echo DISABLED_NO_SECRET)"

SUMMARY="$WORK/summary.txt"
: > "$SUMMARY"

for ((i=0;i<N;i++)); do
  # Use a non-whitespace delimiter (US, 0x1f): with IFS=whitespace, an empty
  # auth_code collapses two separators and shifts keychain_passphrase out of place.
  IFS=$'\037' read -r EMAIL PASS CODE KP < <(python3 -c '
import json,sys
a=json.load(open(sys.argv[1]))[int(sys.argv[2])]
import re
clean=lambda s: re.sub(r"[\s\x00-\x1f]","",str(a.get(s,"") or ""))
print("\037".join([clean(k) for k in ("email","password","auth_code","keychain_passphrase")]))
' "$WORK/accounts.json" "$i")
  KP="${KP%$'\r'}"

  [ -n "$EMAIL" ] && echo "::add-mask::$EMAIL"
  [ -n "$PASS" ]  && echo "::add-mask::$PASS"
  [ -n "$CODE" ]  && echo "::add-mask::$CODE"
  [ -n "$KP" ]    && echo "::add-mask::$KP"
  MASK="${EMAIL:0:3}***@***"
  echo "--- account #$((i+1)) : $MASK ---"

  if [ -z "$EMAIL" ] || [ -z "$PASS" ] || [ -z "$KP" ]; then
    echo "RESULT #$((i+1)) ($MASK): SKIPPED (email/password/keychain_passphrase missing)"
    echo "#$((i+1))|$MASK|SKIPPED" >> "$SUMMARY"
    continue
  fi

  # Isolated cookie jar / file-backend state for this account.
  export XDG_STATE_HOME="$STATE_ROOT/$i"
  mkdir -p "$XDG_STATE_HOME"; chmod 700 "$XDG_STATE_HOME"

  # macOS system keychain is global -> clear the single account slot first.
  security delete-generic-password -s "$KC_SERVICE" -a account >/dev/null 2>&1 || true

  ARGS=(--non-interactive --keychain-passphrase "$KP" --format json auth login
        --email "$EMAIL" --password "$PASS")
  [ -n "$CODE" ] && ARGS+=(--auth-code "$CODE")

  OUT_LOG="$WORK/login_$i.log"
  "$IPATOOL" "${ARGS[@]}" > "$OUT_LOG" 2>&1
  RC=$?

  # Scrub credentials with LITERAL replacement (passwords may contain regex metacharacters).
  EMAIL="$EMAIL" PASS="$PASS" python3 -c '
import os,sys
p,e=os.environ["PASS"],os.environ["EMAIL"]
s=open(sys.argv[1],encoding="utf-8",errors="replace").read()
if p: s=s.replace(p,"[REDACTED]")
if e: s=s.replace(e,"[EMAIL]")
sys.stdout.write("\n".join(s.strip().splitlines()[-20:])+"\n")
' "$OUT_LOG"

  STATUS="FAILED"
  if grep -qiE '2FA code is required|auth code is required|ErrAuthCodeRequired' "$OUT_LOG"; then
    STATUS="NEEDS_2FA"
  elif [ "$RC" -eq 0 ] && grep -q '"success"[[:space:]]*:[[:space:]]*true' "$OUT_LOG"; then
    STATUS="OK"
  elif grep -q '"success"[[:space:]]*:[[:space:]]*true' "$OUT_LOG"; then
    STATUS="OK"
  fi

  echo "RESULT #$((i+1)) ($MASK): $STATUS (rc=$RC)"
  echo "#$((i+1))|$MASK|$STATUS" >> "$SUMMARY"

  # Verify by reading back account info (also scrubbed literally).
  INFO_LOG="$WORK/info_$i.log"
  "$IPATOOL" --non-interactive --keychain-passphrase "$KP" --format json auth info > "$INFO_LOG" 2>&1 || true
  EMAIL="$EMAIL" PASS="$PASS" python3 -c '
import os,sys
p,e=os.environ["PASS"],os.environ["EMAIL"]
s=open(sys.argv[1],encoding="utf-8",errors="replace").read()
if p: s=s.replace(p,"[REDACTED]")
if e: s=s.replace(e,"[EMAIL]")
sys.stdout.write("\n".join(s.strip().splitlines()[-6:])+"\n")
' "$INFO_LOG"
  rm -f "$INFO_LOG"

  if [ "$STATUS" = "OK" ] && [ -n "${REPORT_PASSPHRASE:-}" ]; then
    D="$WORK/export_$i"
    rm -rf "$D"; mkdir -p "$D"; chmod 700 "$D"

    # (1) account item from macOS keychain. byteness/keyring stores data as
    #     hex-encoded bytes on macOS; decode to plain JSON when possible.
    security find-generic-password -s "$KC_SERVICE" -a account -w > "$D/account.keychain-item" 2>/dev/null || true
    python3 -c '
import json,sys,binascii
p=sys.argv[1]
try:
    raw=open(p,"rb").read().strip()
    try: data=bytes.fromhex(raw.decode())
    except Exception: data=raw
    obj=json.loads(data.decode())
    open(p+".json","w",encoding="utf-8").write(json.dumps(obj,indent=2,ensure_ascii=False))
    print("  account item decoded as JSON; keys:", ",".join(sorted(obj.keys())))
except Exception as e:
    print("  account item kept raw (decode skipped:", str(e)[:80], ")")
' "$D/account.keychain-item"
    # (2) device-level anisette / kbsync blobs.
    for k in anisette-v4 kbsync-v1; do
      security find-generic-password -s "$KC_SERVICE" -a "$k" -w > "$D/$k.keychain-item" 2>/dev/null || true
    done
    # (3) isolated cookie jar + any file-backend keychain data.
    [ -d "$XDG_STATE_HOME/ipatool" ] && cp -R "$XDG_STATE_HOME/ipatool" "$D/state-dir"

    cp "$SUMMARY" "$D/summary.txt"
    printf 'index=%s\nstatus=%s\nservice=%s\nipatool=%s\nkeychain_passphrase_hint=the LOCAL keychain_passphrase used for this account\n' \
      "$i" "$STATUS" "$KC_SERVICE" "$("$IPATOOL" --version 2>/dev/null)" > "$D/meta.txt"

    TAR="$OUT/account_${i}.tgz"
    tar -czf "$TAR" -C "$D" . 2>/dev/null || true
    if [ -s "$TAR" ]; then
      openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt \
        -in "$TAR" -out "$TAR.enc" -pass env:REPORT_PASSPHRASE
      rm -f "$TAR"
      echo "  exported encrypted state: $(basename "$TAR.enc") ($(wc -c < "$TAR.enc" | tr -d ' ') bytes)"
    fi
    rm -rf "$D"
  fi

  rm -f "$OUT_LOG"
  security delete-generic-password -s "$KC_SERVICE" -a account >/dev/null 2>&1 || true
  # Space out logins: same Azure egress IP, avoids immediate rate limiting.
  [ "$i" -lt "$((N-1))" ] && sleep 5
done

echo "=== summary (no credentials) ==="
cat "$SUMMARY"
[ -z "${REPORT_PASSPHRASE:-}" ] && echo "NOT RUN: state export (set secret REPORT_PASSPHRASE to enable encrypted artifacts)"
echo "=== batch login finished ==="
