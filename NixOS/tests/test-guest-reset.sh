# Tests modules/guest-reset.sh (the guest wipe) without root: findmnt, umount
# and systemd-tmpfiles are stubs, and the home is a folder under a temp root.
#   usage: bash test-guest-reset.sh path/to/guest-reset.sh
set -euo pipefail

script=$1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
me=$(id -un)
mygroup=$(id -gn)
failures=0

fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
pass() { echo "ok: $*"; }

# Stubs: findmnt prints $FAKE_MOUNTS; umount and systemd-tmpfiles log calls.
# The shebang is this bash's own path: the Nix sandbox has no /usr/bin/env.
mkdir -p "$work/bin"
stub() { { echo "#!$BASH"; cat; } > "$work/bin/$1"; }
stub findmnt <<'EOF'
[ -n "${FAKE_MOUNTS:-}" ] && printf '%s\n' $FAKE_MOUNTS
exit 0
EOF
stub umount <<'EOF'
echo "$*" >> "$STUB_LOG/umount"
EOF
stub systemd-tmpfiles <<'EOF'
echo "$*" >> "$STUB_LOG/tmpfiles"
for a in "$@"; do
  case $a in --prefix=*) mkdir -p "${a#--prefix=}" ;; esac
done
EOF
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"

fresh() {  # a new temp root with a home full of files
  root=$work/root.$1
  home=$root/home/guest
  export STUB_LOG=$root/log
  mkdir -p "$home/.config/app" "$home/Documents" "$STUB_LOG" "$root/keep"
  echo data > "$home/Documents/a.txt"
  echo dot > "$home/.hidden"
  echo cfg > "$home/.config/app/x.conf"
  echo precious > "$root/keep/outside.txt"
  ln -s "$root/keep" "$home/link-to-outside"
  ln -s "$root/keep/outside.txt" "$home/.config/link-file"
  chmod 0755 "$home"
}

check_empty_home() {  # $1 = case name
  if [ ! -d "$home" ]; then fail "$1: home missing"; return; fi
  if [ -n "$(ls -A "$home")" ]; then fail "$1: home not empty: $(ls -A "$home")"; fi
  mode=$(stat -c %a "$home")
  [ "$mode" = 700 ] || fail "$1: home mode $mode, want 700"
  owner=$(stat -c %U "$home")
  [ "$owner" = "$me" ] || fail "$1: home owner $owner, want $me"
}

# 1. No mount under the home: the normal case (it failed under pipefail once).
fresh nomount
unset FAKE_MOUNTS
if bash "$script" start "$home" "$me" "$mygroup"; then
  pass "start with no mounts exits 0"
else
  fail "start with no mounts exited $?"
fi
check_empty_home nomount
[ -f "$root/keep/outside.txt" ] || fail "nomount: symlink target outside the home was deleted"
[ ! -e "$STUB_LOG/umount" ] || fail "nomount: umount called: $(cat "$STUB_LOG/umount")"

# 2. A home that is not there yet is created.
fresh missing
rm -rf "$home"
bash "$script" start "$home" "$me" "$mygroup" || fail "missing home: exit $?"
check_empty_home missing

# 3. Only mounts under the home are unmounted, deepest first; a sibling that
#    shares the prefix (/home/guest2) and the home itself are left alone.
fresh mounts
export FAKE_MOUNTS="/ /home $root/home/guest2/m $home $home/.gvfs $home/.cache/doc/by-app /run/user/1900"
bash "$script" start "$home" "$me" "$mygroup" || fail "mounts: exit $?"
want="-l $home/.gvfs
-l $home/.cache/doc/by-app"
got=$(cat "$STUB_LOG/umount" 2>/dev/null || true)
[ "$got" = "$want" ] || fail "mounts: umount calls were [$got], want [$want]"
unset FAKE_MOUNTS
check_empty_home mounts

# 4. stop: also the user's files in the temp dirs (not the dirs themselves),
#    and the scratch folder, which systemd-tmpfiles makes again.
fresh stop
t1=$root/tmp t2=$root/var/tmp
mkdir -p "$t1/sub" "$t2" "$root/dev-scratch/guest/cargo-home"
echo x > "$t1/file"; echo y > "$t1/sub/deep"; echo z > "$t2/.hidden"
ln -s /nonexistent "$t1/dangling"
echo build > "$root/dev-scratch/guest/cargo-home/crate"
GUEST_RESET_TMPDIRS="$t1 $t2 $root/no-such-dir" \
  bash "$script" stop "$home" "$me" "$mygroup" "$root/dev-scratch/guest" \
  || fail "stop: exit $?"
check_empty_home stop
[ -d "$t1" ] && [ -d "$t2" ] || fail "stop: a temp dir itself was deleted"
left=$(find "$t1" "$t2" -mindepth 1)
[ -z "$left" ] || fail "stop: temp dirs not emptied: $left"
[ -d "$root/dev-scratch/guest" ] || fail "stop: scratch not recreated"
[ -z "$(ls -A "$root/dev-scratch/guest")" ] || fail "stop: scratch not emptied"
got=$(cat "$STUB_LOG/tmpfiles" 2>/dev/null || true)
[ "$got" = "--create --prefix=$root/dev-scratch/guest" ] \
  || fail "stop: systemd-tmpfiles called with [$got]"
[ -f "$root/keep/outside.txt" ] || fail "stop: symlink target outside the home was deleted"

# 5. stop without a scratch folder (cleanDevArtifacts off) skips tmpfiles.
fresh noscratch
GUEST_RESET_TMPDIRS="$root/none" bash "$script" stop "$home" "$me" "$mygroup" \
  || fail "stop without scratch: exit $?"
check_empty_home noscratch
[ ! -e "$STUB_LOG/tmpfiles" ] || fail "noscratch: systemd-tmpfiles called"

# 6. Bad calls exit 2 and touch nothing.
fresh bad
set +e
bash "$script" start "$home" "$me" 2>/dev/null; rc1=$?
bash "$script" wipe "$home" "$me" "$mygroup" 2>/dev/null; rc2=$?
set -e
[ "$rc1" = 2 ] || fail "missing argument: exit $rc1, want 2"
[ "$rc2" = 2 ] || fail "unknown action: exit $rc2, want 2"
[ -f "$home/Documents/a.txt" ] || fail "bad calls: the home was touched"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all guest-reset tests passed"
