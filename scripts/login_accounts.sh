#!/usr/bin/env bash
# Batch Apple ID login on the macOS runner.
# Secret APPLE_ACCOUNTS_JSON = JSON array of objects:
#   [{"email":"...","password":"...","auth_code":"123456","keychain_passphrase":"..."}]
# auth_code may be "" (omit) for accounts without 2FA pending.
# keychain_passphrase is a LOCAL keychain unlock passphrase, NOT the Apple ID password.
set -uo pipefail

: "${ACCOUNTS_JSON:?ERROR: secret APPLE_ACCOUNTS_JSON is not set}"
WORK="$RUNNER_TEMP/accts"; mkdir -p "$WORK"
printf '%s' "$ACCOUNTS_JSON" > "$WORK/accounts.json"
chmod 600 "$WORK/accounts.json"

# Never echo secrets into public repo logs.
echo "::add-mask::$(printf '%s' "$ACCOUNTS_JSON" | tr -d '\n')"

command -v ipatool >/dev/null 2>&1 || {
  echo "ipatool MISSING -> installing from project source is out of scope; use xtool setup instead"
  echo "NOT RUN: batch login"
  exit 0
}

N=$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$WORK/accounts.json")
echo "accounts to process: $N"

for ((i=0;i<N;i++)); do
  read -r EMAIL PASS CODE KP < <(python3 -c '
import json,sys
a=json.load(open(sys.argv[1]))[int(sys.argv[2])]
print(a.get("email",""), a.get("password",""), a.get("auth_code",""), a.get("keychain_passphrase",""))
' "$WORK/accounts.json" "$i")

  echo "::add-mask::$EMAIL"
  echo "::add-mask::$PASS"
  echo "::add-mask::$CODE"
  echo "::add-mask::$KP"
  echo "--- account #$((i+1)) : ${EMAIL:0:3}*** ---"

  ARGS=(auth login --email "$EMAIL" --password "$PASS" --keychain-passphrase "$KP" --non-interactive)
  [ -n "$CODE" ] && ARGS+=(--auth-code "$CODE")

  OUT=$(ipatool "${ARGS[@]}" 2>&1) || true
  # scrub any credential echo before printing
  printf '%s\n' "$OUT" | sed -E "s/$PASS/[REDACTED]/g; s/$EMAIL/[EMAIL]/g" | tail -20

  if printf '%s' "$OUT" | grep -qiE '2FA code is required|auth code is required'; then
    echo "RESULT #$((i+1)): NEEDS_2FA -> set auth_code in APPLE_ACCOUNTS_JSON and re-run"
  elif printf '%s' "$OUT" | grep -qiE '"success": *true|login successful'; then
    echo "RESULT #$((i+1)): OK"
  else
    echo "RESULT #$((i+1)): INCONCLUSIVE (see scrubbed output above)"
  fi

  ipatool auth info --keychain-passphrase "$KP" 2>&1 | tail -10 || true
done

echo "=== batch login finished (NOT RUN steps marked above) ==="
