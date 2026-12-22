# Local package patches

This directory contains the local source patches. Most are applied by `patchOverlay` (part of `localOverlay`) in `../flake.nix`; a few are applied by modules (`../modules/winapps.nix`, `../modules/scramble-sync-home.nix`). Each entry says where.

## After a nixpkgs update

A patch that no longer fits stops the build before anything is installed
(`Hunk #n FAILED`). Until it is redone, `localOverlay` can take that package
from `legacyPatched`: the previous nixpkgs (`nixpkgs-legacy`) with these same
patches, i.e. exactly the build the system ran before. To redo a stack of
patches (as for sioyek in 2026-11):

1. Check out nixpkgs' *old* source revision in a git worktree, apply the
   patches in order with `patch -p1`, and commit each one.
2. `git rebase --onto <new rev> <old rev>`: git merges what it can; only the
   real conflicts are left to resolve.
3. Regenerate each patch from its rebased commit (`git diff <c>^ <c>`) and check
   that the whole set applies to the new source with `patch -p1 -F0`.

## Active patches

### `swappy-multi-mime-clipboard.patch`

Makes `swappy` offer the screenshot in multiple image MIME types via the GTK
clipboard (PNG, BMP, TIFF, JPEG) from swappy's focused window so that other apps
(like Windows FreeRDP and Linux image editors) can paste it without conversion,
and hands off to `wl-copy` (as PNG) on exit.

Upstream PR: <https://github.com/jtheoof/swappy/pull/221>.

### `swappy-save-as-dialog.patch`

Adds a `Save As...` toolbar button and `Ctrl+Shift+S` keybind to `swappy`.
Opens a `GtkFileChooserNative` pre-filled with the configured `save_dir` and
`save_filename_format` (strftime-expanded), so the default action matches the
existing quick-save while still allowing rename/relocate.

Sourced from the `save-as` branch of the local fork
(`git@github.com:dragonleopardpig/swappy.git`), commit `22e39a6`.

### `freerdp-cliprdr-png-target.patch`

Fixes two FreeRDP clipboard redirection bugs:
1. Matches `format->atom` against the X11 clipboard owner's advertised `TARGETS`
   so FreeRDP selects `image/png` instead of hardcoding `image/bmp` when Windows
   requests `CF_DIB`.
2. (Dropped in 2026-11: FreeRDP 3.33 synthesizes `CF_DIB` through
   `clipboard_synthesize_cf_dib()`, which reports the size without the 14-byte
   `BITMAPFILEHEADER` itself, so Windows Paint no longer sees a mismatch.)

### `filen-desktop-edit.py`

Not a diff: Filen ships compiled JavaScript, edited in `postFixup`. It turns off
Filen's local crash reporter (a crash once made systemd-coredump stream tens of
GB to disk) and makes tray mode hide the window on Linux: on close, on minimize,
from the window buttons, and from a new "Hide" tray entry. Since 3.0.53 the app
is packed in `resources/app.asar`; the override unpacks it once into
`resources/app` (Electron runs a folder the same way) and edits it there. Each
anchor must match exactly once, or the build stops.

### `nwg-drawer-click-outside-to-close.patch`

Makes a plain left-click on the empty background of `nwg-drawer` dismiss the
drawer (macOS Launchpad style). Upstream only closes on right-click or
`Escape`. A `button-press-event` handler on `resultWindow` arms the gesture
and reuses the existing `beenScrolled` flag, so a touch drag-to-scroll that
ends over empty space does not dismiss the drawer. Clicks on an app icon are
consumed by the icon's own handler and never reach this path.

Local feature patch (no upstream PR yet). Patches only `main.go`, so the
`buildGoModule` `vendorHash` is unaffected.

### `megasync-hyprland.patch` and `megasync-sync-header-labels.patch`

Make MEGAsync usable on Hyprland/Wayland and improve sync/backup table
contrast. Built on top of a local fork of MEGAsync (see the `megasync`
override in `../flake.nix`).

Upstream PRs:

- <https://github.com/meganz/MEGAsync/pull/1124>
- <https://github.com/meganz/MEGAsync/pull/1125>
- <https://github.com/meganz/MEGAsync/pull/1126>

### `upstream/0004-reregister-tray-item-when-host-restarts.patch`

Re-register the StatusNotifierItem when the tray host restarts. Without
this, the ProtonVPN tray icon disappears whenever the bar reloads and
never comes back. Applied to `proton-vpn` via the `localOverlay` in
`../flake.nix`.

Upstream PR: <https://github.com/ProtonVPN/proton-vpn-gtk-app/pull/157>.
Drop the override and this patch as soon as the PR lands and the new `proton-vpn` reaches nixpkgs.

### `upstream/0008-dbusmenu-children-as-variants.patch`

