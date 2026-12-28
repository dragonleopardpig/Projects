"""Check stable desktop releases, build with the installed Nix recipe and exec."""
import fcntl
import hashlib
import json
import os
import re
import subprocess as sp
import sys
import tempfile
import time
from email.utils import parsedate_to_datetime
from pathlib import Path

REPOS = {
    "claude-desktop": "https://downloads.claude.ai/claude-desktop/apt/stable",
    "chatgpt": "https://persistent.oaistatic.com/codex-app-prod/linux/deb",
}
TITLES = {"claude-desktop": "Claude", "chatgpt": "Codex", "antigravity-ide": "Antigravity IDE"}
IDE_FEED = ("https://antigravity-ide-auto-updater-974169037036.us-central1.run.app"
            "/api/update/linux-x64/stable/latest")
VERSION = r"[0-9]{1,10}(?:\.[0-9]{1,10}){2}"
SHA256 = r"[0-9a-f]{64}"


def numeric(version):
    return tuple(map(int, version.split(".")))


def download(files):
    # Bound the whole check even on a flaky connection. Never read ~/.curlrc.
    cmd = ["curl", "-q", "-fsS", "--parallel", "--fail-early", "--max-time", "6",
           "--connect-timeout", "3", "--max-filesize", "4194304", "--proto", "=https"]
    for path, url in files.items():
        cmd.extend(["-o", path, url])
    sp.run(cmd, check=True, timeout=8)


def deb_release(app, repo, release, packages):
    # The caller verified the detached signature on Release. Authenticate the
    # exact Packages bytes before trusting a version or binary hash.
    if not re.search(r"^Suite: stable$", release, re.M):
        raise ValueError("unexpected repository")
    expires = re.search(r"^Valid-Until: (.+)$", release, re.M)
    if expires and parsedate_to_datetime(expires[1]).timestamp() <= time.time():
        raise ValueError("expired release")
    digest = hashlib.sha256(packages).hexdigest()
    if not re.search(rf"^ +{digest} +{len(packages)} +main/binary-amd64/Packages$", release, re.M):
        raise ValueError("package index hash mismatch")

    candidates = []
    for block in packages.decode().split("\n\n"):
        fields = dict(re.findall(r"^([\w-]+): (.+)$", block, re.M))
        if fields.get("Package") != app or fields.get("Architecture") != "amd64":
            continue
        version = fields["Version"]
        filename = f"pool/main/c/{app}/{app}_{version}_amd64.deb"
        if (re.fullmatch(VERSION, version) and fields["Filename"] == filename
                and re.fullmatch(SHA256, fields["SHA256"])):
            candidates.append((version, f"{repo}/{filename}", fields["SHA256"]))
    return max(candidates, key=lambda row: numeric(row[0]))


def ide_release(info):
    # Same official HTTPS manifest and tarball as nixpkgs' update.js.
    url = info["url"].replace(" ", "%20")
    match = re.fullmatch(
        rf"https://edgedl\.me\.gvt1\.com/edgedl/release2/[a-z0-9]+/antigravity/stable/"
        rf"({VERSION})-[0-9]+/linux-x64/Antigravity%20IDE\.tar\.gz", url)
    if not match or not re.fullmatch(SHA256, info["sha256hash"]):
        raise ValueError("unexpected Antigravity IDE release")
    return match[1], url, info["sha256hash"]


def latest(app, keys):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        if app == "antigravity-ide":
            download({root / "manifest": IDE_FEED})
            return ide_release(json.loads((root / "manifest").read_bytes()))
        repo = REPOS[app]
        base = repo + "/dists/stable"
        release, signature, packages = root / "Release", root / "Release.gpg", root / "Packages"
        download({release: base + "/Release", signature: base + "/Release.gpg",
                  packages: base + "/main/binary-amd64/Packages"})
        sp.run(["gpgv", "--homedir", root, "--keyring", Path(keys) / f"{app}.gpg",
                signature, release], check=True, timeout=5, stderr=sp.PIPE)
        return deb_release(app, repo, release.read_text(), packages.read_bytes())


def version_of(package):
    return package.name.rsplit("-", 1)[-1]


