#!/usr/bin/env bash
# Regression tests for ~/.local/bin/night-look with mocked compositor/hardware tools.
# Usage: test-night-look.sh /path/to/night-look
set -euo pipefail

if [ "$#" -lt 1 ] || [ ! -x "$1" ]; then
  echo "Usage: $0 /path/to/night-look" >&2
  exit 2
fi

NIGHT_LOOK=$(realpath "$1")
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/test-night-look.XXXXXX")
export HOME="$ROOT/home"
MOCK_BIN="$ROOT/bin"
MOCK_STATE="$ROOT/mock"
NL_STATE="$HOME/.local/state/night-look"
LOG="$MOCK_STATE/events.log"
mkdir -p "$HOME/.local/state" "$MOCK_BIN" "$MOCK_STATE"

kill_waiter() {
  local pid=""
  if [ -f "$NL_STATE/waiter.pid" ]; then
    pid=$(cat "$NL_STATE/waiter.pid" 2>/dev/null || true)
  fi
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 30); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    kill -KILL "$pid" 2>/dev/null || true
  fi
}

cleanup() {
  trap - EXIT
  kill_waiter
  rm -rf "$ROOT"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  if [ -f "$LOG" ]; then
    echo "--- event log ---" >&2
    cat "$LOG" >&2
  fi
  exit 1
}

set_power() {
  local dpms_gen
  dpms_gen=$(($(cat "$MOCK_STATE/dpms_gen" 2>/dev/null || echo 0) + 1))
  printf '%s\n' "$dpms_gen" > "$MOCK_STATE/dpms_gen"
  rm -f "$MOCK_STATE/saw_power_off"
  printf '%s\n' "$1" > "$MOCK_STATE/power"
}

set_locked() {
  printf '%s\n' "$1" > "$MOCK_STATE/locked"
}

wait_for() {
  local timeout_tenths=$1
  shift
  for _ in $(seq 1 "$timeout_tenths"); do
    if "$@"; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

wait_pid_gone() {
  local pid=$1
  for _ in $(seq 1 40); do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

# --- Mock binaries ---
cat > "$MOCK_BIN/noctalia" <<EOF
#!${BASH}
set -euo pipefail
MOCK_STATE="$MOCK_STATE"
LOG="$LOG"
case "\${1:-} \${2:-} \${3:-}" in
  "msg status ")
    locked=\$(cat "\$MOCK_STATE/locked" 2>/dev/null || echo false)
    printf '{"barVisible":true,"locked":%s}\n' "\$locked"
    ;;
  "msg session lock")
    printf 'true\n' > "\$MOCK_STATE/locked"
    printf 'ok\n'
    ;;
  "msg dpms-off ")
    echo "dpms-off" >> "\$LOG"
    if [ -e "\$MOCK_STATE/dpms_skip_once" ]; then
      rm -f "\$MOCK_STATE/dpms_skip_once"
      printf 'ok\n'
      exit 0
    fi
    delay=\$(cat "\$MOCK_STATE/dpms_delay" 2>/dev/null || echo 0)
    dpms_gen=\$((\$(cat "\$MOCK_STATE/dpms_gen" 2>/dev/null || echo 0) + 1))
    printf '%s\n' "\$dpms_gen" > "\$MOCK_STATE/dpms_gen"
    (
      sleep "\$delay"
      if [ "\$(cat "\$MOCK_STATE/dpms_gen" 2>/dev/null || true)" = "\$dpms_gen" ]; then
        rm -f "\$MOCK_STATE/outputs_override"
        printf 'off\n' > "\$MOCK_STATE/power"
      fi
    ) </dev/null >/dev/null 2>&1 &
    printf 'ok\n'
    ;;
  *)
    exit 1
    ;;
esac
EOF

cat > "$MOCK_BIN/umbriel" <<EOF
#!${BASH}
set -euo pipefail
MOCK_STATE="$MOCK_STATE"
case "\${1:-}" in
  outputs)
    if [ -f "\$MOCK_STATE/outputs_override" ]; then
      cat "\$MOCK_STATE/outputs_override"
    else
      power=\$(cat "\$MOCK_STATE/power" 2>/dev/null || echo on)
      [ "\$power" = "off" ] && : > "\$MOCK_STATE/saw_power_off"
      printf 'Output DP-1\n  Enabled: yes\n  Power: %s\n' "\$power"
    fi
    ;;
  settle)
    exit 0
    ;;
  *)
    exit 1
    ;;