Full diff of upstream PR #152
(<https://github.com/ProtonVPN/proton-vpn-gtk-app/pull/152>), rebased
on `stable` at proton-vpn v4.16.1. Three correctness fixes in
`tray_icon.py`:

1. **DBusMenu children become spec-conformant `av`.** `GetLayout`
   previously returned children as `a(ia{sv}av)` (array of structs),
   which permissive hosts (KDE, waybar) accept silently but strict
   readers reject with a GVariant assertion, segfaulting the host on
   the first menu read.
2. **Separator entries no longer carry `label`/`enabled` keys.** Some
   hosts draw separators with a thicker style when those fields are
   present in the dict — this is also why the tray menu used to show
   fat dividers between Connect / Show / Quit.
3. **Full SNI property table via shared `_get_sni_properties`.** `Get`
   and `GetAll` now return the standard SNI properties (`IconPixmap`,
   `OverlayIconName`, `ToolTip`, `WindowId`, …) with correct types,
   instead of returning `None`/raw strings for unknown probes.

Drop this patch + the proton-vpn override once #152 lands and the
new package reaches nixpkgs.

The other ProtonVPN fixes that used to live in this directory
(`protonvpn-systray.patch` and split patches `0001`–`0003`) have landed
upstream in `proton-vpn` v4.15.x / v4.16.1 and were deleted:

- SNI/DBusMenu typing fixes in `tray_icon.py` (`dbus.Int32`,
  `Dictionary("sv")`, `Array("(ia{sv}av)")`, `dbus.String("")`).
- Tray host detection via `NameHasOwner` on
  `org.kde.StatusNotifierWatcher` (commits `0f351813`, `7feca9d5`,
  `bf654667`).
- Menu state aligned with window visibility (commit `0d6aa810`,
  follow-up `2151ab40 [VPNLINUX-1638]`).

### `btop-reload-shown-boxes.patch`

Makes btop's config reload (SIGUSR2 or `Ctrl+R`) update the list of drawn boxes, not only the layout, so a box toggled since startup is redrawn after a theme change. Applied to `btop` in `../flake.nix` (`btop-cuda` builds from it); the flake check `btop-reload` runs `../tests/test-btop-reload.sh`.

### `jkqtplotter-tex-metrics.patch`

TeX-like metrics in JKQTMathText: rule thickness, curly-brace width, operator spacing and `aligned` column pairs. Applied to `jkqtplotter` in `../flake.nix`; the patched library renders math in Sioyek.

### `undetected-chromedriver-use-system-driver.patch`

Makes the `undetected-chromedriver` Python package use the Nix `chromedriver` instead of downloading one at runtime. Applied through `pythonPackagesExtensions` in `../flake.nix`, which fills in the `@NIX_CHROMEDRIVER@` placeholder.

### `scramble-desktop-tray.patch`

Adds a tray icon, hide-to-tray, a single-instance lock and `--scramble-quit` to Scramble Desktop. Applied by `../modules/scramble-sync-home.nix` to the `app.asar` unpacked from the AppImage.

### `freerdp-sdl-remoteapp.patch`

SDL FreeRDP changes for RemoteApp (`/app:`) calls, adapted for FreeRDP 3.33.1 from `freerdp-sdl-resize.patch` in [xizha127/WinTide](https://github.com/xizha127/WinTide) (commit `da40cb62`, MIT). Applied by `../modules/winapps.nix` to a separate `remoteAppClient` build only; checked by `../tests/winapps-rail.cpp`.

### `winapps-wayland-rdp.patch`

Fits the `winapps` package to this setup: it uses the loopback port published by the Podman compose file, the setup step probes the same server and certificate, and cancelling a launcher does not close other apps. Applied by `../modules/winapps.nix`, which only CRUCIAL-SSD and X299-SSD import.

### Sioyek patches

Applied to `sioyek` in `../flake.nix`, in this order:

- `sioyek-dual-page.patch` — Two-page spread (`Ctrl+d`, `startup_two_page_mode`) with matching snapshot alignment.
- `sioyek-native-djvu.patch` — Opens DjVu files directly through DjVuLibre.
- `sioyek-reader-enhancements.patch` — Persistent rectangle annotations, editable and movable note boxes with per-note colour and border width, curved arrows, a searchable key-binding list, an exact-first command palette and `$...$` / `$$...$$` math in notes.
- `sioyek-reader-performance-selection.patch` — Rendering priority and text selection fixes (see below).
- `sioyek-file-picker-navigation.patch` — Keyboard navigation in the file picker: `Ctrl+N` / `Ctrl+P` to move, `/` to enter a folder, `Backspace` to go up.
- `sioyek-note-brace.patch` — Draws a note as a curly brace.
- `sioyek-annotation-opacity.patch` — Draws line annotations (uppercase type or `_`) fully opaque and the others at 0.3.
- `sioyek-fuzzy-file-matching.patch` — Fuzzy matching on file names by terms, in any order, ignoring case.
- `sioyek-lettered-section-references.patch` — Follows section references with a letter suffix, such as `3.2A`.
- `sioyek-reference-generalization.patch` — More general equation and section-heading reference detection.
- `sioyek-clipboard-bmp.patch` — Offers copied images as both PNG and BMP, for RDP and Wine.
- `sioyek-outline-title-padding.patch` — Strips encoded NUL padding from outline titles.
- `sioyek-ask-ai.patch` — Ask AI panel about the open document, using Codex, Claude Code, Antigravity or Ollama.

### `sioyek-reader-performance-selection.patch`

Ports Sioyek fork commit `717d67f7` to the system package. Visible pages take
priority over speculative rendering, and pre-rendered slices match the visible
render cache. Desktop builds explicitly request desktop OpenGL on Wayland.
Document canvases opt out of Kvantum window dragging so a text-selection drag
is not interrupted by a synthetic mouse release. Real click timestamps prevent
old clicks from being counted as a later triple-click selection.

The PDF files, OCR layers, annotation databases and reader preferences are not
changed. Reopen Sioyek after installing the rebuilt package.

## Not applied

### `freerdp-x11-modifier-state.patch`

Reads the keyboard modifier state with `XQueryKeymap` in the X11 FreeRDP client. No `.nix` file references it at present.

## Rebuilding

```bash
cd /home/thinky/Projects/NixOS
./rebuild.sh switch <HOST>   # CRUCIAL-SSD, X299-SSD, M90aPro; use boot on PortableSSD
```
