# Agent Guidelines & Repository Workflow

## Git & Multi-Host Deployment Rules
- **Always Commit & Push**: When completing configuration changes, features, or fixes, always commit changes with descriptive commit messages and push to `origin/main`.
- **Make Available to All Hosts**: When modifying NixOS flake configurations (`/home/thinky/Projects/NixOS`), ensure changes are compatible with and evaluated for all hosts (`CRUCIAL-SSD`, `X299-SSD`, `M90aPro`, `PortableSSD`).
- **NixOS Verification**: Rebuild and test locally on the active machine using `rebuild.sh switch` (or `rebuild.sh boot` on PortableSSD).

## Hand-off Notes (fresh sessions)
- **Read first**: A new session working on a project reads that project's hand-off note before anything else, if it has one. trident-optics: `/home/thinky/Projects/trident-optics/attachment/HANDOFF.md` (private, not in git).
- **Write before leaving**: When the user asks for a hand-off, before a long pause, or at a milestone, overwrite the note: state now (pushed commit, gate, CI), work in progress (worktrees and uncommitted changes, with what each holds), next steps in order, traps. Keep it short (under ~150 lines) and one line per paragraph or list item.
- **Fresh over long**: Long sessions re-read their whole conversation on every step. Prefer a hand-off note plus a fresh session (`/clear`) at milestones over letting one session grow.
