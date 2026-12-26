#!/usr/bin/env python3
"""Claude Code hook: keep long pytest output out of the conversation.

As a PreToolUse hook on Bash it reads the call on stdin. A command that runs
pytest, and does not already trim or redirect its output, is rewritten so the
full output goes to a log file and only a summary is printed. The exit status
and any `cd` are kept. Every other command is left alone.

`--summary LOG` prints that summary. Short output is printed whole.
CLAUDE_FULL_TEST_OUTPUT=1 in front of a command turns the rewrite off.
"""
import json
import os
import re
import shlex
import sys
import time
from pathlib import Path

LOGS = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "claude-test-logs"
KEEP_DAYS = 7
SHORT = 4000        # characters: at or under this, print everything
FAILURES = 6000     # characters of the FAILURES / ERRORS sections
SUMMARY = 4000      # characters of the final summary

# pytest where a command can stand: at the start, after a separator, or behind
# a wrapper (direnv exec, devenv shell --, uv run, timeout 60, bash -c '...').
PYTEST = re.compile(
    r"""(?:^|[;&|(\n]|\b(?:exec\s+\S+|uv\s+run|env|timeout\s+\S+|time|--)\s|-c\s+['"])\s*"""
    r"""(?:\w+=\S*\s+)*(?:\S*python[\d.]*\s+(?:-\w+\s+)*?-m\s+pytest|(?:[^\s'"]*/)?pytest)(?=[\s'"]|$)"""
)
TRIMMED = re.compile(r"\|\s*(?:tail|head|grep|rg|awk|sed|tee|wc)\b|(?<![0-9&])>>?\s*[^&\s]|&>")
# These would leave the shell before the summary is printed.
LEAVES = re.compile(r"(?:^|[;&|\n{(]\s*)(?:exit|exec|return)\b|\bset\s+-\w*e|&\s*$")


def rewrite(command):
    if "CLAUDE_FULL_TEST_OUTPUT=1" in command or not PYTEST.search(command):
        return None
    if TRIMMED.search(command) or LEAVES.search(command):
        return None
    LOGS.mkdir(parents=True, exist_ok=True)
    for old in LOGS.glob("*.log"):
        if old.stat().st_mtime < time.time() - KEEP_DAYS * 86400:
            old.unlink(missing_ok=True)
    log = LOGS / f"pytest-{time.strftime('%m%d-%H%M%S')}-{os.getpid()}.log"
    quoted = shlex.quote(str(log))
    return (
        f"echo {shlex.quote(f'Full output: {log}')}\n"
        f"{{ {command}\n}} >{quoted} 2>&1\n"
        f"__test_rc=$?\n"
        f"{shlex.quote(sys.executable)} {shlex.quote(os.path.abspath(__file__))} --summary {quoted}\n"
        f"(exit $__test_rc)"
    )


def clip(text, limit):
    if len(text) <= limit:
        return text
    half = limit // 2
    return f"{text[:half]}\n[... {len(text) - limit} characters left out, see the full log ...]\n{text[-half:]}"


def summary(text):
    text = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", text)
    if len(text) <= SHORT:
        return text
    parts = []
    failures = re.search(r"^=+ (?:FAILURES|ERRORS) =+$", text, re.M)
    end = re.search(r"^=+ short test summary info =+$", text, re.M)
    if failures:
        stop = end.start() if end and end.start() > failures.start() else len(text)
        parts.append(clip(text[failures.start():stop], FAILURES))
    if end:
        parts.append(clip(text[end.start():], SUMMARY))
    else:
        parts.append(clip("\n".join(text.splitlines()[-25:]), SUMMARY))
    return "\n".join(parts)


def main():
    if sys.argv[1:2] == ["--summary"]:
        print(summary(Path(sys.argv[2]).read_text(errors="replace")).rstrip())
        return
    call = json.load(sys.stdin)
    tool_input = call.get("tool_input") or {}
    if call.get("tool_name") != "Bash":
        return
    command = rewrite(tool_input.get("command") or "")
    if command:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "updatedInput": {**tool_input, "command": command},
        }}))


if __name__ == "__main__":
    main()
