# NixOS Configuration

Flake-based NixOS configuration for four hosts from a single codebase: `CRUCIAL-SSD`, `X299-SSD`, `M90aPro` and `PortableSSD`. All hosts share `configuration.nix` and `home.nix`, with hardware and host-specific differences under `hosts/`. (The former X299 desktop was retired.)

## Active Hosts

| | M90aPro | X299-SSD / CRUCIAL-SSD | PortableSSD |
|---|---|---|---|
| Role | Laptop | Desktop installs | External SSD that boots on other PCs |
| GPU | Intel iGPU + NVIDIA (Prime Sync) | NVIDIA | NVIDIA (open modules, Turing or newer) with hardware-neutral boot |
| GPU config | `hosts/M90aPro/nvidia-prime.nix` | `hosts/X299-SSD/nvidia.nix` | `hosts/X299-SSD/nvidia.nix`, `hosts/universal-boot.nix` |
| Impermanence | yes (btrfs) | yes (btrfs) | yes (btrfs) |

## Structure

```
NixOS/
|-- flake.nix              # Flake: the four hosts, inputs, checks
|-- configuration.nix      # Shared system config
|-- home.nix               # Shared desktop for every login user
|-- home-personal.nix      # thinky only: accounts, cloud sync, private apps
|-- rebuild.sh             # Helper script for rebuilding
|-- hosts/
|   |-- universal-boot.nix # Portable boot support (CRUCIAL-SSD, X299-SSD, PortableSSD)
|   |-- Crucial-SSD/       # CRUCIAL-SSD (MIGRATE.md)
|   |-- X299-SSD/          # X299-SSD, NVIDIA config (MIGRATE.md)
|   |-- M90aPro/           # Laptop: Prime, storage pool, backup, boot menu, second user (MIGRATE.md)
|   +-- PortableSSD/       # disko layout (INSTALL.md)
|-- modules/               # impermanence, guest, remote access, sync tools, WinApps, eGrabber (not enabled on any host), ...
|-- noctalia/              # Noctalia Suite desktop, a sub-flake
|-- ags/                   # AGS bar for the Hyprland session
|-- packages/              # Local packages and migration tools
|-- scripts/               # Helper programs installed by the modules
|-- patches/               # Patches applied to upstream packages
|-- tests/                 # Tests behind the flake checks
|-- assets/                # Plymouth logo, wallpaper, user face, Kvantum themes
|-- docs/                  # Longer notes
+-- skills/                # Agent skills
```

## Flake Inputs

| Input | Purpose |
|---|---|
| `nixpkgs` | nixos-unstable channel |
| `nixpkgs-legacy` | Older nixpkgs for packages that need it |
| `home-manager` | User environment management (as NixOS module) |
| `noctalia-suite` | The `./noctalia` sub-flake: Noctalia shell, Umbriel compositor and greeter |
| `noctalia-rclone-control` | Rclone control for Noctalia |
| `impermanence` | Persisted state across fresh roots |
| `disko` | Declarative disk partitioning |
| `grub2-themes` | GRUB bootloader theming |
| `winapps` | Local WinApps fork (`~/Projects/winapps`) |
| `hyprfm` | HyprFM file manager |
| `walker`, `elephant` | Application launcher and its data provider |
| `emacs-minder`, `minder-src` | Minder mind maps and its Emacs package |
| `djvu2pdf`, `pdf-prep`, `formulaocr-offline` | Document tools |

## What's Configured

### System (configuration.nix and modules)

**Boot**: Latest kernel, GRUB with 2K `grub2-themes` (`modules/grub-theme.nix` — high-DPI UEFI `gfxmode` list and per-boot cycling across `stylish`, `tela`, `vimix`, `whitesur` via `grub-wallpaper-cycle.service`), Plymouth splash screen. On M90aPro, GRUB starts Windows by default and `sudo reboot-nixos` boots NixOS once, for remote reboots.

**Desktop**: Noctalia Suite (Noctalia shell on the Umbriel compositor) with the Noctalia Greeter login screen on all four hosts; the previous Hyprland + AGS desktop stays selectable at login. See [noctalia/README.md](noctalia/README.md) and [the shortcut list](noctalia/suite/SHORTCUTS.md). Umbriel runs without Xwayland: X11-only apps start through `x11-run`, which runs an X server only while one of them is open (`modules/x11-on-demand.nix`).

