#!/usr/bin/env bash
# btop must draw every box it makes room for after a reload (SIGUSR2), the signal
# Noctalia sends when it re-renders the theme.  Without the patch a box toggled
# since startup gets its space back and is never drawn: old text stays there.
# Needs btop-under-test as $1 and tmux on PATH.  No GPU needed: the bug is the
# same for any box, so the keys used are 4 (process list) on a CPU-only layout.
set -euo pipefail

btop=$(command -v "$1")
work=$(mktemp -d)
export HOME="$work" XDG_CONFIG_HOME="$work/config" XDG_STATE_HOME="$work/state"
export XDG_RUNTIME_DIR="$work" LANG=C.UTF-8

T() { tmux -u -S "$work/tmux.sock" -f /dev/null "$@"; }
trap 'T kill-server 2>/dev/null || true; rm -rf "$work"' EXIT

screen() { T capture-pane -p; }

# wait_for present|absent <text>: poll the screen for up to 20 s.
wait_for() {
    local i shown
    for ((i = 0; i < 200; i++)); do
        shown=absent
        if [[ $(screen) == *"$2"* ]]; then shown=present; fi
        if [[ $shown == "$1" ]]; then return 0; fi
        sleep 0.1
    done
    echo "FAIL: '$2' is not $1 on screen:" >&2
    screen >&2
    return 1
}

start() {
    mkdir -p "$XDG_CONFIG_HOME/btop"
    printf 'shown_boxes = "%s"\nsave_config_on_exit = False\n' "$1" > "$XDG_CONFIG_HOME/btop/btop.conf"
    T new-session -d -x 200 -y 60 "exec $btop --force-utf"
    pid=$(T list-panes -F '#{pane_pid}')
    wait_for present '⁴proc'
}

echo "toggle a box off, then reload: the configured layout is drawn again"
start "cpu mem net proc"
T send-keys 4
wait_for absent '⁴proc'
kill -USR2 "$pid"
wait_for present '⁴proc'
T kill-server

echo "a GPU box configured on a machine without one: reload still draws the others"
start "cpu gpu0 mem net proc"
T send-keys 4
wait_for absent '⁴proc'
kill -USR2 "$pid"
wait_for present '⁴proc'
kill -0 "$pid"

echo OK
