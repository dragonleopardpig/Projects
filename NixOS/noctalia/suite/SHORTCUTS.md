# Daily shortcuts in Noctalia Suite

These bindings are defined in [umbriel.nix](umbriel.nix); the familiar application chords follow the Hyprland session.
`Mod` is **Super** in the Noctalia Suite session.

## Familiar applications

| Shortcut | Action |
| --- | --- |
| Super+C | Google Chrome (default browser) |
| Super+F | Firefox |
| Super+Q | Kitty |
| Super+E | Emacs |
| Super+P | Proton VPN |
| Super+W | Walker |
| Super+B | btop in Kitty |
| Super+H | HyprFM file manager |
| Super+S | Sioyek, new window |
| Super+Y | Yazi in Kitty |
| Super+M | Minder |
| Super+L | Luciole file manager |
| Super+T | Trident Optics |
| Ctrl+Super+T | Toggle terminal scratchpad |
| Super+A | Open the Antigravity agent (agy) in a tiled window, or go to the one already open; closing it ends agy, the next open runs `agy update` (best-effort) and resumes the conversation (`--continue`) |
| Click AI/status widget | The same as Super+A; Working/Waiting/Done/Error follow lifecycle hooks |
| Super+V | Toggle Pavucontrol scratchpad |
| Super+X | Toggle Xed scratchpad |

The four scratchpads use Umbriel's native launch/show/hide behavior. Pyprland
is not needed in this session.

## Windows, workspaces, shell

Umbriel uses the dwindle layout by default.

| Shortcut | Action |
| --- | --- |
| Super+arrows | Focus in that direction, crossing outputs at an edge |
| Super+Shift+arrows | Move the focused tile in that direction |
| Super+Alt+T | Toggle the focused tile's split direction |
| Super+K | Close focused window |
| Super+Shift+K, Ctrl+Alt+Escape | Kill window mode: click any frozen window to force-kill it (`Esc` cancels) |
| Super+Shift+F | Maximize the column/window |
| Super+1…9 | Select that workspace on the current output |
| Super+Shift+1…9 | Move window to that workspace |
| Ctrl+Alt+Left / Right | Previous / next workspace on current output |
| Alt+Tab | Noctalia MRU window switcher |
| Super+Tab | Previous window in layout order |
| Super+left drag / right drag | Move / resize (native Umbriel behavior) |
| Super+middle click | Toggle floating |
| Super+Z | Maximize to the output edges (window zoom) |
| Pause | Workspace/window overview |
| Ctrl+Super+A | Reload Noctalia's configuration |
| Super+Shift+A | Toggle the Noctalia bar |
| Super+Escape | Exit session, with compositor confirmation |

## Screenshots and hardware keys

| Shortcut | Action |
| --- | --- |
| Print | Open the Noctalia screenshot menu |
| Shift+Print | All-monitor screenshot |
| Ctrl+Print | Pick screenshot monitor |
| Alt+Print | Screenshot focused window |
| Super+Print | Save the focused monitor as the next numbered PNG |
| Super+Shift+Print | Start a new series and save its first PNG |
| Super+Shift+Escape | Stop wf-recorder and notify saved path |
| Volume / mute / microphone-mute keys | Native Noctalia controls and OSD |
| Media play / pause / next / previous keys | Native media controls |
| F5 / F6, brightness keys | Brightness down / up for the selected monitor |
| F1, Ctrl+Super+L, Ctrl+Alt+L | Lock, then power off monitors; keyboard-only wake |
| F7, display-switch key | Cycle laptop only, duplicate, extend, external only |
| F8 | Switch the focused external monitor to DDC input 0x0f |
| Super+F7 | Restore Sioyek keyboard lighting |

Every **Print** menu capture copies a PNG to the clipboard and saves the same
image in `~/Pictures/Screenshots`. For **Region + annotate** and **Freeze screen
+ annotate**, finish editing with **Copy** (Ctrl+C), **Save** (Ctrl+S), or
**Done** where available. Each exports the edited image to both destinations.
Canceling the editor discards the capture.

**Shift+Print**, **Ctrl+Print**, and **Alt+Print** still copy to the clipboard.
Numbered captures save directly to `Pictures/Screenshots/<series>/` with filenames
`<series>-01.png`, `<series>-02.png`, and so on. The first capture creates a
timestamped series folder.
The display-cycle helper enables the destination before disabling any output.
With one display, F7 opens Noctalia's Monitor controls. F7 follows the Win+P
order; in Duplicate the external screen is the main desktop and the laptop panel
mirrors it.

## Additional Suite shortcuts

| Shortcut | Action |
| --- | --- |
| Super+Return | OLO-Neon Foot terminal |
| Super+Space | Full-screen app grid and search (also the bar's NixOS snowflake) |
| Super+Shift+V | Clipboard history |
| Super+Comma | Settings and theme selection |
| Super+Shift+W | Wallpaper picker |
| Super+Shift+E | Session menu |
| Super+O | Overview |
| Super+Ctrl+F | True fullscreen |
| Super+Shift+T | Toggle floating |
| Super+Shift+D | Annotate the screen |
| Super+Alt+Z | Toggle Wayscriber screen drawing |
| Super+R | Cycle column width |

## Compositor differences

- Pypr's pixel magnifier is not available in the pinned Umbriel version;
  Super+Z provides window zoom by maximizing to the display edges.
- Umbriel owns workspaces per output, so numbers refer to positions on the
  current display rather than Hyprland's globally numbered/swapped workspaces.
- F7 Duplicate uses the suite's Umbriel output-mirroring patch.
- Use Super+right drag for resizing. Hyprland's alternate Super+Alt+left-drag
  resize gesture is not configurable in this Umbriel version.
- Ctrl+Super+A reloads shell configuration; it does not restart a stuck process.
- F1, Ctrl+Super+L, and Ctrl+Alt+L use Noctalia's native lock and wait for a safe lock frame
  before powering displays off. The suite patches Umbriel so mouse motion,
  clicks, scrolling, touch and gestures do not wake DPMS-off outputs; a keyboard
  press does. The compositor change takes effect when a new session starts.
