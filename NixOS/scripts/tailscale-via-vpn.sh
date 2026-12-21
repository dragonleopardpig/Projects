#!/usr/bin/env bash
# Send Tailscale's own traffic through a VPN (modules/remote-access.nix,
# custom.remoteAccess.viaVpnInterface).
#
# tailscaled marks its packets with fwmark 0x80000 and adds ip rules (priority
# 5210-5270) that route them by the main table, around any other VPN.  Two
# rules ahead of those keep the local networks direct and send everything else
# into the VPN's routing table.  With the VPN down that table is empty, so
# Tailscale's own rules apply again and it connects directly.
#
# Usage: tailscale-via-vpn <vpn-interface> [sync|remove]
set -o errexit -o nounset -o pipefail

iface=${1:?usage: tailscale-via-vpn <vpn-interface> [sync|remove]}
action=${2:-sync}
mark=0x80000/0xff0000
lan_pref=5190
vpn_pref=5191
changed=

for family in -4 -6; do
  # The table holding the VPN's default route (its number differs per VPN server).
  table=
  if [ "$action" = sync ]; then
    table=$(ip "$family" route show table all dev "$iface" 2>/dev/null |
      awk '$1 == "default" { for (i = 2; i < NF; i++) if ($i == "table") { print $(i + 1); exit } }') || true
  fi

  rules=$(ip "$family" rule show)
  have=$(awk -v lan="$lan_pref:" -v vpn="$vpn_pref:" '
    $1 == lan || $1 == vpn { for (i = 2; i < NF; i++) if ($i == "lookup") printf "%s%s ", $1, $(i + 1) }
  ' <<<"$rules")
  want=
  if [ -n "$table" ]; then
    want="$lan_pref:main $vpn_pref:$table "
  fi
  [ "$have" != "$want" ] || continue

  for pref in "$lan_pref" "$vpn_pref"; do
    while ip "$family" rule del pref "$pref" 2>/dev/null; do :; done
  done
  if [ -n "$table" ]; then
    ip "$family" rule add pref "$lan_pref" fwmark "$mark" lookup main suppress_prefixlength 0
    ip "$family" rule add pref "$vpn_pref" fwmark "$mark" lookup "$table"
    echo "IPv${family#-}: Tailscale goes through $iface (table $table)"
  else
    echo "IPv${family#-}: Tailscale connects directly"
  fi
  changed=1
done

# Open connections still carry the old source address: make tailscaled reconnect.
if [ -n "$changed" ]; then
  tailscale debug rebind >/dev/null 2>&1 || true
fi
