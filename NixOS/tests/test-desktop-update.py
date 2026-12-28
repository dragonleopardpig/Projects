"""Offline launcher checks. No real display, network, Nix store writes or user profile."""
import hashlib
import os
import subprocess as sp
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, sys.argv.pop(1))
import launch


def index(version, app="claude-desktop", arch="amd64"):
    return (f"Package: {app}\nArchitecture: {arch}\nVersion: {version}\n"
            f"Filename: pool/main/c/{app}/{app}_{version}_{arch}.deb\n"
            f"SHA256: {'f' * 64}\n\n").encode()


def release(data):
    return (f"Suite: stable\nSHA256:\n {hashlib.sha256(data).hexdigest()} "
            f" {len(data)} main/binary-amd64/Packages\n")


class Sources(unittest.TestCase):
    def test_newest_matching_version(self):
        packages = (index("10.3.1") + index("9.44.0") + index("11.1.0", arch="arm64")
                    + index("12.2.0", app="another") + index("../bad"))
        v, url, digest = launch.deb_release("claude-desktop", "repo", release(packages), packages)
        self.assertEqual(v, "10.3.1")
        self.assertEqual(url, "repo/pool/main/c/claude-desktop/claude-desktop_10.3.1_amd64.deb")
        self.assertEqual(digest, "f" * 64)

    def test_expired_or_tampered(self):
        data = index("3.2.1")
        expired = "Valid-Until: Fri, 01 Jan 2021 00:00:00 UTC\n"
        for metadata in (expired + release(data), release(index("3.2.2"))):
            with self.assertRaises(ValueError):
                launch.deb_release("claude-desktop", "repo", metadata, data)

    def test_signature_required_before_parsing(self):
        with patch.object(launch, "download"), patch.object(launch, "deb_release") as parse, \
                patch.object(sp, "run", side_effect=sp.CalledProcessError(1, "gpgv")) as verify:
            with self.assertRaises(sp.CalledProcessError):
                launch.latest("chatgpt", "/keys")
            self.assertEqual(verify.call_args.args[0][0], "gpgv")
            self.assertIn(Path("/keys/chatgpt.gpg"), verify.call_args.args[0])
            self.assertTrue(verify.call_args.kwargs["check"])
            parse.assert_not_called()

    def test_ide_host_and_hash(self):
        info = dict(url="https://edgedl.me.gvt1.com/edgedl/release2/abc/antigravity/stable/"
                        "2.10.0-123/linux-x64/Antigravity IDE.tar.gz", sha256hash="a" * 64)
        self.assertEqual(launch.ide_release(info)[0], "2.10.0")
        with self.assertRaises(ValueError):
            launch.ide_release(dict(info, url=info["url"].replace("gvt1.com", "example.com")))
        with self.assertRaises(ValueError):
            launch.ide_release(dict(info, sha256hash="bad"))


