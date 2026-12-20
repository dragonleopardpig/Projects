# Wipe the guest account's files (modules/guest.nix).  Run as root by
# guest-home-reset.service: "start" at each guest login, "stop" after logout.
#   usage: guest-reset.sh start|stop HOME USER GROUP [SCRATCH]
# start: HOME emptied (recreated 0700 USER:GROUP).
# stop:  the same, plus USER's files in GUEST_RESET_TMPDIRS (default /tmp,
#        /var/tmp, /dev/shm) and SCRATCH emptied, then recreated by tmpfiles.
set -euo pipefail

if [ $# -lt 4 ]; then
  echo "usage: guest-reset.sh start|stop HOME USER GROUP [SCRATCH]" >&2
  exit 2
fi
action=$1 home=$2 user=$3 group=$4 scratch=${5:-}
read -r -a tmpdirs <<< "${GUEST_RESET_TMPDIRS:-/tmp /var/tmp /dev/shm}"

wipe_home() {
  # A mount left under the home (a dead FUSE mount) would stop the wipe.
  # awk, not grep: no mount under the home is the normal case, not an error.
  # Reverse order: a mount inside another one comes off first.
  findmnt -rn -o TARGET | awk -v p="$home/" 'index($0, p) == 1' | LC_ALL=C sort -r |
    while read -r m; do
      umount -l "$m" || true
    done
  rm -rf --one-file-system "$home"
  install -d -m 0700 -o "$user" -g "$group" "$home"
}

case $action in
  start)
    wipe_home
    ;;
  stop)
    wipe_home
    for d in "${tmpdirs[@]}"; do
      [ -d "$d" ] || continue
      find "$d" -xdev -mindepth 1 -user "$user" -delete 2>/dev/null || true
    done
    if [ -n "$scratch" ]; then
      rm -rf --one-file-system "$scratch"
      systemd-tmpfiles --create --prefix="$scratch"
    fi
    ;;
  *)
    echo "guest-reset.sh: unknown action '$action'" >&2
    exit 2
    ;;
esac
