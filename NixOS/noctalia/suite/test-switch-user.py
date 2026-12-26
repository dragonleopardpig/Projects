#!/usr/bin/env python3
"""Unit tests for switch-user.py (Switch User above Logout, and the one-desktop-per-user guard)."""

import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import unittest

script = Path(sys.argv.pop(1)) if len(sys.argv) > 1 else Path(__file__).with_name("switch-user.py")
spec = importlib.util.spec_from_file_location("switch_user", script)
su = importlib.util.module_from_spec(spec)
spec.loader.exec_module(su)


def session(sid, name, vt, cls="user", state="active", seat="seat0", kind="wayland", remote="no", locked="no"):
    return {"Id": sid, "Name": name, "User": str(os.getuid()), "Seat": seat, "VTNr": str(vt), "Class": cls,
            "Type": kind, "State": state, "Remote": remote, "LockedHint": locked, "Service": "greetd"}


class FakeSystem:
    """loginctl, busctl, noctalia and notify-send, recorded."""

    def __init__(self, sessions, lock_ok=True, lock_sets_hint=True, switch_ok=True):
        self.sessions = {s["Id"]: dict(s) for s in sessions}
        self.lock_ok = lock_ok
        self.lock_sets_hint = lock_sets_hint
        self.switch_ok = switch_ok
        self.caller = None
        self.activate_ok = True
        self.activate_now = True
        self.unlock_ok = True
        self.calls = []

    def done(self, out="", rc=0):
        return subprocess.CompletedProcess([], rc, out, "")

    def __call__(self, cmd):
        self.calls.append(cmd)
        if cmd[:2] == ["loginctl", "list-sessions"]:
            return self.done("".join(f"{sid} 1000 x seat0 1 user tty1 no -\n" for sid in self.sessions))
        if cmd[:2] == ["loginctl", "show-session"]:
            sid = self.caller if cmd[2] == "self" else cmd[2]
            if sid not in self.sessions:
                return self.done(rc=1)
            props = self.sessions[sid]
            wanted = [cmd[i + 1] for i, a in enumerate(cmd) if a == "-p"]
            return self.done("".join(f"{k}={props[k]}\n" for k in wanted))
        if cmd[:4] == ["noctalia", "msg", "session", "lock"]:
            if self.lock_ok and self.lock_sets_hint:
                for s in self.sessions.values():
                    if s["Class"] == "user" and s["State"] == "active":
                        s["LockedHint"] = "yes"
            return self.done("ok\n" if self.lock_ok else "error: lock screen unavailable\n")
        if cmd[:2] == ["loginctl", "lock-session"]:
            self.sessions[cmd[2]]["LockedHint"] = "yes"
            return self.done()
        if cmd[:2] == ["loginctl", "activate"]:
            if not self.activate_ok:
                return self.done(rc=1)
            if self.activate_now:
                self.sessions[cmd[2]]["State"] = "active"
            return self.done()
        if cmd[:2] == ["loginctl", "unlock-session"]:
            if not self.unlock_ok:
                return self.done(rc=1)
            self.sessions[cmd[2]]["LockedHint"] = "no"
            return self.done()
        if cmd[0] == "busctl":
            return self.done(rc=0 if self.switch_ok else 1)
        if cmd[0] == "notify-send":
            return self.done()
        raise AssertionError(f"unexpected command {cmd}")

    def switched_to(self):
        return [int(c[-1]) for c in self.calls if c[0] == "busctl"]

    def unlocks(self):
        return [c[2] for c in self.calls if c[:2] == ["loginctl", "unlock-session"]]

    def notes(self):
        return [c[-1] for c in self.calls if c[0] == "notify-send"]

    def index(self, prefix):
        return next(i for i, c in enumerate(self.calls) if c[:len(prefix)] == prefix)


def tty(n):
    return lambda: f"tty{n}\n"


def no_sleep(_):
    pass