**Users**: Besides `thinky`, every host has a `guest` account (`modules/guest.nix`): empty password, no admin rights, and its home, temporary files and build caches are wiped at each login and logout. Guest gets the shared desktop (`home.nix`) without any of thinky's accounts. M90aPro also has a second non-admin user.

**Switch User**: The session menu's **Switch User** locks the current session and changes to a login screen on another virtual terminal, so another person can log in while your desktop keeps running (`noctalia/suite/switch-user.py`).

**Remote access** uses Tailscale (`modules/remote-access.nix`). CRUCIAL-SSD serves Tailscale SSH on port 22 and M90aPro is a client. Sign in once with `sudo tailscale up --ssh` on the server and `sudo tailscale up` on the client, then `ssh thinky@crucial-ssd`. A later bare `tailscale up` turns Tailscale SSH off again. Run `sudo tailscale set --ssh` to restore it. On CRUCIAL-SSD, Tailscale's own traffic goes through ProtonVPN while it is connected, and directly when it is not.

CRUCIAL-SSD also accepts `ssh -p 2222 -i ~/.ssh/chx-crucial-ssd chx@crucial-ssd` from clients allowed to reach TCP 2222 over Tailscale. This OpenSSH socket binds only to `tailscale0` and accepts only public keys for `chx`. Add or revoke the home computer's public key in `/home/chx/.ssh/authorized_keys`. Port 22 still uses the tailnet's SSH policy independently.

**Impermanence**: All four hosts start from a fresh root on every boot (`modules/impermanence.nix`). `/nix`, `/persist` and `/home` are kept; `/tmp` and `/var/cache/dev` are emptied at every boot. Old roots are kept for 14 days, trash older than 30 days is removed, and build output under `~/Projects` is swept at boot. X299-SSD and PortableSSD also remove dependency environments (`.devenv`, `.direnv`, `.venv`, `node_modules`); CRUCIAL-SSD and M90aPro keep them. A switch is refused when the configured disk layout does not match the running root.

**Always-on**: `always-on on|off|status` (or the cup icon on the bar) keeps the machine awake: lid, power and suspend keys and idle are ignored (`modules/always-on.nix`).

**File sharing**: LocalSend (ports 53317 TCP and UDP open), where closing the window hides it to the tray. Syncthing shares `~/Sync` between paired hosts (`modules/syncthing-shared.nix`).

**Backup and storage (M90aPro)**: A btrfs pool over two SSDs (data single, metadata mirrored) with SMART warnings, and a daily restic backup of `/home` and `/persist` to a USB disk (`backup-pool --help`).

**Audio**: PipeWire (ALSA + PulseAudio compatible)

**Bluetooth**: Enabled with Blueman, experimental features, fast connectable

**Input method**: Fcitx5 with RIME (rime-ice full pinyin, with Google cloud candidates)

**Hardware support**:
- DDC/CI brightness control of external monitors via the ddcci-driver kernel module
- Logitech wireless devices via Solaar (with USB reset service for G502X scroll fix)
- GVFS and UDisks2 for file manager trash/mount support
- CUPS printing (Brother drivers) and SANE scanning

**Installed packages** (highlights):
- **Dev**: Emacs (pgtk), Node.js 24, devenv, language servers (nix, yaml, json, bash, markdown)
- **AI**: Claude Code, Claude Desktop, Codex, ChatGPT, Antigravity
- **Media**: GIMP, Inkscape, Pinta, FFmpeg, ImageMagick
- **Office**: TeXLive (full), OnlyOffice, LibreOffice, Hugo, Minder
- **CAD**: LibreCAD, FreeCAD, OpenSCAD, Gmsh
- **Web and networking**: Google Chrome (default), Firefox, ProtonVPN, LocalSend, Remmina, FreeRDP, FileZilla, Rclone Browser, nmap, mtr
- **Monitoring**: Mission Center, Resources, sysstat, lm_sensors, iotop
- **Containers**: Podman, Distrobox
- **Wayland tools**: awww, grim, slurp, swappy, wl-clipboard, CopyQ, Wayscriber
- **Fonts**: Nerd Fonts (Ubuntu, Caskaydia Cove), Noto CJK, Source Han Sans

