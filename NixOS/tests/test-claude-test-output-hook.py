"""Tests for scripts/claude-test-output-hook.py (run: python3 tests/test-claude-test-output-hook.py)."""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(os.environ.get("HOOK_SCRIPT") or Path(__file__).parents[1] / "scripts/claude-test-output-hook.py")
spec = importlib.util.spec_from_file_location("hook", SCRIPT)
hook = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hook)


class Hook(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        hook.LOGS = Path(self.tmp.name)

    def test_which_commands_are_rewritten(self):
        for command in ("pytest", "python -m pytest tests -q", "cd x && pytest -k a", "A=1 .venv/bin/pytest",
                        "direnv exec . python -m pytest", "timeout 60 pytest", "direnv exec . bash -c 'pytest -q'",
                        "pytest -q 2>&1", "uv run pytest"):
            self.assertIsNotNone(hook.rewrite(command), command)
        for command in ("ls", "grep pytest file", "git commit -m 'run pytest'", "pytest | tail -5", "pytest > log",
                        "pytest &> log", "set -e; pytest", "pytest; exit 1", "CLAUDE_FULL_TEST_OUTPUT=1 pytest",
                        "cat pytest.ini", "pip install pytest-xdist"):
            self.assertIsNone(hook.rewrite(command), command)

    def run_fake(self, body, tail=""):
        fake = Path(self.tmp.name) / "pytest"
        fake.write_text(f"#!{sys.executable}\n{body}")
        fake.chmod(0o755)
        command = hook.rewrite(f"cd /; {fake} -q")
        return subprocess.run(["bash", "-c", command + tail], capture_output=True, text=True)

    def test_failure_status_directory_and_summary(self):
        done = self.run_fake(
            "import sys\n"
            "print('noise\\n' * 5000)\n"
            "print('=== FAILURES ===\\nassert 1 == 2\\n=== short test summary info ===\\nFAILED a::b\\n1 failed')\n"
            "print('on stderr', file=sys.stderr); sys.exit(3)\n", "\necho rc=$?; pwd")
        self.assertIn("assert 1 == 2", done.stdout)
        self.assertIn("FAILED a::b", done.stdout)
        self.assertTrue(done.stdout.endswith("rc=3\n/\n"), done.stdout[-200:])
        self.assertNotIn("noise", done.stdout)
        log = Path(done.stdout.split("Full output: ")[1].splitlines()[0])
        self.assertEqual(log.read_text().count("noise"), 5000)

    def test_short_output_is_whole(self):
        done = self.run_fake("print('2 passed')\n")
        self.assertEqual((done.returncode, done.stdout.splitlines()[-1]), (0, "2 passed"))

    def test_other_input_fields_are_kept(self):
        call = {"tool_name": "Bash", "tool_input": {"command": "pytest", "timeout": 9}}
        done = subprocess.run([sys.executable, SCRIPT], input=json.dumps(call), capture_output=True, text=True,
                              env={**os.environ, "XDG_CACHE_HOME": self.tmp.name})
        self.assertEqual(json.loads(done.stdout)["hookSpecificOutput"]["updatedInput"]["timeout"], 9)


if __name__ == "__main__":
    unittest.main()
