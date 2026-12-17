# Agent Guidelines & Repository Workflow

## Git & Multi-Host Deployment Rules
- **Always Commit & Push**: When completing configuration changes, features, or fixes, always commit changes with descriptive commit messages and push to `origin/main`.
- **Make Available to All Hosts**: When modifying NixOS flake configurations (`/home/thinky/Projects/NixOS`), ensure changes are compatible with and evaluated for all hosts (`CRUCIAL-SSD`, `X299-SSD`, `M90aPro`, `PortableSSD`).
- **NixOS Verification**: Rebuild and test locally on the active machine using `rebuild.sh switch` (or `rebuild.sh boot` on PortableSSD).

## Hand-off Notes (fresh sessions)
- **Read first**: A new session working on a project reads that project's hand-off note before anything else, if it has one. trident-optics: `/home/thinky/Projects/trident-optics/attachment/HANDOFF.md` (private, not in git).
- **Write before leaving**: When the user asks for a hand-off, before a long pause, or at a milestone, overwrite the note: state now (pushed commit, gate, CI), work in progress (worktrees and uncommitted changes, with what each holds), next steps in order, traps. Keep it short (under ~150 lines) and one line per paragraph or list item.
- **Fresh over long**: Long sessions re-read their whole conversation on every step. Prefer a hand-off note plus a fresh session (`/clear`) at milestones over letting one session grow.
- **Remind the user**: The user does not keep track of when to clear. At each milestone (pushed with CI green, or a finished task), write the hand-off note without being asked, then end the reply with the line: "Hand-off note written -- good moment to /clear."
- **Runs left going at /clear**: A gate or other long run keeps going after /clear (it is a systemd unit), but no session is waiting for it. Before suggesting /clear, start a desktop alert for its end (a small `systemd-run --user` unit that waits for the run's unit, then `notify-send`), and tell the user that `trident-status` shows what is running, the gate's progress and the uncommitted worktrees.

## Usage Budget (trial for a move from Max to Pro, from 2026-12-17)
- **Wait by notification**: Wait for gates, CI and other long runs with one background task that reports when it ends. Never poll with repeated status checks or sleep loops: every check re-reads the whole conversation.
- **Read summaries, not logs**: For gate and test results read the totals, the `.fail` file and the failing lines (`tail`, `grep`), never whole logs.
- **One main session**: Run one main session at a time unless the user asks for parallel work. Start subagents only when they keep bulk reading out of the main session; they run on Sonnet (`CLAUDE_CODE_SUBAGENT_MODEL`).
- **Opus for thinking, Sonnet for doing**: The default model is `opusplan`: Opus in plan mode, Sonnet otherwise. Plan design, physics and hard bugs in plan mode; do routine fixes, tests, guides and docs outside it.