### User Environment (home.nix)

**Shell**: Bash with Starship prompt and aliases (`ls` = eza, `gc` = git commit). `rebuild` runs `rebuild.sh` and, if it fails, offers to hand the log to the `agy` agent (`scripts/rebuild-agent.sh`); `rebuild-raw` is the script alone.

**Terminal**: Kitty (CaskaydiaCove Nerd Font, blur, 94% opacity)

**File manager**: HyprFM (default for directories), Yazi (terminal)

**Theming**: Orchis-Dark GTK theme, Tela-circle icons, Hyprland-logo cursor, OLO-Neon Kvantum themes

**Keybindings (Umbriel)**: listed in [noctalia/suite/SHORTCUTS.md](noctalia/suite/SHORTCUTS.md).

**Hyprland keybindings** (previous desktop):
- `Super+Q` Kitty, `Super+F` Firefox, `Super+E` Emacs, `Super+H` HyprFM, `Super+Y` Yazi, `Super+S` Sioyek
- `Super+P` ProtonVPN, `Super+W` Walker launcher, `Super+B` btop, `Super+M` Minder, `Super+K` close window
- Volume/brightness on XF86 keys and F5/F6
- Screenshots via `grim + slurp + swappy`

**AGS bar** (Hyprland session): Managed by the user `ags.service`, starts with the graphical session, and automatically restarts after an unexpected exit. `Super+A` or `systemctl --user restart ags.service` restarts it; inspect failures with `journalctl --user -u ags.service`. Use `systemctl --user stop ags.service` to stop it intentionally.

**Rclone Browser**: In Hyprland, opens as a centered 1200×800 floating window rather than filling its workspace.

**Hyprland autostart**: pyprland, AGS, awww wallpaper daemon, CopyQ, ProtonVPN, HyprPolkitAgent

**Services**:
- hypridle (Hyprland session): lock at 15min, screen blank at 20min
- hyprlock: Lock screen for Hyprland
- udiskie: Auto-mount removable drives
- Wallpaper timer: One landscape wallpaper from Wallhaven daily

**Helper scripts** (installed to `~/.local/bin`):
- `sioyek`: Uses native Wayland when its display socket is available, otherwise X11; respects an explicit `QT_QPA_PLATFORM` override.
- `screenshot`: grim + slurp + swappy pipeline
- `brightness-ctl`: Unified brightness (internal backlight, ddcci or ddcutil)
- `wallpaper-of-the-day`: Downloads one safe-for-work landscape wallpaper from Wallhaven per day

### Application launcher

Press **Super+Space** to open Noctalia's launcher. In thinky's profile, right-click **LibreOffice** for Writer, Calc, Impress, Draw, Base and Math, **Emacs** for its client, and **FileLuSync** for manual updates. Open DVI files directly from the file manager to view them in Sioyek.

**Webcam** opens guvcview. Right-click it for the Qt V4L2 capture and test utilities. Capture uses the on-demand X server because qvidcap fails to initialize OpenGL on native Wayland. The test utility runs on Wayland. The launcher overrides live in `modules/launcher-home.nix`.

#### Desktop app updates

**Claude**, **Codex** (ChatGPT) and **Antigravity IDE** check their stable Linux releases on graphical launch. Each app waits five minutes between checks, including after a failure or skip. An available update builds as your user with the system’s locked Nixpkgs and opens immediately. Choose **Open installed version** to skip the wait.

If an older Claude or Codex instance is still running in the tray, the launcher offers to restart it using its own **Quit** action. Choose **Keep running** to continue your session. Closing a window can leave the old process running. If the launcher cannot reach the tray menu, quit the app manually and reopen it. Fully quit Antigravity IDE to switch versions. The terminal tools `claude`, `codex` and `agy` have separate installations.

Browser sign-in links bypass update checks and restart prompts so the app that started the sign-in receives the callback. Both the desktop portal and its GTK chooser need `/run/current-system/sw/bin` on their search path to recognize these handlers. To check the live portal, run `busctl --user call org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop org.freedesktop.portal.OpenURI SchemeSupported 'sa{sv}' claude 0`. Expect `b true`.