esac
EOF

cat > "$MOCK_BIN/gpro-led" <<EOF
#!${BASH}
set -euo pipefail
echo "keys-dark" >> "$LOG"
if [ -e "$MOCK_STATE/gpro_fail" ]; then
  exit 1
fi
exit 0
EOF

for restore_cmd in gpro-sioyek sioyek-keyboard-lights; do
  cat > "$MOCK_BIN/$restore_cmd" <<EOF
#!${BASH}
echo "keys-back" >> "$LOG"
exit 0
EOF
done

cat > "$MOCK_BIN/systemctl" <<EOF
#!${BASH}
exit 1
EOF

cat > "$MOCK_BIN/journalctl" <<EOF
#!${BASH}
exit 1
EOF

cat > "$MOCK_BIN/ddcutil" <<EOF
#!${BASH}
exit 1
EOF

cat > "$MOCK_BIN/logger" <<EOF
#!${BASH}
exit 0
EOF

cat > "$MOCK_BIN/notify-send" <<EOF
#!${BASH}
exit 0
EOF

chmod +x "$MOCK_BIN"/*

export PATH="$MOCK_BIN:$PATH"
export XDG_CURRENT_DESKTOP=umbriel

reset_case() {
  kill_waiter
  rm -rf "$NL_STATE"
  mkdir -p "$NL_STATE"
  rm -f "$MOCK_STATE/outputs_override" "$MOCK_STATE/dpms_skip_once" "$MOCK_STATE/always-on.conf"
  unset NIGHT_LOOK_REBLANK_SECONDS NIGHT_LOOK_DROPIN || true
  set_power on
  set_locked false
  printf '0.1\n' > "$MOCK_STATE/dpms_delay"
  rm -f "$MOCK_STATE/gpro_fail"
  : > "$LOG"
}

count_event() {
  local count
  count=$(grep -xc "$1" "$LOG" 2>/dev/null || true)
  echo "$count"
}

power_is_off() {
  [ "$(cat "$MOCK_STATE/power" 2>/dev/null || true)" = "off" ]
}

waiter_saw_off() {
  [ -e "$MOCK_STATE/saw_power_off" ]
}

dpms_off_at_least() {
  [ "$(count_event dpms-off)" -ge "$1" ]
}

has_waiter_pid() {
  [ -s "$NL_STATE/waiter.pid" ]
}

# 1. Async dpms-off race (outputs stay 'on' for 0.7 s after dpms-off returns)
reset_case
printf '0.7\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 power_is_off || fail "Case 1: mock power never turned off"
sleep 1.4
[ -e "$NL_STATE/keys-dark" ] || fail "Case 1: keys-dark state missing after async dpms-off"
[ "$(count_event keys-dark)" -eq 1 ] || fail "Case 1: expected 1 keys-dark, got $(count_event keys-dark)"
[ "$(count_event keys-back)" -eq 0 ] || fail "Case 1: premature keys-back during async dpms-off"
echo "PASS: Case 1 (async dpms-off wait)"

# 2. Wake -> re-blank while locked -> wake -> unlock
# Continues from Case 1 with waiter running and screens off.
wait_for 20 has_waiter_pid || fail "Case 2: waiter.pid missing"
pid1=$(cat "$NL_STATE/waiter.pid")

set_power on
wait_for 30 test ! -e "$NL_STATE/keys-dark" || fail "Case 2: keys-dark not cleared on wake"
[ "$(count_event keys-back)" -eq 1 ] || fail "Case 2: expected 1 keys-back on wake, got $(count_event keys-back)"

set_power off
wait_for 30 test -e "$NL_STATE/keys-dark" || fail "Case 2: keys not re-darkened when displays re-blanked while locked"
[ "$(count_event keys-dark)" -eq 2 ] || fail "Case 2: expected 2 keys-dark after re-blank, got $(count_event keys-dark)"

sleep 1.4
[ "$(count_event keys-dark)" -eq 2 ] || fail "Case 2: keys-dark re-run needlessly while screens stayed off"

set_power on
wait_for 30 test ! -e "$NL_STATE/keys-dark" || fail "Case 2: keys not restored on second wake"
[ "$(count_event keys-back)" -eq 2 ] || fail "Case 2: expected 2 keys-back on second wake, got $(count_event keys-back)"

set_locked false
wait_pid_gone "$pid1" || fail "Case 2: waiter did not exit on unlock"
echo "PASS: Case 2 (wake -> re-blank while locked -> wake -> unlock)"

# 3. Re-invoking night-look on while locked (F1 pressed again on lockscreen)
reset_case
printf '0.2\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 power_is_off || fail "Case 3: initial blank failed"
wait_for 20 has_waiter_pid || fail "Case 3: initial waiter.pid missing"
pid1=$(cat "$NL_STATE/waiter.pid")
gen1=$(cat "$NL_STATE/waiter.gen")

# Simulate F1 key press waking displays before compositor invokes F1 keybind
set_power on
printf '0.5\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on

gen2=$(cat "$NL_STATE/waiter.gen" 2>/dev/null || true)
[ "$gen2" != "$gen1" ] || fail "Case 3: waiter.gen did not change"
wait_pid_gone "$pid1" || fail "Case 3: superseded waiter $pid1 still alive"

wait_for 30 power_is_off || fail "Case 3: second dpms-off failed"
sleep 1.4
[ -e "$NL_STATE/keys-dark" ] || fail "Case 3: keys-dark missing after re-invoking night-look on"
last_ev=$(tail -n 1 "$LOG")
[ "$last_ev" = "keys-dark" ] || fail "Case 3: expected final event keys-dark, got '$last_ev'"

pid2=$(cat "$NL_STATE/waiter.pid")
set_locked false
wait_pid_gone "$pid2" || fail "Case 3: second waiter did not exit on unlock"
echo "PASS: Case 3 (re-invoke night-look on while locked)"

# 4. systemd --user re-exec resilience (mock systemctl/journalctl always exit 1)
reset_case
printf '0.1\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 power_is_off || fail "Case 4: blank failed"
wait_for 20 has_waiter_pid || fail "Case 4: waiter.pid missing"
pid4=$(cat "$NL_STATE/waiter.pid")
sleep 2.2
kill -0 "$pid4" 2>/dev/null || fail "Case 4: waiter died despite noctalia reporting locked=true"
[ -e "$NL_STATE/keys-dark" ] || fail "Case 4: keys-dark removed prematurely"
set_locked false
wait_pid_gone "$pid4" || fail "Case 4: waiter did not exit on unlock"
echo "PASS: Case 4 (noctalia status lock detection without systemd)"

# 5. No Logitech PRO attached (gpro-led fails): no state marker, no 1 Hz spam
reset_case
touch "$MOCK_STATE/gpro_fail"
printf '0.1\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 power_is_off || fail "Case 5: blank failed"
sleep 2.4
[ ! -e "$NL_STATE/keys-dark" ] || fail "Case 5: keys-dark created even though gpro-led failed"
[ "$(count_event keys-dark)" -eq 1 ] || fail "Case 5: gpro-led called $(count_event keys-dark) times, expected 1"
echo "PASS: Case 5 (gpro-led failure does not spam loop)"

# 6. Delayed night-look off superseded by night-look on within 1 s
reset_case
printf '0.1\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 power_is_off || fail "Case 6: initial blank failed"
wait_for 20 has_waiter_pid || fail "Case 6: waiter.pid missing"

"$NIGHT_LOOK" off
sleep 0.2
set_power on
printf '1.5\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on

sleep 1.2
[ -e "$NL_STATE/keys-dark" ] || fail "Case 6: delayed off cleared keys-dark after superseded by night-look on"
last_ev=$(tail -n 1 "$LOG")
[ "$last_ev" = "keys-dark" ] || fail "Case 6: expected final event keys-dark, got '$last_ev'"

wait_for 30 power_is_off || fail "Case 6: slow dpms-off never completed"
pid6=$(cat "$NL_STATE/waiter.pid")
set_locked false
wait_pid_gone "$pid6" || fail "Case 6: waiter did not exit on unlock"
echo "PASS: Case 6 (delayed off superseded by night-look on)"

# 7. Transient 0-enabled-output disconnect while locked & dark never lights keyboard
reset_case
printf '0.1\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 waiter_saw_off || fail "Case 7: blank failed"
wait_for 20 has_waiter_pid || fail "Case 7: waiter.pid missing"
pid7=$(cat "$NL_STATE/waiter.pid")

cat > "$MOCK_STATE/outputs_override" <<'EOF'
eDP-1 "Tianma"
  Enabled: no
  Power: off
EOF
sleep 1.4
[ -e "$NL_STATE/keys-dark" ] || fail "Case 7: keys-dark removed during 0-enabled-output disconnect"
[ "$(count_event keys-back)" -eq 0 ] || fail "Case 7: keys-back ran during 0-enabled-output disconnect"

: > "$MOCK_STATE/outputs_override"
sleep 1.4
[ -e "$NL_STATE/keys-dark" ] || fail "Case 7: keys-dark removed when umbriel outputs returned empty"
[ "$(count_event keys-back)" -eq 0 ] || fail "Case 7: keys-back ran on empty umbriel outputs"

set_locked false
wait_pid_gone "$pid7" || fail "Case 7: waiter did not exit on unlock"
echo "PASS: Case 7 (0-enabled-output disconnect keeps keyboard dark)"

# 8. Hotplug/reconnect wake while locked & idle restores lights while lit, then re-blanks
reset_case
export NIGHT_LOOK_REBLANK_SECONDS=2
printf '0.1\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 waiter_saw_off || fail "Case 8: initial blank failed"
wait_for 20 has_waiter_pid || fail "Case 8: waiter.pid missing"
pid8=$(cat "$NL_STATE/waiter.pid")

# Simulate transient USB-C DP disconnect (0 enabled outputs)
cat > "$MOCK_STATE/outputs_override" <<'EOF'
eDP-1 "Tianma"
  Enabled: no
  Power: off
EOF
sleep 1.2
[ -e "$NL_STATE/keys-dark" ] || fail "Case 8: keys-dark cleared during disconnect"
[ "$(count_event keys-back)" -eq 0 ] || fail "Case 8: unexpected keys-back during disconnect"

# Outputs reconnect lit without keyboard input
set_power on
cat > "$MOCK_STATE/outputs_override" <<'EOF'
eDP-1 "Tianma"
  Enabled: yes
  Power: on
DP-1 "ASUS"
  Enabled: yes
  Power: on
EOF
wait_for 40 test ! -e "$NL_STATE/keys-dark" || fail "Case 8: keys not restored when reconnected screens stayed lit"
[ "$(count_event keys-back)" -eq 1 ] || fail "Case 8: expected 1 keys-back on lit reconnect, got $(count_event keys-back)"

wait_for 60 power_is_off || fail "Case 8: waiter did not re-blank lit outputs"
wait_for 40 test -e "$NL_STATE/keys-dark" || fail "Case 8: keys not re-darkened after re-blank"
[ "$(count_event dpms-off)" -eq 2 ] || fail "Case 8: expected 2 dpms-off calls, got $(count_event dpms-off)"
last_ev=$(tail -n 1 "$LOG")
[ "$last_ev" = "keys-dark" ] || fail "Case 8: expected final event keys-dark, got '$last_ev'"

set_locked false
wait_pid_gone "$pid8" || fail "Case 8: waiter did not exit on unlock"
echo "PASS: Case 8 (hotplug wake while locked re-blanks and re-darkens keys)"

# 9. Mixed outputs (one enabled output on, one enabled output off) treated as lit and re-blanked
reset_case
export NIGHT_LOOK_REBLANK_SECONDS=2
printf '0.1\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 waiter_saw_off || fail "Case 9: initial blank failed"
wait_for 20 has_waiter_pid || fail "Case 9: waiter.pid missing"
pid9=$(cat "$NL_STATE/waiter.pid")

set_power on
cat > "$MOCK_STATE/outputs_override" <<'EOF'
eDP-1 "Tianma"
  Enabled: yes
  Power: on
DP-1 "ASUS"
  Enabled: yes
  Power: off
EOF
wait_for 40 test ! -e "$NL_STATE/keys-dark" || fail "Case 9: mixed lit outputs did not restore keys"
wait_for 60 power_is_off || fail "Case 9: mixed lit outputs were not re-blanked"
wait_for 40 test -e "$NL_STATE/keys-dark" || fail "Case 9: keys not re-darkened after mixed-output re-blank"

set_locked false
wait_pid_gone "$pid9" || fail "Case 9: waiter did not exit on unlock"
echo "PASS: Case 9 (mixed enabled outputs treated as lit)"

# 10. Missed/stalled first re-blank retries cleanly without falsely darkening keys
reset_case
export NIGHT_LOOK_REBLANK_SECONDS=2
printf '0.1\n' > "$MOCK_STATE/dpms_delay"
"$NIGHT_LOOK" on
wait_for 30 waiter_saw_off || fail "Case 10: initial blank failed"
wait_for 20 has_waiter_pid || fail "Case 10: waiter.pid missing"
pid10=$(cat "$NL_STATE/waiter.pid")

touch "$MOCK_STATE/dpms_skip_once"
set_power on
wait_for 40 test ! -e "$NL_STATE/keys-dark" || fail "Case 10: keys not restored on wake"

# Wait for first (skipped) reblank attempt, verify screens remain lit and keys stay lit
wait_for 50 dpms_off_at_least 2 || fail "Case 10: first reblank attempt never fired"
[ ! -e "$MOCK_STATE/dpms_skip_once" ] || fail "Case 10: dpms_skip_once was not consumed"
[ ! -e "$NL_STATE/keys-dark" ] || fail "Case 10: keys falsely darkened even though screens stayed on"

# Second reblank attempt should succeed and turn screens & keys dark
wait_for 140 power_is_off || fail "Case 10: retry re-blank did not turn screens off"
wait_for 40 test -e "$NL_STATE/keys-dark" || fail "Case 10: keys not darkened after retry re-blank"
[ "$(count_event dpms-off)" -eq 3 ] || fail "Case 10: expected 3 dpms-off calls, got $(count_event dpms-off)"

set_locked false
wait_pid_gone "$pid10" || fail "Case 10: waiter did not exit on unlock"
echo "PASS: Case 10 (stalled re-blank retries cleanly)"

# 11. night-look idle: no-op when unlocked or locked+dark; re-blanks when locked+lit
reset_case
touch "$MOCK_STATE/always-on.conf"
export NIGHT_LOOK_DROPIN="$MOCK_STATE/always-on.conf"
export NIGHT_LOOK_REBLANK_SECONDS=120

# Unlocked + lit -> no-op
"$NIGHT_LOOK" idle
[ "$(count_event dpms-off)" -eq 0 ] || fail "Case 11: idle blanked an unlocked session"
[ "$(cat "$MOCK_STATE/locked")" = "false" ] || fail "Case 11: idle locked an unlocked session"

# Locked + already dark -> no-op (waiter.gen unchanged, no extra dpms-off)
"$NIGHT_LOOK" on
wait_for 30 waiter_saw_off || fail "Case 11: initial night-look on failed"
wait_for 20 has_waiter_pid || fail "Case 11: waiter.pid missing"
gen11=$(cat "$NL_STATE/waiter.gen")
dpms_before=$(count_event dpms-off)

"$NIGHT_LOOK" idle
[ "$(cat "$NL_STATE/waiter.gen")" = "$gen11" ] || fail "Case 11: idle restarted waiter while already dark"
[ "$(count_event dpms-off)" -eq "$dpms_before" ] || fail "Case 11: idle sent dpms-off while already dark"

# Locked + lit -> re-blanks via night-look on and darkens keys
set_power on
"$NIGHT_LOOK" idle
wait_for 30 power_is_off || fail "Case 11: idle failed to re-blank lit locked session"
wait_for 20 has_waiter_pid || fail "Case 11: new waiter.pid missing after idle"
[ -e "$NL_STATE/keys-dark" ] || fail "Case 11: keys-dark missing after idle re-blank"
[ "$(count_event dpms-off)" -eq $((dpms_before + 1)) ] || fail "Case 11: expected dpms-off on locked+lit idle"

pid11=$(cat "$NL_STATE/waiter.pid")
set_locked false
wait_pid_gone "$pid11" || fail "Case 11: waiter did not exit on unlock"
echo "PASS: Case 11 (night-look idle)"

echo "night-look: all 11 checks passed"
