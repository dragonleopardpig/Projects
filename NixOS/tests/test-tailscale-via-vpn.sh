#!/usr/bin/env bash
# scripts/tailscale-via-vpn.sh against the real kernel routing code, in a
# throwaway network namespace: dummy interfaces stand in for Wi-Fi and the VPN.
# Usage: test-tailscale-via-vpn.sh <script>
set -euo pipefail

if [ "${IN_NETNS:-}" != 1 ]; then
  exec unshare -Urn env IN_NETNS=1 bash "$0" "$@"
fi

script=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
rebinds="$work/rebinds"
: >"$rebinds"
printf '#!%s\necho "$*" >>%q\n' "$(command -v bash)" "$rebinds" >"$work/tailscale"
chmod +x "$work/tailscale"
export PATH="$work:$PATH"

fail() {
  echo "FAIL: $*" >&2
  ip rule show >&2
  ip -6 rule show >&2
  exit 1
}
sync_rules() { bash "$script" vpn0 "${1:-sync}" >"$work/out"; }
rebind_count() { wc -l <"$rebinds"; }
# via <interface> <ip route get arguments...>
via() {
  local want=$1 got
  shift
  got=$(ip route get "$@" 2>&1) || fail "no route: $*: $got"
  grep -q "dev $want " <<<"$got " || fail "$* should leave by $want, got: $got"
}
ours() { { ip "$1" rule show | grep -E '^519[01]:'; } || true; }

mark=0x80000
wan4=203.0.113.9
wan6=2001:db8:ffff::9

# Wi-Fi: the LAN and the default route, as NetworkManager leaves them in main.
ip link set lo up
ip link add wifi0 type dummy
ip link set wifi0 up
ip addr add 192.168.3.84/24 dev wifi0
ip route add default via 192.168.3.1 dev wifi0
ip -6 addr add 2001:db8:1::84/64 dev wifi0 nodad
ip -6 route add default dev wifi0

# Tailscale's own rules.
for f in -4 -6; do
  ip "$f" rule add pref 5210 fwmark "$mark/0xff0000" lookup main
  ip "$f" rule add pref 5230 fwmark "$mark/0xff0000" lookup default
  ip "$f" rule add pref 5250 fwmark "$mark/0xff0000" unreachable
done

vpn_up() { # <table>
  ip link add vpn0 type dummy
  ip link set vpn0 up
  ip addr add 10.2.0.2/32 dev vpn0
  ip -6 addr add 2001:db8:2::2/128 dev vpn0 nodad
  ip route add default dev vpn0 table "$1"
  ip -6 route add default dev vpn0 table "$1"
}

# VPN absent: nothing added, nothing to reconnect.
sync_rules
[ -z "$(ours -4)$(ours -6)" ] || fail "rules added without a VPN"
[ "$(rebind_count)" = 0 ] || fail "rebind without a change"
via wifi0 "$wan4" mark "$mark"

# VPN up: marked traffic takes the tunnel, the LAN stays direct.
vpn_up 1234
via wifi0 "$wan4" mark "$mark"
sync_rules
via vpn0 "$wan4" mark "$mark"
via vpn0 "$wan6" mark "$mark"
via wifi0 192.168.3.7 mark "$mark"
via wifi0 "$wan4"
[ "$(rebind_count)" = 1 ] || fail "expected one rebind after adding the rules"

# A second run changes nothing.
sync_rules
[ "$(ours -4 | wc -l)" = 2 ] && [ "$(ours -6 | wc -l)" = 2 ] || fail "duplicate or missing rules"
[ "$(rebind_count)" = 1 ] || fail "rebind although nothing changed"

# VPN gone and the script not run: stale rules still fall back to direct.
ip link del vpn0
via wifi0 "$wan4" mark "$mark"
via wifi0 "$wan6" mark "$mark"

# Another VPN server means another table.
vpn_up 5678
sync_rules
ours -4 | grep -q 'lookup 5678' || fail "did not follow the new table"
[ "$(ours -4 | wc -l)" = 2 ] || fail "old rules left behind"
via vpn0 "$wan4" mark "$mark"

# VPN down, script run: rules removed.
ip link del vpn0
sync_rules
[ -z "$(ours -4)$(ours -6)" ] || fail "rules left after the VPN went down"
via wifi0 "$wan4" mark "$mark"

# `remove` (unit stop) while the VPN is up.
vpn_up 1234
sync_rules
sync_rules remove
[ -z "$(ours -4)$(ours -6)" ] || fail "remove left rules"
via wifi0 "$wan4" mark "$mark"

echo "tailscale-via-vpn: all checks passed"