Claude and Codex use the vendors’ signed Debian repository metadata and pinned public keys in `scripts/desktop-update/`. Antigravity IDE uses Google's HTTPS manifest and SHA-256, following the nixpkgs updater. Nix verifies downloads and retains the last two build slots under `~/.local/state/desktop-update/<command>/` as garbage collection roots. The system package wins when it is as new or newer. Updates leave the flake and running system generation alone.

Check versions with `claude-desktop --version` and `chatgpt --version`. For Antigravity IDE use **Help → About** because the terminal reports the underlying VS Code version. To bypass per-user updates for one launch use `DESKTOP_SYSTEM_PACKAGE=1 claude-desktop` (or substitute `chatgpt` or `antigravity-ide`). See `build.log` in the app's state directory for Nix errors. Run `nix build --no-link -L .#checks.x86_64-linux.desktop-update` to check the launchers.

### Cloud Sync

Click **Google Drive** or **Proton Drive** to configure folders and mounts. Right-click the same icon and choose **Start sync in tray** to start its background service. The commands `gdrive-control` and `protondrive-control` also support `add`, `remove`, `status`, `sync-all`, `mount`, `unmount` and `settings`. Drive mounts appear at `~/Google Drive`, `~/Proton Drive` and `~/MEGA`. These tools are part of thinky's own profile (`home-personal.nix`).

The sync tools are written to avoid losing or restoring files by surprise:

- A two-way (bisync) folder rebuilds its baseline only for the first sync or when you ask: `gdrive-control resync "<local path>"`. This is never automatic after a failure, because it copies deleted files back.
- A one-way folder never syncs from an empty or unreadable source, and stops before deleting more than 100 files. If the deletion is intended, `gdrive-control allow-deletes "<local path>"` permits it once.
- Files a one-way sync replaces or deletes are moved to a backup folder and kept for 30 days.

`protondrive-control` takes the same `resync` and `allow-deletes` commands.

## Usage

### Rebuild

```bash
# Auto-detect hostname, switch to new config
./rebuild.sh

# Explicit host and operation
./rebuild.sh switch M90aPro
./rebuild.sh test CRUCIAL-SSD
./rebuild.sh boot PortableSSD

# Build without activating
./rebuild.sh build X299-SSD

# Update flake inputs then rebuild
./rebuild.sh update

# Garbage collect old generations (asks first)
./rebuild.sh clean
```

PortableSSD is never switched live: `switch` and `test` become `boot`, followed by an offer to reboot.

Or manually (on X299-SSD and CRUCIAL-SSD add `--impure`, as `rebuild.sh` does):

```bash
sudo nixos-rebuild switch --flake .#M90aPro
```

### Checks

Tests for the sync safety rules, impermanence, disk migrations, the user accounts and more are flake checks in `flake.nix`. Build one by name:

```bash
nix build .#checks.x86_64-linux.sync-safety
```

The desktop sub-flake has its own: `nix flake check path:./noctalia --accept-flake-config`.

### Making Changes

**All hosts** (most common): Edit `configuration.nix` (system), `home.nix` (every user) or `home-personal.nix` (thinky only).

**One host only**: Edit files in `hosts/M90aPro/`, `hosts/X299-SSD/`, etc.

### Claude Code Settings (per machine)

`~/.claude/settings.json` is not managed by Nix. Set up each host once, after a rebuild:

```bash
claude plugin install pyright-lsp@anthropic-plugin-directory
f=~/.claude/settings.json; jq '.model="opusplan" | .env.CLAUDE_CODE_SUBAGENT_MODEL="sonnet" | .hooks.PreToolUse=[{matcher:"Bash",hooks:[{type:"command",command:"python3 $HOME/Projects/NixOS/scripts/claude-test-output-hook.py",timeout:10}]}]' $f > $f.new && cat $f.new > $f && rm $f.new
```

This replaces any `PreToolUse` hooks already there. The hook shortens long pytest output; full logs stay in `~/.cache/claude-test-logs` for 7 days.

### Initial Setup on a New Machine

For PortableSSD see [hosts/PortableSSD/INSTALL.md](hosts/PortableSSD/INSTALL.md).

