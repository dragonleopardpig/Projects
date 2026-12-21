#!/usr/bin/env bash
# The btop theme hook signals btop for a new theme only: Noctalia also runs it when a
# wallpaper rotation re-applies an unchanged theme.
# Usage: test-btop-reload-hook.sh <btop-reload.sh>
set -euo pipefail

script=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME=$work/home XDG_RUNTIME_DIR=$work/run
unset XDG_CONFIG_HOME
theme=$HOME/.config/btop/themes/noctalia.theme
mkdir -p "$(dirname "$theme")" "$XDG_RUNTIME_DIR" "$work/bin"

# Records each call; PKILL_STATUS=1 is what pkill returns when no btop runs.
cat > "$work/bin/pkill" <<'EOF'
#!/bin/sh
echo "$*" >> "$PKILL_LOG"
exit "${PKILL_STATUS:-0}"
EOF
sed -i "1s|.*|#!$(command -v bash)|" "$work/bin/pkill"
chmod +x "$work/bin/pkill"
export PATH=$work/bin:$PATH PKILL_LOG=$work/calls
: > "$PKILL_LOG"

expect() {  # <signals so far> <what happened>
  bash -euo pipefail "$script"
  local got
  got=$(wc -l < "$PKILL_LOG")
  if [ "$got" -ne "$1" ]; then
    echo "FAIL: $2: $got signals, expected $1" >&2
    exit 1
  fi
}

echo dark > "$theme";  expect 1 "first theme of the session"
expect 1 "wallpaper rotation, same theme"
expect 1 "another rotation"
echo light > "$theme"; expect 2 "theme changed to light"
expect 2 "rotation after the change"
echo dark > "$theme";  expect 3 "theme changed back to dark"
echo nord > "$theme";  PKILL_STATUS=1 expect 4 "no btop running"

if grep -qvx -e '-USR2 -x btop' "$PKILL_LOG"; then
  echo "FAIL: unexpected signal: $(cat "$PKILL_LOG")" >&2
  exit 1
fi
echo OK
