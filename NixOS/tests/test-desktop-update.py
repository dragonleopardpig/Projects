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
        self.enterContext(patch.dict(os.environ, XDG_STATE_HOME=tmp.name, WAYLAND_DISPLAY="test",
                                     DESKTOP_SYSTEM_PACKAGE="0"))
        self.enterContext(patch.object(os, "geteuid", return_value=1000))
        self.exec = self.enterContext(patch.object(os, "execv"))
        self.latest = self.enterContext(patch.object(launch, "latest", return_value=("20.0.0", "url", "hash")))
        self.build = self.enterContext(patch.object(launch, "build", return_value=self.new))
        self.args = ["claude://code/new?source=menu&x=2", "a file"]

    def check_launch(self, package):
        launch.main(self.cfg, self.args)
        self.exec.assert_called_with(package / "bin/claude-desktop", ["claude-desktop", *self.args])

    def test_same_launch_and_throttle(self):
        self.check_launch(self.new)
        self.build.assert_called_once()
        launch.main(self.cfg, [])
        self.latest.assert_called_once()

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

    def test_failed_build(self):
        self.build.side_effect = ValueError("broken package")
        with patch.object(sp, "run") as notify:
            self.check_launch(self.old)
            self.assertEqual(notify.call_args.args[0][0], "notify-send")


if __name__ == "__main__":
    unittest.main()
