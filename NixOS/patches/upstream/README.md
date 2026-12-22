# Upstream submission split patches

This folder holds split, single-topic patches prepared for upstream PRs.
It is used to open and maintain those PRs. Two of the files here, `0004` and `0008`, are also applied to the build directly by `../../flake.nix`; `0005`–`0007` are reference only, and the MEGAsync patches that the build applies live one directory up.

## ProtonVPN — `proton-vpn-gtk-app`

PRs 1–3 in the original plan have effectively landed upstream in
`proton-vpn` v4.15.x / v4.16.1, so their split files were deleted.

Still tracked:

- `0004-reregister-tray-item-when-host-restarts.patch`
  - Watches `org.kde.StatusNotifierWatcher` owner changes and
    re-registers the SNI item when the tray host comes back. Recovers
    the ProtonVPN tray icon after the bar reloads.
  - PR: <https://github.com/ProtonVPN/proton-vpn-gtk-app/pull/157>
- `0008-dbusmenu-children-as-variants.patch`
  - Spec-conformant DBusMenu children (`av` of variants), separator
    dict cleanup (no `label`/`enabled` for separators), and full SNI
    property table via shared helper. Without this, strict DBusMenu
    readers crash on the first menu read.
  - PR: <https://github.com/ProtonVPN/proton-vpn-gtk-app/pull/152>
    (rebased on `stable` at v4.16.1 to clear merge conflicts).

## MEGAsync — `meganz/MEGAsync`

Split patches and their PRs:

- `0005-wayland-tray-and-popup-behavior.patch`
  PR: <https://github.com/meganz/MEGAsync/pull/1124>
- `0006-wayland-dialog-surfacing-and-layout.patch`
  PR: <https://github.com/meganz/MEGAsync/pull/1125>
- `0007-sync-header-label-contrast.patch`
  PR: <https://github.com/meganz/MEGAsync/pull/1126>

The combined patches that are actually applied during build live in
`../megasync-hyprland.patch` and `../megasync-sync-header-labels.patch`.

## Workflow

To rebase a split patch on top of current upstream:

```bash
cd <clone of proton-vpn-gtk-app or MEGAsync>
git fetch origin
git checkout main         # or master
git pull --ff-only

git checkout -b fix/<topic>
git apply ~/Projects/NixOS/patches/upstream/<file>.patch
# fix any rejects manually, then
git commit -a -m "fix: <topic>"
```

If `git apply` fails, the upstream code drifted. Re-apply the logical
change manually instead of forcing the old patch.

Validation:

```bash
python3 -m py_compile \
  proton/vpn/app/gtk/widgets/main/tray_icon.py \
  proton/vpn/app/gtk/widgets/main/tray_indicator.py
```

Behavioral check (ProtonVPN): start `protonvpn-app`, reload the tray
host (the bar), confirm the tray item reappears
without restarting the app.