1. Generate hardware config:
   ```bash
   sudo nixos-generate-config --show-hardware-config > hosts/<HOSTNAME>/hardware-configuration.nix
   ```

2. For dual-GPU laptops, find PCI bus IDs and update `nvidia-prime.nix`:
   ```bash
   lspci | grep VGA
   ```

## FileLu Mount Responsiveness

- HTTP/2 is disabled after observed response-header timeouts. Connections time out after 10 seconds and idle network operations after 30 seconds, with low-level retries limited to two. It uses a full VFS cache.

## Scramble Offline Reading

- `~/Scramble Private` is the only Scramble working folder and file-manager bookmark. It is a writable offline directory, not a cloud mount. References, attachments, and existing private files synchronize through the original rclone-crypt key.
- `~/Scramble Cloud` is a separate read-only mount for browsing the decrypted private cloud folder with the same layout as the offline folder. The website retains the encrypted storage and public originals.
- The first launch after upgrading backs up and consolidates the old folders, verifies encrypted cloud copies, and then enables one private sync timer. Old public cloud originals remain available for rollback until all hosts are updated.
- Sioyek redirects old document paths to the consolidated local files and updates matching history entries. The project attachment symlink is migrated too.
- Check progress with `scramble-sync-status` or `journalctl --user -u scramble-consolidate.service -f`.
- The tray keeps a visible health badge; hover for live speed and status. An independent monitor checks transfer processes every five seconds. Failures turn the indicator red without automatic popups; green **Ready** means the next sync is scheduled.
- See [Scramble setup and migration](docs/scramble-sync.md) for recovery backups and key-backup requirements.

## Sioyek File Picker

- File matching uses case-insensitive, contiguous filename fragments in any order. For example, `op en` or `en op` finds `Optical Engineering`, while `fund` matches `Fundamentals` but not scattered `f...u...n...d` letters. Every fragment must match. PDF titles/metadata and parent paths are not searched.
- `Ctrl+O` opens the current document's folder; `Ctrl+Shift+O` opens the configured default folder. With no document open, `Ctrl+O` uses the default folder too.
- `/` enters the highlighted folder, including a fragment match.
- `Ctrl+N` and `Ctrl+P` move down and up through matching entries.
- `Shift+O` opens recent documents and also supports `Ctrl+N` / `Ctrl+P`, including while filtering the list.
- Backspace deletes typed text normally. At the end of a folder path with no text selected, it goes up one folder. Other text-editing shortcuts, including Delete and `Ctrl+Backspace`, remain available.

## WinApps

`CRUCIAL-SSD` and `X299-SSD` install WinApps from the local fork at `~/Projects/winapps`, with the upstream graphical launcher. The Windows VM uses rootless Podman, initially four vCPUs and 4 GiB RAM, and a 64 GiB sparse disk. Its container image is pinned by digest. The browser console and RDP ports listen on localhost only, at `http://127.0.0.1:8006` and port 3389.

Click **Open Windows** in WinApps or run `winapps-settings windows`. This starts or resumes the VM as needed. On Umbriel, the manager uses the current Wayland display's socket even if the launcher inherited a stale one. If the viewer is killed or the RDP port is closed during startup, it retries once. To manage the VM separately, use `systemctl --user start winapps-vm` and `systemctl --user stop winapps-vm`. `winapps-vm ps` shows the container state; `winapps-vm logs --tail=50` shows its installation output. WinApps pauses Windows after five minutes without an application session and resumes it when an app is opened.

