#!/usr/bin/env python3
"""Tests for launch-guard.py: python3 test-launch-guard.py path/to/launch-guard.py"""

from __future__ import annotations

import importlib.util
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

SCRIPT = Path(sys.argv[1]).resolve()
spec = importlib.util.spec_from_file_location("launch_guard", SCRIPT)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

assert guard.app_name(["x11-run", "/nix/store/x-gparted/bin/gparted", "%f"]) == "gparted"
assert guard.app_name(["env", "FOO=1", "/bin/.foo-wrapped"]) == "foo"
assert guard.app_name(["kitty", "-e", "btop"]) == "kitty"
assert guard.is_quiet(0) and guard.is_quiet(-15) and guard.is_quiet(143) and guard.is_quiet(130)
assert not guard.is_quiet(1) and not guard.is_quiet(127) and not guard.is_quiet(-11) and not guard.is_quiet(139)
assert guard.describe(-11) == "killed by SIGSEGV" and guard.describe(127) == "exit code 127"


def executable(path: Path, text: str) -> str:
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    return str(path)


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    calls = root / "calls"
    env = dict(
        os.environ,
        LAUNCH_GUARD_DIR=str(root / "reports"),
        # Fake notify-send: records its arguments, answers with $ACTION.
        LAUNCH_GUARD_NOTIFY=executable(
            root / "notify", f'#!/bin/sh\nprintf "notify %s\\n" "$*" >> {calls}\necho "$ACTION"\n'
        ),
        LAUNCH_GUARD_TERMINAL=executable(
            root / "term", f'#!/bin/sh\nprintf "term %s\\n" "$*" >> {calls}\n'
        ),
        LAUNCH_GUARD_AGENT="/fake/agent-status",
        LAUNCH_GUARD_WORKDIR=str(root),
    )

    def launch(*argv: str, action: str = "") -> int:
        calls.write_text("")
        return subprocess.run(
            [sys.executable, str(SCRIPT), *argv], env=dict(env, ACTION=action), capture_output=True
        ).returncode

    # Success and user-closed apps: silent, no report.
    assert launch("sh", "-c", "echo fine") == 0
    assert launch("sh", "-c", "kill -TERM $$") == 143
    assert calls.read_text() == "" and not (root / "reports").exists()

    # Failure, notification dismissed: report written, no agent.
    assert launch("sh", "-c", "echo pkexec must be setuid root >&2; exit 127") == 127
    log = calls.read_text()
    assert "notify " in log and "sh failed (exit code 127)" in log and "pkexec must be setuid root" in log, log
    assert "term " not in log
    reports = list((root / "reports").iterdir())
    assert len(reports) == 1 and "pkexec must be setuid root" in reports[0].read_text()

    # Failure, "Ask agent" chosen: agent terminal with the report as prompt.
    assert launch("sh", "-c", "echo boom; exit 3", action="agent") == 3
    log = calls.read_text()
    assert "term --class kitty-agent -d " + str(root) + ' -e /fake/agent-status --settings {"toolPermission":"request-review"} -i ' in log, log
    assert "boom" in log and "exit code 3" in log

    # Missing program: reported as 127.
    assert launch("/nonexistent/app") == 127
    assert "command not found" in calls.read_text()

    # A daemonised child holding the pipe does not hold up the report.
    assert launch("sh", "-c", "sleep 30 & exit 5") == 5

print("launch-guard: ok")
