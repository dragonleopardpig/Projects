# Agent Guidelines & Repository Workflow

## Git & Multi-Host Deployment Rules
- **Always Commit & Push**: When completing configuration changes, features, or fixes, always commit changes with descriptive commit messages and push to `origin/main`.
- **Make Available to All Hosts**: When modifying NixOS flake configurations (`/home/thinky/Projects/NixOS`), ensure changes are compatible with and evaluated for all hosts (`CRUCIAL-SSD`, `X299-SSD`, `M90aPro`, `PortableSSD`).
- **NixOS Verification**: Rebuild and test locally on the active machine using `rebuild.sh switch` (or `rebuild.sh boot` on PortableSSD).
- **Rebuild instructions**: Whenever a change needs a NixOS rebuild and it has not been completed, say so in the final reply and give the exact commands for the active host. Include any required flake input updates, how to verify the installed version, and whether to restart the app or reboot.

## Hand-off Notes (fresh sessions)
- **Read first**: A new session working on a project reads that project's hand-off note before anything else, if it has one. trident-optics: `/home/thinky/Projects/trident-optics/attachment/HANDOFF.md` (private, not in git). NixOS: `/home/thinky/Projects/NixOS/HANDOFF.md` (private, git-ignored).
- **Write before leaving**: When the user asks for a hand-off, before a long pause, or at a milestone, overwrite the note: state now (pushed commit, gate, CI), work in progress (worktrees and uncommitted changes, with what each holds), next steps in order, traps. Keep it short (under ~150 lines) and one line per paragraph or list item.
- **Fresh over long**: Long sessions re-read their whole conversation on every step. Prefer a hand-off note plus a fresh session (`/clear`) at milestones over letting one session grow.
- **Remind the user**: The user does not keep track of when to clear. At each milestone (pushed with CI green, or a finished task), write the hand-off note without being asked, then end the reply with the line: "Hand-off note written -- good moment to /clear."
- **Runs left going at /clear**: A gate or other long run keeps going after /clear (it is a systemd unit), but no session is waiting for it. Before suggesting /clear, start a desktop alert for its end (a small `systemd-run --user` unit that waits for the run's unit, then `notify-send`), and tell the user that `trident-status` shows what is running, the gate's progress and the uncommitted worktrees.
- **One session per hand-off note**: A session that starts work from a hand-off note first writes a line at its top: "Worked by: <session name>, since <date time>". If such a line is already there and that session is still open (`trident-status` counts open sessions; ask the user if unsure), stop and ask the user; never work the same note, trees or gate in parallel. Remove the line when leaving. "resume" in a fresh session means the project the user names; if none is named, ask which one.

## Local-Model Sessions (Ollama: qwen, gpt-oss, gemma)
- **Never push, rebuild or deploy**: A session running on a local model may read, edit, test and commit locally, but never runs `git push`, `push.sh`, `rebuild.sh`, `nixos-rebuild` or anything that changes the running system. It stops and reports; a Claude session or the user does that step.
- **Verify before claiming**: Read the actual result (log totals, the `.fail` file, `git status`) before saying anything passed, is green or works.
- **Keep the context small**: Pipe long output through `tail`/`head`; local context windows fill fast ("Prompt is too long").
- **GPU**: A local model fills the GPU; do not run one beside a trident gate unless the user says so (gate 305's three segfaults came from a full GPU).

## Usage Budget (trial for a move from Max to Pro, from 2026-12-17)
- **Wait by notification**: Wait for gates, CI and other long runs with one background task that reports when it ends. Never poll with repeated status checks or sleep loops: every check re-reads the whole conversation.
- **Read summaries, not logs**: For gate and test results read the totals, the `.fail` file and the failing lines (`tail`, `grep`), never whole logs.
- **One main session**: Run one main session at a time unless the user asks for parallel work. Start subagents only when they keep bulk reading out of the main session; they run on Sonnet (`CLAUDE_CODE_SUBAGENT_MODEL`).
- **Opus for thinking, Sonnet for doing**: The default model is `opusplan`: Opus in plan mode, Sonnet otherwise. Plan design, physics and hard bugs in plan mode; do routine fixes, tests, guides and docs outside it.
- **Search by structure**: To find code by shape (calls, definitions, classes), use `ast-grep run -p '<pattern>' -l python <dir>`; use `rg` for plain text. Read only the lines needed, not whole files.
- **Long pytest output**: A Claude Code hook (`NixOS/scripts/claude-test-output-hook.py`) prints only the failures and totals, and the path of the full log. Read parts of that log rather than running the tests again. `CLAUDE_FULL_TEST_OUTPUT=1` in front of a command turns it off.
- **Short memory index**: Keep each line in the memory index `MEMORY.md` under about 150 characters; hashes, gate and CI numbers go in the linked note.
- **LSP tool (Python)**: Works only in a session started in the project's own folder; from `~/Projects` it leaves out results in git-ignored folders such as trident-optics, so use `ast-grep` or `rg` there. The first query after start can be incomplete (indexing): repeat it, and check with `rg` before calling code unused. `pyrightconfig.json` turns type errors off on purpose; in trident-optics and Kraken-Optical-Simulator it is a local file, not in git.
