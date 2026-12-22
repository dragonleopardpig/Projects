# OLO-Neon

A deep midnight surface with Olo-inspired teal filled controls and dark, high-contrast text. Soft mint and icy cyan provide secondary control colors. Neon magenta (`#FF149E`, vibrant pink) accents window outlines, their glow, and orbital wallpaper curves. Hover and selection fills use teal. A pearl-mint light variant uses darker teal controls with pale text.

The theme includes a version-2 Noctalia palette, matching greeter, Umbriel borders/overview, Inter UI type, and a matching Foot configuration. The 4K wallpaper is generated reproducibly from `wallpaper.svg`. Noctalia's built-in templates are off; the suite's own user templates carry the colors to kitty, btop, Luciole, Kvantum and Yazi.

Open **Super+Comma → Appearance → Theme** and choose custom palette **OLO-Neon**. Both light and dark shell variants are available. Choosing another palette through Settings persists as a suite-profile override; remove that override while stopped to return to the declared default. Compositor/greeter colors and the dedicated Foot profile use the declared OLO-Neon defaults.

| Role | Dark color |
| --- | --- |
| Primary Olo-inspired control fill | `#00F5C8` |
| Text on primary control | `#00251F` |
| Secondary mint control fill | `#77F9E0` |
| Tertiary cyan control fill | `#61E8FF` |
| Neon outlines and curves | `#FF149E` |
| Midnight surface | `#080D19` |
| Raised surface | `#121C2E` |
| Primary text | `#E9FFF8` |

Each bar icon has its own accent color (`barAccents` in `../theme.nix`), with separate dark and light values; the power button is white in dark mode. These are foreground colors on the bar; OLO control fills and magenta window outlines remain as above. Tray applications retain their own artwork. See [bar icons](../README.md#bar-icons-colours-and-pin--unpin).

Olo is the inspiration: this palette uses displayable saturated teal rather than claiming to reproduce the experimental color described by [UC Berkeley](https://news.berkeley.edu/2025/04/22/scientists-trick-the-eye-into-seeing-new-color-olo/).