class SwitchTests(unittest.TestCase):
    def test_first_free_login_screen_after_locking(self):
        fake = FakeSystem([session("7", "thinky", 1), session("4", "thinky", 0, cls="manager", seat="")])
        self.assertEqual(su.do_switch([1, 2, 3], fake, tty(1), no_sleep), 0)
        self.assertEqual(fake.switched_to(), [2])
        # Locked (and the lock seen through logind) before the VT changes.
        self.assertLess(fake.index(["noctalia", "msg", "session", "lock"]), fake.index(["busctl"]))
        self.assertEqual(fake.sessions["7"]["LockedHint"], "yes")
        self.assertEqual(fake.notes(), [])

    def test_skips_vts_with_a_desktop(self):
        fake = FakeSystem([session("7", "thinky", 1), session("9", "guest", 2)])
        su.do_switch([1, 2, 3], fake, tty(1), no_sleep)
        self.assertEqual(fake.switched_to(), [3])

    def test_from_a_later_vt_back_to_a_free_first_one(self):
        fake = FakeSystem([session("9", "guest", 2), session("3", "greeter", 1, cls="greeter")])
        su.do_switch([1, 2, 3], fake, tty(2), no_sleep)
        self.assertEqual(fake.switched_to(), [1])

    def test_closing_greeter_ssh_and_manager_sessions_do_not_hold_a_vt(self):
        fake = FakeSystem([
            session("7", "thinky", 1),
            session("5", "chx", 2, state="closing"),
            session("c1", "thinky", 0, seat="", kind="tty", remote="yes"),
            session("g", "greeter", 3, cls="greeter"),
        ])
        su.do_switch([1, 2, 3], fake, tty(1), no_sleep)
        self.assertEqual(fake.switched_to(), [2])

    def test_every_screen_taken_goes_to_the_next_session(self):
        fake = FakeSystem([session("7", "thinky", 1), session("8", "chx", 2), session("9", "guest", 3, locked="yes")])
        su.do_switch([1, 2, 3], fake, tty(2), no_sleep)
        self.assertEqual(fake.switched_to(), [3])
        self.assertEqual(fake.unlocks(), [])
        self.assertTrue(any("in use" in n for n in fake.notes()))
        fake = FakeSystem([session("7", "thinky", 1), session("8", "chx", 2), session("9", "guest", 3)])
        su.do_switch([1, 2, 3], fake, tty(3), no_sleep)
        self.assertEqual(fake.switched_to(), [1])

    def test_lock_falls_back_to_logind_when_the_shell_refuses(self):
        fake = FakeSystem([session("7", "thinky", 1)], lock_ok=False)
        su.do_switch([1, 2, 3], fake, tty(1), no_sleep)
        self.assertIn(["loginctl", "lock-session", "7"], fake.calls)
        self.assertEqual(fake.switched_to(), [2])

    def test_lock_wait_is_bounded(self):
        fake = FakeSystem([session("7", "thinky", 1)], lock_sets_hint=False)
        slept = []
        su.do_switch([1, 2, 3], fake, tty(1), slept.append)
        self.assertLessEqual(sum(slept), 5.5)

    def test_no_switch_when_the_screen_does_not_lock(self):
        fake = FakeSystem([session("7", "thinky", 1)], lock_sets_hint=False)
        self.assertEqual(su.do_switch([1, 2, 3], fake, tty(1), no_sleep), 1)
        self.assertEqual(fake.switched_to(), [])
        self.assertTrue(any("did not lock" in n for n in fake.notes()))

    def test_failed_switch_is_reported(self):
        fake = FakeSystem([session("7", "thinky", 1)], switch_ok=False)
        self.assertEqual(su.do_switch([1, 2, 3], fake, tty(1), no_sleep), 1)
        self.assertTrue(any("Could not" in n for n in fake.notes()))

    def test_single_vt_has_nowhere_to_go(self):
        fake = FakeSystem([session("7", "thinky", 1)])
        self.assertEqual(su.do_switch([1], fake, tty(1), no_sleep), 1)
        self.assertEqual(fake.switched_to(), [])

    def test_active_vt_parsing(self):
        self.assertEqual(su.active_vt(tty(2)), 2)
        self.assertEqual(su.active_vt(lambda: "garbage"), 0)


