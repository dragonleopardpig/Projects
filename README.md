# Projects

NixOS-based development environment for machine vision, scientific computing, and Emacs tooling. The system configuration and the Emacs modules are built with Nix flakes; some folders also carry a [devenv.sh](https://devenv.sh/) shell.

## Repositories

### [NixOS](NixOS/)
Flake-based NixOS configuration with Home Manager for four hosts, all on btrfs:

- **CRUCIAL-SSD** — external SSD that boots across machines, set up like X299-SSD
- **X299-SSD** — external SSD with the NVIDIA configuration
- **M90aPro** — Intel + NVIDIA Prime
- **PortableSSD** — impermanent system for any x86_64 UEFI machine

The desktop is Wayland: Noctalia Shell on the Umbriel compositor with the Noctalia Greeter, and Hyprland (UWSM) kept as a fallback. `modules/egrabber/` holds a module for Euresys eGrabber (CoaXPress) frame grabbers; no host imports it at present.

### [emacs](emacs/)
Standalone modular Emacs configuration: completion (Vertico, Consult, Embark), Org and LaTeX with Jupyter, lsp-bridge programming support, AI assistants, a study server, and a light/dark theme toggle (heaven-and-hell). Includes the [Enhanced Dirvish](emacs/enhanced-dirvish/) file manager package.

### [emacs-minder](emacs-minder/)
Native Emacs dynamic module, written in Rust, for Minder (`.minder`) and Org mind maps. Has its own flake, which the NixOS configuration uses to install it.

### [org](org/)
Org-mode files — notes, tutorials, and study material on optics, lasers, surface texturing, and programming.

### [.agents](.agents/)
Instructions for AI agents (skills) on administering this NixOS desktop.

## Companion repositories

These are separate repositories, not part of this one. The first two are cloned by the NixOS configuration.

- [lsp-bridge](https://github.com/dragonleopardpig/lsp-bridge) (fork of [manateelazycat/lsp-bridge](https://github.com/manateelazycat/lsp-bridge)) — a fast multi-threaded LSP client for Emacs using external Python processes
- [flymake-bridge](https://github.com/dragonleopardpig/flymake-bridge) — surfaces lsp-bridge diagnostics through the built-in Flymake interface
- [scimax](https://github.com/dragonleopardpig/scimax) (fork of [John Kitchin's scimax](https://github.com/jkitchin/scimax)) — an Emacs starterkit for scientists and engineers

## Stack

| Layer      | Tools                                                          |
|------------|----------------------------------------------------------------|
| OS         | NixOS, Nix flakes, Home Manager                                |
| Desktop    | Noctalia Shell, Umbriel, Noctalia Greeter, Hyprland (fallback), Kitty |
| Editor     | Emacs (pgtk) + lsp-bridge                                      |
| Dev Shells | Nix flakes, devenv.sh, direnv                                  |
| Languages  | Nix, Emacs Lisp, Rust, Python, Shell                           |
| GPU        | NVIDIA (with Intel on M90aPro)                                 |