class Launcher(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state = Path(tmp.name) / "desktop-update/claude-desktop"
        self.state.mkdir(parents=True)
        self.old = Path("/nix/store/" + "a"*32 + "-claude-desktop-6.1.0")
        self.new = Path("/nix/store/" + "b"*32 + "-claude-desktop-20.0.0")
        self.cfg = dict(app="claude-desktop", keys="/keys", systemPackage=str(self.old),
                        tools="/tools", recipe="/recipe")
        self.enterContext(patch.dict(os.environ, XDG_STATE_HOME=tmp.name, XDG_CONFIG_HOME=tmp.name,
                                     WAYLAND_DISPLAY="test",
                                     DESKTOP_SYSTEM_PACKAGE="0"))
        self.enterContext(patch.object(os, "geteuid", return_value=1000))
        self.exec = self.enterContext(patch.object(os, "execv"))
        self.latest = self.enterContext(patch.object(launch, "latest", return_value=("20.0.0", "url", "hash")))
        self.build = self.enterContext(patch.object(launch, "build", return_value=self.new))
        self.args = ["--new-window", "a file"]

    def check_launch(self, package):
        launch.main(self.cfg, self.args)
        self.exec.assert_called_with(package / "bin/claude-desktop", ["claude-desktop", *self.args])

    def test_same_launch_and_throttle(self):
        self.check_launch(self.new)
        self.build.assert_called_once()
        launch.main(self.cfg, [])
        self.latest.assert_called_once()

    def test_browser_links_skip_checks_and_restarts(self):
        with patch.object(launch, "offer_restart") as restart:
            for app, scheme in (("claude-desktop", "claude"), ("chatgpt", "codex"),
                                ("antigravity-ide", "antigravity-ide")):
                args = ["--open-url", f"{scheme}://example/sign-in?test=a%20b&x=1"]
                launch.main(dict(self.cfg, app=app), args)
                self.exec.assert_called_with(self.old / "bin" / app, [app, *args])
            self.latest.assert_not_called()
            restart.assert_not_called()

    def test_recheck_after_five_minutes_and_ignore_legacy_cache(self):
        (self.state / "next-check").write_text(str(int(launch.time.time()) + 43200))
        self.check_launch(self.new)
        with patch.object(launch.time, "time", return_value=launch.time.time() + 301):
            self.check_launch(self.new)
        self.assertEqual(self.latest.call_count, 2)

    def test_cached_upgrade_and_newer_system(self):
        with patch.object(Path, "resolve", return_value=self.new), patch.object(os, "access", return_value=True):
            self.check_launch(self.new)
            self.build.assert_not_called()
            self.cfg["systemPackage"] = str(self.new).replace("20.0.0", "21.0.0")
            self.check_launch(Path(self.cfg["systemPackage"]))

    def test_offline(self):
        self.latest.side_effect = sp.TimeoutExpired("curl", 8)
        self.check_launch(self.old)
        self.check_launch(self.old)
        self.latest.assert_called_once()
        self.build.assert_not_called()

    def test_busy_or_version_query(self):
        with (self.state / "lock").open("a") as lock:
            launch.fcntl.flock(lock, launch.fcntl.LOCK_EX)
            self.check_launch(self.old)
        launch.main(self.cfg, ["--version"])
        with patch.dict(os.environ, DESKTOP_SYSTEM_PACKAGE="1"):
            self.check_launch(self.old)
        self.latest.assert_not_called()

    def test_cancel(self):
        self.build.return_value = None
        self.check_launch(self.old)
        self.build.assert_called_once()

    def test_profile_lock_requires_local_older_matching_executable(self):
        for app, (_, binary) in launch.TRAY_APPS.items():
            exe = f"/nix/store/{'b'*32}-{app}-6.1.0/lib/{app}/{binary}"
            lock = os.uname().nodename + "-123"
            with patch.object(os, "readlink", side_effect=[lock, exe]):
                self.assertEqual(launch.older_instance(app, self.new), (123, "6.1.0"))
            for values in ([lock, exe + "-other"], [lock, exe.replace("6.1.0", "20.0.0")],
                           [lock, exe.replace("6.1.0", "21.1.0")], ["another-host-123"]):
                with patch.object(os, "readlink", side_effect=values):
                    self.assertIsNone(launch.older_instance(app, self.new))

    def test_quit_action_matches_owner_and_visible_enabled_quit(self):
        replies = [
            [{"pid": 123, "name": ":1.1"}, {"pid": 456, "name": ":1.2"}],
            {"data": [":1.2/Other", ":1.1/StatusNotifierItem"]},
            {"data": "/Menu"},
            {"data": [1, [0, {}, [
                {"data": [3, {"label": {"data": "Restart Claude"}}, []]},
                {"data": [4, {"label": {"data": "Quit"}, "enabled": {"data": False}}, []]},
                {"data": [5, {"label": {"data": "Quit"}, "visible": {"data": False}}, []]},
                {"data": [9, {"label": {"data": "_Quit"}}, []]},
            ]]]},
        ]
        with patch.object(launch, "bus", side_effect=replies) as bus:
            command = launch.quit_action(123)
            self.assertEqual(bus.call_args_list[2].args[1:3], (":1.1", "/StatusNotifierItem"))
            self.assertEqual(command, ("call", ":1.1", "/Menu", "com.canonical.dbusmenu",
                                       "Event", "isvu", "9", "clicked", "i", "0", "0"))

    def test_old_instance_on_cached_launch(self):
        # A system rebuild can change the target even if no online check is due.
        self.cfg["systemPackage"] = str(self.new)
        (self.state / "next-check").write_text(str(int(launch.time.time()) + 60))
        with patch.object(launch, "older_instance", return_value=(123, "6.1.0")), \
                patch.object(os, "pidfd_open", return_value=51), patch.object(os, "close"), \
                patch.object(launch, "quit_action", return_value=("quit",)) as action, \
                patch.object(sp, "run") as prompt, patch.object(launch, "bus") as send, \
                patch.object(launch.select, "select", side_effect=[([], [], []), ([51], [], [])]) as wait:
            prompt.return_value.returncode = 1
            self.check_launch(self.new)
            send.assert_not_called()
            action.assert_not_called()
            prompt.return_value.returncode = 0
            self.check_launch(self.new)
            send.assert_called_once_with("quit")
            action.assert_called_once_with(123)
            wait.assert_called_with([51], [], [], 15)
            self.latest.assert_not_called()

    def test_changed_owner_and_separate_profile(self):
        with patch.object(launch, "older_instance", side_effect=[(123, "6.1.0"), None]), \
                patch.object(os, "pidfd_open", return_value=51), patch.object(os, "close"), \
                patch.object(launch, "quit_action", return_value=("quit",)) as action, \
                patch.object(sp, "run") as prompt, patch.object(launch, "bus") as send:
            prompt.return_value.returncode = 0
            launch.offer_restart("claude-desktop", self.new, ["--user-data-dir=/tmp/test"])
            launch.offer_restart("claude-desktop", self.new, [])
            prompt.assert_called_once()
            action.assert_not_called()
            send.assert_not_called()

    def test_failed_build(self):
        self.build.side_effect = ValueError("broken package")
        with patch.object(sp, "run") as notify:
            self.check_launch(self.old)
            self.assertEqual(notify.call_args.args[0][0], "notify-send")


if __name__ == "__main__":
    unittest.main()