class GuardTests(unittest.TestCase):
    env = {"XDG_SESSION_ID": "12", "USER": "thinky"}

    def returning_login(self):
        fake = FakeSystem([session("6", "chx", 3, state="online", locked="yes"),
                           session("7", "thinky", 1, state="online", locked="yes"),
                           session("12", "thinky", 2)])
        fake.caller = "12"
        return fake

    def test_greetd_login_unlocks_only_own_desktop_after_activation(self):
        fake = self.returning_login()
        fake.activate_now = False

        def finish_activation(_):
            self.assertEqual(fake.unlocks(), [])
            fake.sessions["7"]["State"] = "active"

        self.assertEqual(su.do_guard(fake, self.env, finish_activation), 3)
        self.assertIn(["loginctl", "activate", "7"], fake.calls)
        self.assertEqual(fake.unlocks(), ["7"])
        self.assertIn(["loginctl", "unlock-session", "7", "--no-ask-password"], fake.calls)
        self.assertEqual(fake.sessions["7"]["LockedHint"], "no")
        self.assertEqual(fake.sessions["6"]["LockedHint"], "yes")

    def test_no_unlock_without_an_active_local_greetd_user_session(self):
        for changes in ({"Service": "login"}, {"Class": "greeter"}, {"Remote": "yes"},
                        {"State": "online"}, {"Seat": "seat1"}, {"VTNr": "1"},
                        {"LockedHint": "yes"}, {"User": str(os.getuid() + 1)}):
            with self.subTest(changes=changes):
                fake = self.returning_login()
                fake.sessions["12"].update(changes)
                self.assertEqual(su.do_guard(fake, self.env, no_sleep), 3)
                self.assertEqual(fake.unlocks(), [])

    def test_environment_alone_cannot_authorize_unlock(self):
        for caller in (None, "6", "7"):
            with self.subTest(caller=caller):
                fake = self.returning_login()
                fake.caller = caller
                self.assertEqual(su.do_guard(fake, self.env, no_sleep), 3)
                self.assertEqual(fake.unlocks(), [])

    def test_matching_name_cannot_redirect_to_another_uid(self):
        fake = self.returning_login()
        fake.sessions["7"]["User"] = str(os.getuid() + 1)
        self.assertEqual(su.do_guard(fake, self.env), 0)
        self.assertFalse(any(c[:2] == ["loginctl", "activate"] for c in fake.calls))
        self.assertEqual(fake.unlocks(), [])

    def test_no_unlock_if_activation_fails_or_stays_in_background(self):
        for success in (False, True):
            with self.subTest(success=success):
                fake = self.returning_login()
                fake.activate_ok = success
                fake.activate_now = False
                self.assertEqual(su.do_guard(fake, self.env, no_sleep), 3)
                self.assertEqual(fake.unlocks(), [])

    def test_failed_unlock_leaves_locker_in_place_without_a_second_desktop(self):
        fake = self.returning_login()
        fake.unlock_ok = False
        self.assertEqual(su.do_guard(fake, self.env, no_sleep), 3)
        self.assertEqual(fake.unlocks(), ["7"])
        self.assertEqual(fake.sessions["7"]["LockedHint"], "yes")

    def test_second_login_of_a_user_goes_to_the_running_desktop(self):
        fake = self.returning_login()
        fake.sessions["7"]["LockedHint"] = "no"
        rc = su.do_guard(fake, self.env)
        self.assertEqual(rc, 3)
        self.assertIn(["loginctl", "activate", "7"], fake.calls)
        self.assertEqual(fake.unlocks(), [])

    def test_first_login_starts_the_desktop(self):
        fake = FakeSystem([session("7", "thinky", 1), session("12", "guest", 2)])
        self.assertEqual(su.do_guard(fake, {"XDG_SESSION_ID": "12", "USER": "guest"}), 0)
        self.assertFalse(any(c[:2] == ["loginctl", "activate"] for c in fake.calls))

    def test_ssh_tty_and_closing_sessions_do_not_count(self):
        fake = FakeSystem([
            session("c1", "thinky", 0, seat="", kind="tty", remote="yes"),
            session("5", "thinky", 3, state="closing"),
            session("6", "thinky", 4, kind="tty"),
            session("12", "thinky", 1),
        ])
        self.assertEqual(su.do_guard(fake, {"XDG_SESSION_ID": "12", "USER": "thinky"}), 0)


class MainTests(unittest.TestCase):
    def test_missing_command_is_a_failed_command(self):
        result = su.run(["/nonexistent/noctalia-switch-user-test"])
        self.assertEqual(result.returncode, 127)

    def test_vts_option(self):
        seen = {}
        original = su.do_switch
        su.do_switch = lambda vts: seen.setdefault("vts", vts) and 0
        try:
            su.main(["--vts", "1,2,3", "switch"])
        finally:
            su.do_switch = original
        self.assertEqual(seen["vts"], [1, 2, 3])


if __name__ == "__main__":
    unittest.main()