Change CPU and RAM together through **AGS Control Center → WinApps → Manage…**, the **WinApps** app in AGS/Walker, or `winapps-settings set 8 --cpus 6` (8 GiB RAM and 6 vCPUs). The same dialog has **Fullscreen Windows desktop** and **Open Windows**. Opening reuses and focuses an existing full-desktop viewer, or starts Windows if needed; it does not create a second viewer when one is already open. The fullscreen checkbox and the other inputs are read directly when **Open Windows** is clicked; no save step is required. These launch-time choices do not overwrite defaults. **Set as default** remembers the current values for future control windows and launches through the separate Windows shortcut, without opening Windows. If Windows is already running, opening or reconnecting its viewer does not change its CPU/RAM allocation. The manager shows the running allocation separately from defaults and flags launch-time CPU/RAM requests that cannot be applied to a running VM: save your work, use **Shut down all WinApps**, then **Open Windows** with the desired inputs still selected. Windows' Restart does not apply them. Fullscreen covers AGS only on Windows' workspace; other workspaces keep their normal bar. The bar stays on the top layer rather than the overlay layer, and host workspace shortcuts remain available while Windows is fullscreen. Uncheck fullscreen and use **Open Windows** to restore windowed mode without disconnecting or restarting Windows. CLI equivalents: `winapps-settings set --fullscreen on` (or `off`) and `winapps-settings windows`. Opening waits for the viewer to actually appear before reporting success. If you move to another workspace while Windows is starting, the viewer opens on the workspace it was launched from without taking your view or focus, and becomes fullscreen when you go there (Umbriel can only make the focused window fullscreen). Startup progress and launch failures stay in the manager. Private diagnostic logs are stored at `~/.local/state/winapps/windows-launch.log` and `~/.local/share/winapps/freerdp-windows.log`. For headless GUI checks, use an explicitly unused high-numbered Xvfb display, not automatic display selection, which can disturb Xwayland's display socket. Use `winapps-settings set --cpus 6` to change only CPU allocation. `winapps-settings status` shows the running allocation and saved defaults. The defaults are stored in `~/.config/winapps/memory.env` and survive NixOS rebuilds. Existing RAM-only settings are preserved, with CPU allocation defaulting to four; `winapps-memory` remains a compatible command alias. All Office apps share this one VM allocation. Setting defaults never stops Windows: save your Windows work, choose **Start → Power → Shut down**, and launch Windows again to apply it. Closing the viewer, pausing the VM, or using Windows' Restart does not apply it. The same dialog also sets **Windows desktop scale (%)**. Windows' own Display Scale control is restricted in RDP sessions, so the client requests this scale on the next full-desktop connection. Close the viewer and reopen **Windows** to apply scaling without shutting down the VM; some apps may need reopening. `winapps-settings set --desktop-scale 125` saves 125% without changing RAM/CPU. This does not alter NixOS scaling or the separate Office RemoteApp scaling. The control leaves at least 4 GiB RAM for NixOS, limits vCPUs to the host's available logical CPU count, and warns about memory pressure or assigning nearly all CPUs. vCPUs share host CPU time; they do not pin or reserve physical cores. Use **Shut down all WinApps** in the same dialog, or `winapps-settings shutdown` in an interactive terminal, to request a normal Windows shutdown. The graphical action shows its warning, progress, elapsed waiting time, and completion or error message inside the same WinApps window, without confirmation/completion popups or closing the manager. The CLI asks for confirmation in the terminal. This closes background Windows apps and releases the VM's RAM once shutdown completes. Save Windows/Office work first; answer any Windows prompts in the viewer. A paused VM is resumed first. The controller waits up to three minutes, but never force-stops Windows on timeout or deletes its disk. If updates or unsaved-work prompts block shutdown, resolve them inside Windows. Viewer clients are closed only after Windows stops. Closing the viewer alone does not shut down Windows. This action does not save pending edits in the settings form. WinApps tracks the FreeRDP process so an active viewer keeps the VM awake. It uses Compose `up` for stopped containers to apply changed RAM settings. After editing the WinApps fork, commit to its `main` branch and run `nix flake update winapps` in `~/Projects/NixOS` before rebuilding.

In the same **WinApps** app, click **Choose Windows apps…** to select Windows Start-menu apps, including Microsoft Teams, for independent desktop launchers. Click **Refresh from Windows** after installing an app. Refreshing reuses an open RemoteApp connection. If the full desktop is open, WinApps briefly disconnects its viewer and reconnects it after the scan. Selected shortcuts are named **App name (Windows)**, so they remain distinct from Linux alternatives. Unchecking also hides existing Office and WinApps launchers while keeping Windows software installed. Rechecking restores the existing shortcut. Standalone WinApps launchers do not register file types, even when visible. Run `winapps-apps sync` to remove legacy file associations from their desktop entries and refresh the desktop database. Home Manager also does this on activation. Visibility choices survive rebuilds. `winapps-apps hide-all` hides all standalone entries while keeping the Windows desktop and WinApps controls available. The picker uses Windows application IDs rather than version-specific MSIX paths, so packaged-app updates do not invalidate their shortcuts. Not every Windows app supports RemoteApp; use the full desktop for incompatible apps.