def installed(app, state, system):
    try:
        package = (state / "current").resolve(strict=True)
        if (package.parent == Path("/nix/store")
                and re.fullmatch(rf"[a-z0-9]{{32}}-{app}-{VERSION}", package.name)
                and numeric(version_of(package)) > numeric(version_of(system))
                and os.access(package / "bin" / app, os.X_OK)):
            return package
    except (OSError, RuntimeError):
        pass
    return system


def build(cfg, state, version, url, sha256):
    app = cfg["app"]
    # nix-build registers its output link as a GC root. Keep its name stable,
    # alternating slots so a failed build cannot invalidate the active root.
    current = state / "current"
    slot = "b" if current.is_symlink() and os.readlink(current) == "a" else "a"
    output = state / slot
    cmd = ["nix-build", cfg["recipe"], "--out-link", output, "--argstr", "version", version,
           "--argstr", "url", url, "--argstr", "sha256", sha256]
    with (state / "build.log").open("w") as log, sp.Popen(cmd, stdout=sp.PIPE, stderr=log) as proc:
        try:
            # EOF closes the progress window. Dismissing it skips this update.
            dialog = sp.run(["zenity", "--progress", "--pulsate", "--auto-close",
                             "--title", f"Updating {TITLES[app]}",
                             "--text", f"Installing {TITLES[app]} {version} with Nix…",
                             "--cancel-label", "Open installed version"],
                            stdin=proc.stdout, timeout=600)
            if dialog.returncode:
                return None
            if proc.wait(timeout=5):
                raise ValueError(f"Nix build failed, see {log.name}")
        finally:
            if proc.poll() is None:
                proc.kill()

    package = output.resolve(strict=True)
    if version_of(package) != version or not os.access(package / "bin" / app, os.X_OK):
        raise ValueError("unexpected build output")
    if app == "antigravity-ide":
        # --version reports the VS Code base version, not the IDE release.
        product = package / "lib/antigravity-ide/resources/app/product.json"
        if json.loads(product.read_text())["ideVersion"] != version:
            raise ValueError("wrong Antigravity IDE version")
    pending = state / "pending"
    pending.unlink(missing_ok=True)
    pending.symlink_to(slot)
    pending.replace(current)
    return package


def update(cfg, state, system):
    app = cfg["app"]
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (state / "lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return installed(app, state, system)
        package = installed(app, state, system)
        stamp = state / "next-check"
        now = int(time.time())
        if stamp.exists():
            when = stamp.read_text().strip()
            if when.isdecimal() and now < int(when) <= now + 43200:
                return package
        stamp.write_text(str(now + 1800))  # Retry failures or skips after 30 minutes.
        release = latest(app, cfg["keys"])
        if numeric(release[0]) > numeric(version_of(package)):
            try:
                candidate = build(cfg, state, *release)
            except (OSError, ValueError, KeyError, TypeError, sp.SubprocessError):
                sp.run(["notify-send", f"{TITLES[app]} update failed",
                        f"Opening {version_of(package)}. See {state / 'build.log'}."], timeout=3)
                raise
            if not candidate:
                return package
            package = candidate
        stamp.write_text(str(now + 43200))
        return package


def main(cfg, args):
    app, system = cfg["app"], Path(cfg["systemPackage"])
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "desktop-update" / app
    package = system
    if os.environ.get("DESKTOP_SYSTEM_PACKAGE") != "1" and os.geteuid() != 0:
        package = installed(app, state, system)
        if (os.environ.get("WAYLAND_DISPLAY") or os.environ.get("DISPLAY")) and not any(
                flag in args for flag in ("--version", "-v", "--help", "-h")):
            path = os.environ.get("PATH", "")
            try:
                os.environ["PATH"] = cfg["tools"] + ":" + path
                package = update(cfg, state, system)
            except (OSError, ValueError, KeyError, TypeError, sp.SubprocessError) as exc:
                print(f"{app} update skipped: {exc}", file=sys.stderr)
            finally:
                os.environ["PATH"] = path
    os.execv(package / "bin" / app, [app, *args])


if __name__ == "__main__":
    main(json.loads(Path(sys.argv[1]).read_text()), sys.argv[2:])
