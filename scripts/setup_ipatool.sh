#!/usr/bin/env bash
# Install official ipatool 2.8.1 macOS binary on the runner.
# Release assets: https://github.com/majd/ipatool/releases/tag/v2.8.1
#   ipatool-2.8.1-macos-arm64.tar.gz (+ .sha256sum)
#   ipatool-2.8.1-macos-amd64.tar.gz (+ .sha256sum)
set -euo pipefail

VER="2.8.1"
case "$(uname -m)" in
  arm64) ARCH="arm64" ;;
  x86_64) ARCH="amd64" ;;
  *) echo "FATAL: unsupported arch $(uname -m)"; exit 1 ;;
esac
NAME="ipatool-${VER}-macos-${ARCH}.tar.gz"
BASE="https://github.com/majd/ipatool/releases/download/v${VER}"
BIN="$RUNNER_TEMP/bin"
mkdir -p "$BIN" "$RUNNER_TEMP/ipatool-dl"

echo "=== download $NAME ==="
curl -fL --retry 4 --retry-delay 3 --max-time 600 "$BASE/$NAME" -o "$RUNNER_TEMP/ipatool-dl/$NAME"
curl -fL --retry 4 --retry-delay 3 --max-time 120 "$BASE/$NAME.sha256sum" -o "$RUNNER_TEMP/ipatool-dl/$NAME.sha256sum"
ls -lh "$RUNNER_TEMP/ipatool-dl/$NAME"
cat "$RUNNER_TEMP/ipatool-dl/$NAME.sha256sum"

echo "=== verify sha256 ==="
( cd "$RUNNER_TEMP/ipatool-dl" && shasum -a 256 -c "$NAME.sha256sum" )

echo "=== extract ==="
tar -xzf "$RUNNER_TEMP/ipatool-dl/$NAME" -C "$RUNNER_TEMP/ipatool-dl"
find "$RUNNER_TEMP/ipatool-dl" -maxdepth 3 -type f -printf '%p %s bytes\n' 2>/dev/null || \
  find "$RUNNER_TEMP/ipatool-dl" -maxdepth 3 -type f -exec ls -lh {} \;

EXE=$(find "$RUNNER_TEMP/ipatool-dl" -type f -name ipatool -perm -u+x -print -quit 2>/dev/null || true)
if [ -z "$EXE" ]; then
  echo "FATAL: ipatool binary not found in archive"; exit 1
fi
cp "$EXE" "$BIN/ipatool"
chmod +x "$BIN/ipatool"
echo "$BIN" >> "$GITHUB_PATH"

echo "=== smoke test ==="
"$BIN/ipatool" --version
"$BIN/ipatool" auth --help | head -20

echo "=== keychain backend probe ==="
# ipatool 2.8.1 resolves state dir from XDG_STATE_HOME (falls back to ~/.ipatool)
# and prefers the macOS system keychain, then file backend.
echo "XDG_STATE_HOME=${XDG_STATE_HOME:-<unset>}"
command -v security || true
echo "SETUP_OK binary=$BIN/ipatool"
