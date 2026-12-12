#!/usr/bin/env bash
# plum-refresh (M90aPro): bring the Plum Blossom files from thinky's ~/Sync into
# /home/shared/plum, where chx works too, and point the copied plum-blossom-act2
# scripts at the shared folders (USER 2026-12-12).
#
#   plum-refresh        run as thinky (only thinky can read ~/Sync)
#
# One way and additive: copies what is new or newer in ~/Sync (reflinks, so no
# extra disk space on btrfs), never deletes, never copies back.  Syncthing's
# own files (.stfolder, .stignore, .stversions, temp files) stay out.
#
# The scripts were written on CRUCIAL-SSD and name thinky's paths.  In the copy:
#   /home/thinky/Sync, ~/Sync                 -> /home/shared/plum
#   ~/.local/state/plum-work, and CRUCIAL-SSD's
#   /tmp/claude-*/s/*/scratchpad (models, frames) -> /home/shared/plum-work
#   ~/Projects/LivePortrait (face detector + venv) -> /home/shared/plum-work/LivePortrait
#   ~/Projects/trident-video/offline_tests/models  -> /home/shared/plum-work/models
#     (Real-ESRGAN x4plus and CodeFormer: public weights, installed once here)
# Only *.py, *.mjs and *.sh files are rewritten; running it again is safe.
#
# Env (for tests): PLUM_SRC PLUM_DST PLUM_WORK PLUM_GROUP PLUM_FROM_HOME,
# PLUM_NO_SETGID=1 (the Nix build sandbox refuses setgid bits)
set -euo pipefail

src=${PLUM_SRC:-$HOME/Sync}
dst=${PLUM_DST:-/home/shared/plum}
work=${PLUM_WORK:-/home/shared/plum-work}
group=${PLUM_GROUP:-shared}
from_home=${PLUM_FROM_HOME:-/home/thinky}
me=$(id -un)

fail() { echo "plum-refresh: $*" >&2; exit 1; }
[ -d "$src" ] || fail "no $src (run it as thinky)"
# Without the group in this session, chmod here would clear the folders'
# setgid bit and new files would stop landing in the shared group.
id -nG | tr ' ' '\n' | grep -qx "$group" || fail "this session is not in group $group yet: log out and in (or reboot)"
for d in "$dst" "$work"; do
  [ -d "$d" ] && [ -w "$d" ] || fail "$d is missing or not writable"
done

# 1. Copy what is new or newer.
copied=0
shopt -s nullglob dotglob
for entry in "$src"/*; do
  case $(basename "$entry") in .st* | .syncthing.* | '~syncthing~'*) continue ;; esac
  out=$(cp -ruv --reflink=auto "$entry" "$dst"/)
  n=$(grep -c ' -> ' <<<"$out" || true)
  copied=$((copied + n))
done
shopt -u dotglob
find "$dst" -user "$me" \( -name '.syncthing.*.tmp' -o -name '~syncthing~*.tmp' \) -delete

# 2. Point the scripts at the shared folders.
rewrote=0
scripts=$dst/plum-blossom-act2
if [ -d "$scripts" ]; then
  pattern="${from_home}/Projects/LivePortrait|~/Projects/LivePortrait|${from_home}/Projects/trident-video/offline_tests/models|${from_home}/Sync|~/Sync|Path\.home\(\) / \"\.local/state/plum-work|${from_home}/\.local/state/plum-work|~/\.local/state/plum-work|/tmp/claude-[0-9]+/s/[0-9]+/scratchpad"
  sed_args=(
    -e "s#/tmp/claude-[0-9]*/s/[0-9]*/scratchpad#${work}#g"
    -e "s#${from_home}/Projects/LivePortrait#${work}/LivePortrait#g"
    -e "s#~/Projects/LivePortrait#${work}/LivePortrait#g"
    -e "s#${from_home}/Projects/trident-video/offline_tests/models#${work}/models#g"
    -e "s#${from_home}/Sync#${dst}#g"
    -e "s#~/Sync#${dst}#g"
    -e "s#Path\.home() / \"\.local/state/plum-work\([^\"]*\)\"#Path(\"${work}\1\")#g"
    -e "s#${from_home}/\.local/state/plum-work#${work}#g"
    -e "s#~/\.local/state/plum-work#${work}#g"
  )
  while IFS= read -r -d '' f; do
    sed -i "${sed_args[@]}" "$f"
    echo "rewrote ${f#"$dst"/}"
    rewrote=$((rewrote + 1))
  done < <(find "$scripts" -path '*/__pycache__' -prune -o -type f -user "$me" \
             \( -name '*.py' -o -name '*.mjs' -o -name '*.sh' \) -print0 \
           | xargs -0 -r grep -lZE "$pattern" || true)
fi

# 3. Group read/write for everything of ours, nothing for others; setgid dirs.
for d in "$dst" "$work"; do
  find "$d" -user "$me" ! -group "$group" -exec chgrp -h "$group" {} +
  find "$d" -user "$me" ! -type l \( ! -perm -g=rw -o \( -type d ! -perm -g=x \) -o -perm /o=rwx \) \
    -exec chmod g+rwX,o-rwx {} +
  [ -n "${PLUM_NO_SETGID:-}" ] || find "$d" -user "$me" -type d ! -perm -g=s -exec chmod g+s {} +
done

echo "plum-refresh: $copied item(s) copied from $src, $rewrote script(s) pointed at $dst and $work"