Both the full desktop and standalone apps use SDL3 FreeRDP on native Wayland. The full desktop uses the system client and resizes with its viewer. Standalone apps use 100% scaling and tile like other Wayland windows. To try two apps, save your work, close the full desktop viewer, leave the VM running and open Word and Excel from the launcher or run `winapps word-o365` and `winapps excel-o365` in separate terminals. Windows can prompt to switch sessions if the full desktop is still connected.

The RemoteApp client uses per-window graphics (`+gfx` and `HIDEF="on"`). `patches/freerdp-sdl-remoteapp.patch` adapts [WinTide's SDL changes](https://github.com/xizha127/WinTide/blob/da40cb62af4c9f9eb0c88d53229dbf84837de4b9/patches/freerdp-sdl-resize.patch) to FreeRDP 3.33.1. The compositor controls tile sizes and the client sends size changes to Windows. Subsequent launches for the same server, port and Windows account use the existing connection through a private socket in `$XDG_RUNTIME_DIR`. Drive mappings are set by the first launch. The home directory is always shared. Open a file first if you need the removable media share. Setup probes use their own connections because they disconnect after scanning. All clients reach the VM through Podman's loopback port.

Keyboard input uses scancodes rather than forced Unicode events so Windows shortcuts such as `Ctrl+C`, `Ctrl+V`, and `Win+R` work normally. Clipboard redirection is explicitly enabled in both directions. Use the Windows input method for non-English typing inside Windows; pasted Unicode text is supported. After changing RDP flags, reconnect the viewer without shutting down Windows.

Configuration is managed through `modules/winapps.nix` and written to `~/.config/winapps/`. A generated Windows password is stored separately in `~/.config/winapps/credentials.env`, with mode `0600`; it is not in the Nix store or the repository. The Windows username is `thinky`. After installing apps in Windows, run `winapps-setup --user --setupAllOfficiallySupportedApps` to register supported app launchers. Existing generated launchers are refreshed during Home Manager activation when the package changes, without rescanning applications or interrupting Windows.

For the first installation, `systemctl --user start --no-block winapps-register` waits for the Windows RDP port, then verifies app launching and shared-folder access before registering available apps. It retries startup-related failures up to five times, but stops if Windows rejects the login or certificate. Check it with `systemctl --user status winapps-register` or `journalctl --user -u winapps-register`. This does not install Microsoft Office; the Office edition must match the user's license.

Microsoft Office is not included or automatically installed. Removing a Linux app shortcut does not uninstall its Windows application; uninstall the program inside Windows before removing its generated WinApps shortcuts.

### VM Storage

`X299-SSD` and `CRUCIAL-SSD` each mount their own ext4 partition at `/mnt/winapps` by UUID, set in the host's `default.nix` (on `X299-SSD`, the 100 GiB partition labelled `Virtual Windows`). The `winapps-storage` service verifies the mounted filesystem and creates `/mnt/winapps/windows` with mode `0700`, owned by `thinky:users`. Use that directory as the Windows container's `/storage` bind mount.

Check the mount with `findmnt /mnt/winapps` and initialization with `systemctl status winapps-storage`. The WinApps commands and VM service verify the mounted UUID before accessing storage. The partition is optional for boot; if it is unavailable, startup fails instead of creating a VM on `/`.

## NVIDIA Notes

**X299-SSD** (and **PortableSSD**, which imports the same file): NVIDIA open kernel modules with modesetting and power management (`hosts/X299-SSD/nvidia.nix`).

**M90aPro**: NVIDIA Prime Sync mode (both GPUs always on). To switch to Offload mode for better battery life, edit `hosts/M90aPro/nvidia-prime.nix` -- comment out `sync.enable` and uncomment the offload block.

## Important Notes

- Flake builds ignore `/etc/nixos/` entirely -- this directory is the single source of truth
- Timezone: Asia/Singapore
- State version: 25.11
- Unfree packages are allowed by name (`allowUnfreePredicate`), Nix flakes enabled, daily garbage collection (7 days retention)
