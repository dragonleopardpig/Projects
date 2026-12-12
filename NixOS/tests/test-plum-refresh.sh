#!/usr/bin/env bash
# Test for scripts/plum-refresh.sh on a fake ~/Sync (run: bash test-plum-refresh.sh SCRIPT).
set -euo pipefail
script=$1
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
src=$t/home/thinky/Sync dst=$t/shared/plum work=$t/shared/plum-work
group=$(id -gn)
mkdir -p "$src/plum-blossom-act2/claude_58_parts" "$src/plum-blossom-act2/__pycache__" "$src/.stversions" "$dst" "$work"
# The Nix build sandbox refuses setgid bits: check them only where they work.
if mkdir "$t/probe" && chmod g+s "$t/probe" 2>/dev/null; then setgid=1; else
  setgid=; export PLUM_NO_SETGID=1; echo "no setgid here (Nix sandbox): setgid checks skipped"
fi
chmod "${setgid:+2}770" "$dst" "$work"
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { PLUM_SRC=$src PLUM_DST=$dst PLUM_WORK=$work PLUM_GROUP=$group PLUM_FROM_HOME=/home/thinky bash "$script"; }

# What CRUCIAL-SSD's scripts look like (lines taken from the real ones).
cat > "$src/plum-blossom-act2/claude_build_63.py" <<'EOF'
SYNC = Path("/home/thinky/Sync")
WORK = Path.home() / ".local/state/plum-work/s60"
BASE = Path("/home/thinky/Sync/plum-blossom-act2")
EOF
cat > "$src/plum-blossom-act2/enhance_flow_act2.py" <<'EOF'
LIVEPORTRAIT_ROOT = Path("/home/thinky/Projects/LivePortrait")
MODELS_DIR = Path("/home/thinky/Projects/trident-video/offline_tests/models")
  LD_LIBRARY_PATH=/run/opengl-driver/lib ~/Projects/LivePortrait/.venv/bin/python enhance_grove_60.py
EOF
cat > "$src/plum-blossom-act2/claude_58_parts/turn.py" <<'EOF'
V = "/home/thinky/Sync/Tourists_preparing_meals_in_mountain-57-continuous-cut.mp4"
RIFE_DIR = "/tmp/claude-1000/s/550155895280/scratchpad/dl_rife/rife-ncnn-vulkan-20221029-ubuntu/rife-v4.6"
EOF
printf '  (raw clip ~/Sync/x-raw.mp4)\nimport x from "/home/thinky/.local/share/google-flow-mcp/x.mjs";\n' > "$src/plum-blossom-act2/runner.mjs"
printf 'prompt about /home/thinky/Sync stays as written\n' > "$src/plum-blossom-act2/notes.txt"
printf 'compiled /home/thinky/Sync\n' > "$src/plum-blossom-act2/__pycache__/x.cpython-312.pyc"
printf 'cut\n' > "$src/Tourists-63-continuous-cut.mp4"
touch "$src/.stfolder" "$src/.stignore" "$src/.stversions/old.mp4" "$src/.syncthing.part.tmp"
printf 'made on M90aPro\n' > "$dst/only-here.txt"

out=$(run); echo "$out"
s=$dst/plum-blossom-act2
for f in Tourists-63-continuous-cut.mp4 plum-blossom-act2/claude_build_63.py plum-blossom-act2/claude_58_parts/turn.py plum-blossom-act2/notes.txt; do
  [ -f "$dst/$f" ] || fail "not copied: $f"
done
for f in .stfolder .stignore .stversions .syncthing.part.tmp; do
  [ ! -e "$dst/$f" ] || fail "Syncthing file copied: $f"
done
[ -f "$dst/only-here.txt" ] || fail "a file only in the shared folder was deleted"

grep -qx "SYNC = Path(\"$dst\")" "$s/claude_build_63.py" || fail "SYNC not rewritten: $(cat "$s/claude_build_63.py")"
grep -qx "WORK = Path(\"$work/s60\")" "$s/claude_build_63.py" || fail "WORK not rewritten"
grep -qx "BASE = Path(\"$dst/plum-blossom-act2\")" "$s/claude_build_63.py" || fail "BASE not rewritten"
grep -qx "V = \"$dst/Tourists_preparing_meals_in_mountain-57-continuous-cut.mp4\"" "$s/claude_58_parts/turn.py" || fail "cut path not rewritten"
grep -qx "RIFE_DIR = \"$work/dl_rife/rife-ncnn-vulkan-20221029-ubuntu/rife-v4.6\"" "$s/claude_58_parts/turn.py" || fail "scratchpad not rewritten"
grep -q "(raw clip $dst/x-raw.mp4)" "$s/runner.mjs" || fail "~/Sync in .mjs not rewritten"
grep -q '/home/thinky/.local/share/google-flow-mcp' "$s/runner.mjs" || fail "per-user Flow install path must stay"
grep -q '/home/thinky/Sync stays' "$s/notes.txt" || fail "non-script file rewritten"
grep -q 'compiled /home/thinky/Sync' "$s/__pycache__/x.cpython-312.pyc" || fail "__pycache__ rewritten"
grep -qx "LIVEPORTRAIT_ROOT = Path(\"$work/LivePortrait\")" "$s/enhance_flow_act2.py" || fail "LivePortrait not rewritten"
grep -qx "MODELS_DIR = Path(\"$work/models\")" "$s/enhance_flow_act2.py" || fail "trident-video models not rewritten"
grep -q "$work/LivePortrait/.venv/bin/python enhance_grove_60.py" "$s/enhance_flow_act2.py" || fail "~/Projects/LivePortrait not rewritten"
echo "$out" | grep -q "4 script(s) pointed" || fail "expected 4 rewritten scripts"

# Shared-group permissions.
[ -z "$(find "$dst" "$work" ! -group "$group")" ] || fail "items outside group $group"
[ -z "$(find "$dst" ! -type l \( ! -perm -g=rw -o -perm /o=rwx \))" ] || fail "items not group rw / still open to others"
[ -z "$setgid" ] || [ -z "$(find "$dst" -type d ! -perm -g=s)" ] || fail "folders without setgid"

# Again: nothing to copy, nothing to rewrite, nothing changed.
before=$(cd "$dst" && find . -type f -exec md5sum {} + | sort)
out=$(run); echo "$out"
echo "$out" | grep -q "0 item(s) copied" || fail "second run copied again"
echo "$out" | grep -q "0 script(s) pointed" || fail "second run rewrote again"
[ "$before" = "$(cd "$dst" && find . -type f -exec md5sum {} + | sort)" ] || fail "second run changed files"

# A newer script in ~/Sync replaces the copy and is rewritten again.
sleep 1
printf 'SYNC = Path("/home/thinky/Sync")  # v2\n' > "$src/plum-blossom-act2/claude_build_63.py"
out=$(run); echo "$out"
grep -qx "SYNC = Path(\"$dst\")  # v2" "$s/claude_build_63.py" || fail "updated script not copied and rewritten"

# Refuses to run without the group in the session.
if PLUM_SRC=$src PLUM_DST=$dst PLUM_WORK=$work PLUM_GROUP=no-such-group-x bash "$script" 2>/dev/null; then
  fail "ran without the shared group"
fi
echo "plum-refresh: all checks passed"
