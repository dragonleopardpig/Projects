#!/usr/bin/env python3
"""Unit tests for Noctalia display cycle logic."""

import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import unittest

script = Path(sys.argv.pop(1)) if len(sys.argv) > 1 else Path(__file__).with_name("display-cycle.py")
spec = importlib.util.spec_from_file_location("display_cycle", script)
cycle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cycle)


class DisplayCycleTests(unittest.TestCase):
    def setUp(self):
        self.asus_external = {
            "name": "HDMI-A-1",
            "config_name": "ASUSTek COMPUTER INC VP327Q W2LMMU003887 ",
            "enabled": True,
            "focused": True,
            "scale": 1.25,
            "modes": [{"width": 3840, "height": 2160, "preferred": True}],
        }
        self.tianma_internal = {
            "name": "eDP-1",
            "config_name": "Tianma Microelectronics Ltd. TL160ADMP26 Unknown",
            "enabled": False,
            "focused": False,
            "scale": 1.0,
            "modes": [{"width": 2560, "height": 1600, "preferred": True}],
        }

    def test_single_display_toggles_panel(self):
        self.tianma_internal["enabled"] = True
        action, _, _ = cycle.calculate_next_state(
            [self.tianma_internal], lid_closed=False, existing_sections={}
        )
        self.assertEqual(action, "toggle_panel")

    def test_lid_closed_prevents_cycling_to_laptop(self):
        action, _, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=True,
            existing_sections={},
        )
        self.assertEqual(action, "lid_closed_warning")
        self.assertIn("Laptop lid is closed", msg)

    def test_cycle_from_external_to_laptop_when_lid_open(self):
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={"ASUSTek COMPUTER INC VP327Q W2LMMU003887 ": {"scale": 1.25}},
        )
        self.assertEqual(action, "apply")
        self.assertEqual(msg, "Laptop display")
        self.assertTrue(sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "].get("enabled") is False)
        self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])
        self.assertEqual(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"]["position"], [0, 0])

    def test_cycle_from_laptop_to_duplicate(self):
        # Win+P order: Laptop only -> Duplicate, laid out as Extend
        self.asus_external["enabled"] = False
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
        )
        self.assertEqual(action, "duplicate")
        self.assertEqual(msg, "Duplicate displays")
        self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])
        self.assertEqual(sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "]["position"], [0, 0])
        # External at its native 3840x2160 and scale 1, so internal is at [0, 2160]
        self.assertEqual(sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "]["scale"], 1.0)
        self.assertEqual(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"]["position"], [0, 2160])

    def test_cycle_from_duplicate_to_extend(self):
        # Both screens on + a mirror running = Duplicate; next is Extend
        self.asus_external["enabled"] = True
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
            mirroring=True,
        )
        self.assertEqual((action, msg), ("apply", "Extend displays"))
        self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])
        self.assertEqual(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"]["position"], [0, 1728])

    def test_explicit_duplicate_requested(self):
        for req in ("duplicate", "mirror"):
            action, _, msg = cycle.calculate_next_state(
                [self.asus_external, self.tianma_internal],
                lid_closed=False,
                existing_sections={},
                requested_mode=req,
            )
            self.assertEqual((action, msg), ("duplicate", "Duplicate displays"))

    def test_duplicate_not_offered_with_lid_closed(self):
        # Lid shut: the panel is off, so there is nothing to duplicate
        self.asus_external["enabled"] = True
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=True,
            existing_sections={},
            requested_mode="duplicate",
            mirroring=True,
        )
        self.assertEqual(action, "apply")
        self.assertIn("Laptop lid is closed", msg)
        self.assertIs(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"].get("enabled"), False)

    def test_relayout_keeps_duplicate(self):
        self.asus_external["enabled"] = True
        self.tianma_internal["enabled"] = True
        action, _, _ = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
            requested_mode="relayout",
            mirroring=True,
        )
        self.assertEqual(action, "none")

    def test_render_mirror_rules(self):
        rendered = cycle.render_mirror_rules(["HDMI-A-1", "DP-2"])
        rules = cycle.tomllib.loads(rendered)["window_rule"]
        self.assertEqual(len(rules), 2)
        self.assertEqual(rules[0]["default_output"], "HDMI-A-1")
        self.assertIs(rules[0]["default_focused"], False)
        title_re = rules[0]["match"]["title"]
        self.assertRegex(cycle.mirror_title("HDMI-A-1"), title_re)
        self.assertNotRegex(cycle.mirror_title("HDMI-A-10"), title_re)
        # Only regex metacharacters are escaped (Umbriel's Rust regex rejects "\ ")
        self.assertEqual(title_re, "^Duplicate display on HDMI-A-1$")
        self.assertEqual(cycle.regex_literal("a.b(c)"), r"a\.b\(c\)")
        self.assertEqual(rules[1]["default_output"], "DP-2")

    def test_mirror_should_stop(self):
        on = lambda name: {"name": name, "enabled": True}
        off = lambda name: {"name": name, "enabled": False}
        self.assertFalse(cycle.mirror_should_stop([on("eDP-1"), on("HDMI-A-1")], "eDP-1", "HDMI-A-1"))
        self.assertTrue(cycle.mirror_should_stop([on("eDP-1")], "eDP-1", "HDMI-A-1"))  # unplugged
        self.assertTrue(cycle.mirror_should_stop([off("eDP-1"), on("HDMI-A-1")], "eDP-1", "HDMI-A-1"))  # lid shut
        self.assertTrue(cycle.mirror_should_stop([], "eDP-1", "HDMI-A-1"))

    def asus_modes(self):
        # The ASUS VP327Q's real list (12-14): 16:9 modes plus two 16:10 ones
        return [
            {"width": 3840, "height": 2160, "refresh_mhz": 60000, "preferred": True, "current": True},
            {"width": 2560, "height": 1440, "refresh_mhz": 59951},
            {"width": 1920, "height": 1080, "refresh_mhz": 60000},
            {"width": 1680, "height": 1050, "refresh_mhz": 59954},
            {"width": 1440, "height": 900, "refresh_mhz": 59901},
        ]

    def test_highest_mode(self):
        # USER 12-14: the TV at its highest resolution
        self.asus_external["modes"] = self.asus_modes()
        self.assertEqual(cycle.highest_mode(self.asus_external), "3840x2160@60")
        tv = {"modes": [{"width": 1920, "height": 1080, "refresh_mhz": 60000, "preferred": True},
                        {"width": 3840, "height": 2160, "refresh_mhz": 30000},
                        {"width": 3840, "height": 2160, "refresh_mhz": 25000}]}
        self.assertEqual(cycle.highest_mode(tv), "3840x2160@30")
        projector = {"modes": [{"width": 1280, "height": 800, "refresh_mhz": 59910}]}
        self.assertEqual(cycle.highest_mode(projector), "1280x800@59.91")
        self.assertIsNone(cycle.highest_mode({"modes": []}))

    def laptop_output(self, bar=42):
        # eDP-1 as Umbriel reported it on 12-14 while duplicating: 42 px bar on top
        return {"name": "eDP-1", "logical_size": {"width": 2560, "height": 1600},
                "position": {"x": 640, "y": 2160},
                "usable_area": {"x": 640, "y": 2160 + bar, "width": 2560, "height": 1600 - bar}}

    def test_duplicate_region_16_9_tv(self):
        # The TV shows a centred 2560x1440 of the panel; windows tile inside it
        region, struts = cycle.duplicate_region(self.laptop_output(), 3840 / 2160)
        self.assertEqual(region, (0, 80, 2560, 1440))
        self.assertEqual(struts, {"top": 38, "bottom": 80})  # the bar already holds 42 of the top 80
        self.assertEqual(cycle.region_spec(self.laptop_output(), region), "640,2240 2560x1440")

    def test_local_region_follows_the_screen(self):
        # 12-14: the umbriel-displays plugin moved eDP-1 from x 0 to x 640 after
        # Duplicate's reload, so the global region is made where the screen is.
        area = cycle.parse_local_region("0,80,2560,1440")
        self.assertEqual(area, (0, 80, 2560, 1440))
        moved = self.laptop_output()
        moved["position"] = {"x": 0, "y": 2160}
        self.assertEqual(cycle.region_spec(moved, area), "0,2240 2560x1440")
        self.assertEqual(cycle.region_spec(self.laptop_output(), area), "640,2240 2560x1440")
        self.assertIsNone(cycle.parse_local_region("640,2240 2560x1440"))
        self.assertIsNone(cycle.parse_local_region(None))

    def test_duplicate_region_other_shapes(self):
        laptop = self.laptop_output()
        self.assertEqual(cycle.duplicate_region(laptop, 1920 / 1200), ((0, 0, 2560, 1600), {}))  # 16:10: whole panel
        region, struts = cycle.duplicate_region(laptop, 1024 / 768)  # 4:3 projector: bars to the sides
        self.assertEqual(region, (213, 0, 2133, 1600))
        self.assertEqual(struts, {"left": 213, "right": 214})
        region, struts = cycle.duplicate_region(self.laptop_output(bar=0), 16 / 9)  # no bar
        self.assertEqual(struts, {"top": 80, "bottom": 80})
        region, struts = cycle.duplicate_region(self.laptop_output(bar=100), 16 / 9)  # bar taller than the strip
        self.assertEqual(struts, {"bottom": 80})

    def test_mirror_rules_carry_the_struts(self):
        text = cycle.render_mirror_rules(["DP-1"], {"top": 38, "bottom": 80})
        parsed = cycle.tomllib.loads(text)
        self.assertEqual(parsed["layout"]["struts"], {"top": 38, "bottom": 80})
        self.assertEqual(parsed["window_rule"][0]["default_output"], "DP-1")
        self.assertNotIn("layout", cycle.tomllib.loads(cycle.render_mirror_rules([])))

    def test_duplicate_runs_external_native_at_scale_1(self):
        # USER 12-14: Duplicate is for a TV/projector; a non-native mode (1680x1050
        # on the 4K ASUS) was blurry, so the external runs native at scale 1.
        self.asus_external["modes"] = self.asus_modes()
        self.asus_external["enabled"] = False
        self.tianma_internal["enabled"] = True
        before = {"ASUSTek COMPUTER INC VP327Q W2LMMU003887 ": {"scale": 1.25}}
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal], lid_closed=False, existing_sections=before,
        )
        self.assertEqual((action, msg), ("duplicate", "Duplicate displays"))
        asus = sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "]
        self.assertEqual((asus["mode"], asus["scale"], asus["position"]), ("3840x2160@60", 1.0, [0, 0]))
        self.assertEqual(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"]["position"], [0, 2160])

        saved = cycle.duplicate_saved_settings([self.asus_external], [self.asus_external, self.tianma_internal],
                                               before, sections)
        self.assertEqual(saved, {"ASUSTek COMPUTER INC VP327Q W2LMMU003887 ": {"output": "HDMI-A-1",
                                                                              "mode": None, "scale": 1.25}})
        restored = cycle.restore_saved_settings(sections, saved)
        self.assertNotIn("mode", restored["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertEqual(restored["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "]["scale"], 1.25)

        # Leaving Duplicate lays out from the restored scale again (4K / 1.25 = 1728)
        self.asus_external["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal], lid_closed=False, existing_sections=restored,
            mirroring=True,
        )
        self.assertEqual((action, msg), ("apply", "Extend displays"))
        self.assertEqual(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"]["position"], [0, 1728])

    def test_duplicate_also_sets_a_connector_named_section(self):
        # outputs.toml on 12-14 held both the identity section and a "DP-1" one
        # (umbriel-displays plugin); Duplicate must change and restore both.
        self.asus_external["name"] = "DP-1"
        self.asus_external["modes"] = self.asus_modes()
        self.tianma_internal["enabled"] = True
        asus_key = "ASUSTek COMPUTER INC VP327Q W2LMMU003887 "
        before = {asus_key: {"scale": 1.25, "position": [0, 0]}, "DP-1": {"scale": 1.25, "position": [0, 0]}}
        action, sections, _ = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal], lid_closed=False, existing_sections=before,
            requested_mode="duplicate",
        )
        self.assertEqual(action, "duplicate")
        for key in (asus_key, "DP-1"):
            self.assertEqual((sections[key]["mode"], sections[key]["scale"]), ("3840x2160@60", 1.0))
        saved = cycle.duplicate_saved_settings([self.asus_external], [self.asus_external, self.tianma_internal],
                                               before, sections)
        self.assertEqual(set(saved), {asus_key, "DP-1"})
        restored = cycle.restore_saved_settings(sections, saved)
        for key in (asus_key, "DP-1"):
            self.assertNotIn("mode", restored[key])
            self.assertEqual(restored[key]["scale"], 1.25)

    def test_restore_puts_back_a_previous_mode(self):
        sections = {"K": {"mode": "1920x1080@60", "scale": 1.0, "position": [0, 0]}}
        restored = cycle.restore_saved_settings(sections, {"K": {"output": "DP-1", "mode": "3840x2160@60", "scale": 1.5}})
        self.assertEqual(restored["K"], {"mode": "3840x2160@60", "scale": 1.5, "position": [0, 0]})
        self.assertEqual(sections["K"]["mode"], "1920x1080@60")  # input left untouched

    def test_duplicate_on_a_1080p_tv(self):
        vst = {"name": "HDMI-A-1", "config_name": "VST VST 0x00000001", "enabled": True, "scale": 1.0,
               "modes": [{"width": 1920, "height": 1080, "refresh_mhz": 60000, "preferred": True, "current": True}]}
        self.tianma_internal["enabled"] = True
        action, sections, _ = cycle.calculate_next_state(
            [vst, self.tianma_internal], lid_closed=False, existing_sections={}, requested_mode="duplicate",
        )
        self.assertEqual(action, "duplicate")
        self.assertEqual((sections["VST VST 0x00000001"]["mode"], sections["VST VST 0x00000001"]["scale"]),
                         ("1920x1080@60", 1.0))
        self.assertEqual(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"]["position"], [0, 1080])
        # Nothing to restore for a screen that already ran this way except the explicit mode
        saved = cycle.duplicate_saved_settings([vst], [vst, self.tianma_internal],
                                               {"VST VST 0x00000001": {"scale": 1.0}}, sections)
        self.assertEqual(saved, {"VST VST 0x00000001": {"output": "HDMI-A-1", "mode": None, "scale": 1.0}})

    def test_saved_settings_file_round_trip(self):
        with tempfile.TemporaryDirectory() as state:
            old = os.environ.get("XDG_STATE_HOME")
            os.environ["XDG_STATE_HOME"] = state
            try:
                self.assertEqual(cycle.read_saved_settings(), {})
                cycle.write_saved_settings({"K": {"output": "DP-1", "mode": None, "scale": 1.25}})
                self.assertEqual(cycle.read_saved_settings()["K"]["scale"], 1.25)
                cycle.write_saved_settings({})
                self.assertFalse(os.path.exists(cycle.saved_settings_path()))
            finally:
                if old is None:
                    os.environ.pop("XDG_STATE_HOME", None)
                else:
                    os.environ["XDG_STATE_HOME"] = old

    # --- Native Duplicate (umbriel-output-mirror.patch) -------------------------

    ASUS = "ASUSTek COMPUTER INC VP327Q W2LMMU003887 "
    TIANMA = "Tianma Microelectronics Ltd. TL160ADMP26 Unknown"

    def native_outputs(self, mirroring: bool):
        """IPC as the patched Umbriel reports it: every output carries "mirror";
        a mirroring TV is powered but not enabled (no desktop of its own)."""
        self.asus_external.update(name="DP-1", modes=self.asus_modes(), enabled=not mirroring,
                                  mirror="eDP-1" if mirroring else None, mirror_fit="contain")
        self.tianma_internal.update(enabled=True, mirror=None, mirror_fit="contain")
        return [self.asus_external, self.tianma_internal]

    def test_native_mirroring_is_detected_from_ipc(self):
        self.assertTrue(cycle.native_mirroring_supported(self.native_outputs(False)))
        self.assertFalse(cycle.native_mirroring_supported([{"name": "eDP-1", "enabled": True}]))
        # The first patched Umbriel (mirror, no mirror_fit) would crop the TV on the laptop.
        self.assertFalse(cycle.native_mirroring_supported([{"name": "eDP-1", "enabled": True, "mirror": None}]))
        self.assertEqual(cycle.native_mirror_targets(self.native_outputs(True), "eDP-1"), ["DP-1"])

    def test_native_duplicate_from_laptop_makes_the_tv_main(self):
        # USER 12-15 steps: Laptop only, press F7 -> Duplicate.  TV is main: the
        # ASUS is the desktop (own bar, own zoom, highest mode); the laptop shows it.
        outputs = self.native_outputs(False)
        self.asus_external["enabled"] = False
        before = {self.ASUS: {"scale": 1.25, "position": [0, 0], "enabled": False},
                  "DP-1": {"scale": 1.25, "position": [0, 0]},
                  "eDP-1": {"scale": 1.25}}
        action, sections, msg = cycle.calculate_next_state(outputs, lid_closed=False, existing_sections=before,
                                                           native=True)
        self.assertEqual((action, msg), ("duplicate", "Duplicate displays"))
        for key in (self.ASUS, "DP-1"):
            self.assertNotIn("mirror", sections[key])
            self.assertNotIn("enabled", sections[key])
            self.assertEqual(sections[key]["mode"], "3840x2160@60")
            self.assertEqual(sections[key]["scale"], 1.25)  # the user's own TV zoom
        for key in (self.TIANMA, "eDP-1"):
            self.assertEqual(sections[key]["mirror"], "DP-1")
            self.assertNotIn("enabled", sections[key])
        self.assertIn('mirror = "DP-1"', cycle.render_outputs_toml(sections))
        # Only the TV's mode is saved: a zoom changed while duplicating is kept.
        saved = cycle.duplicate_saved_settings([self.asus_external], outputs, before, sections, fields=("mode",))
        self.assertEqual(saved[self.ASUS], {"output": "DP-1", "mode": None})
        restored = cycle.restore_saved_settings({self.ASUS: {"mode": "3840x2160@60", "scale": 1.5}}, saved)
        self.assertEqual(restored[self.ASUS], {"scale": 1.5})

    def tv_main_outputs(self):
        """IPC in TV-main Duplicate: the laptop mirrors the ASUS."""
        outputs = self.native_outputs(False)
        self.tianma_internal.update(enabled=False, mirror="DP-1")
        return outputs

    def test_tv_main_duplicate_reads_as_duplicate_then_goes_to_extend(self):
        sections_in = {self.TIANMA: {"scale": 1.25, "mirror": "DP-1", "enabled": False},
                       self.ASUS: {"scale": 1.25, "mode": "3840x2160@60"}}
        action, sections, msg = cycle.calculate_next_state(self.tv_main_outputs(), lid_closed=False,
                                                           existing_sections=sections_in, native=True)
        self.assertEqual((action, msg), ("apply", "Extend displays"))
        self.assertNotIn("mirror", sections[self.TIANMA])
        self.assertNotIn("enabled", sections[self.TIANMA])

    def test_tv_main_duplicate_relayout_keeps_it_and_lid_goes_external(self):
        action, _, _ = cycle.calculate_next_state(self.tv_main_outputs(), lid_closed=False,
                                                  existing_sections={}, requested_mode="relayout", native=True)
        self.assertEqual(action, "none")
        action, sections, msg = cycle.calculate_next_state(
            self.tv_main_outputs(), lid_closed=True, existing_sections={self.TIANMA: {"mirror": "DP-1"}},
            requested_mode="relayout", native=True)
        self.assertEqual(action, "apply")
        self.assertIn("Laptop lid is closed", msg)
        self.assertNotIn("mirror", sections[self.TIANMA])
        self.assertIs(sections[self.TIANMA].get("enabled"), False)

    def test_tv_main_watcher_stops_when_the_tv_goes(self):
        outputs = self.tv_main_outputs()
        self.assertFalse(cycle.native_mirror_should_stop(outputs, "DP-1", "eDP-1"))
        self.assertTrue(cycle.native_mirror_should_stop([self.tianma_internal], "DP-1", "eDP-1"))  # unplugged
        self.assertEqual(cycle.mirror_section_keys(outputs, {}), {"DP-1": {"eDP-1": [self.TIANMA]}})

    def test_tv_mode_comes_back_only_when_no_screen_shows_the_tv(self):
        outputs = self.tv_main_outputs()
        second = {"name": "HDMI-A-2", "enabled": False, "mirror": "DP-1"}
        both = [*outputs, second]
        # The second external unplugged: the laptop still shows the TV, so the TV keeps its mode.
        self.assertFalse(cycle.native_mirror_source_done(outputs, "DP-1", "HDMI-A-2"))
        # The laptop's mirror stops while the second external still shows the TV.
        self.tianma_internal["mirror"] = None
        self.assertFalse(cycle.native_mirror_source_done(both, "DP-1", "eDP-1"))
        # The last mirror stops: the TV's own mode comes back.
        self.assertTrue(cycle.native_mirror_source_done(outputs, "DP-1", "eDP-1"))
        # The TV unplugged or off: its mode comes back whatever still mirrors it.
        self.tianma_internal["mirror"] = "DP-1"
        self.assertTrue(cycle.native_mirror_source_done([self.tianma_internal, second], "DP-1", "eDP-1"))
        tv = next(o for o in both if o["name"] == "DP-1")
        tv["enabled"] = False
        self.assertTrue(cycle.native_mirror_source_done(both, "DP-1", "HDMI-A-2"))

    def test_native_duplicate_reads_as_duplicate_then_goes_to_extend(self):
        # Umbriel lists the mirroring TV as not enabled; it is still on, and the
        # next F7 is Extend, with the mirror and the plugin's enabled = false gone.
        outputs = self.native_outputs(True)
        sections_in = {self.ASUS: {"scale": 1.25, "mode": "3840x2160@60", "mirror": "eDP-1", "enabled": False},
                       "DP-1": {"scale": 1.25, "mirror": "eDP-1"}}
        action, sections, msg = cycle.calculate_next_state(outputs, lid_closed=False,
                                                           existing_sections=sections_in, native=True)
        self.assertEqual((action, msg), ("apply", "Extend displays"))
        for key in (self.ASUS, "DP-1"):
            self.assertNotIn("mirror", sections[key])
            self.assertNotIn("enabled", sections[key])

    def test_native_duplicate_relayout_keeps_it(self):
        action, _, _ = cycle.calculate_next_state(self.native_outputs(True), lid_closed=False,
                                                  existing_sections={}, requested_mode="relayout", native=True)
        self.assertEqual(action, "none")

    def test_native_duplicate_lid_closed_goes_external_only(self):
        action, sections, msg = cycle.calculate_next_state(self.native_outputs(True), lid_closed=True,
                                                           existing_sections={self.ASUS: {"mirror": "eDP-1"}},
                                                           requested_mode="relayout", native=True)
        self.assertEqual(action, "apply")
        self.assertIn("Laptop lid is closed", msg)
        self.assertNotIn("mirror", sections[self.ASUS])
        self.assertIs(sections[self.TIANMA].get("enabled"), False)

    def test_native_mirror_should_stop(self):
        outputs = self.native_outputs(True)
        self.assertFalse(cycle.native_mirror_should_stop(outputs, "eDP-1", "DP-1"))
        self.assertTrue(cycle.native_mirror_should_stop([self.tianma_internal], "eDP-1", "DP-1"))  # TV unplugged
        self.tianma_internal["enabled"] = False
        self.assertTrue(cycle.native_mirror_should_stop(outputs, "eDP-1", "DP-1"))  # laptop off
        self.tianma_internal["enabled"] = True
        self.asus_external["mirror"] = None
        self.assertTrue(cycle.native_mirror_should_stop(outputs, "eDP-1", "DP-1"))  # mirror ended

    def test_end_native_mirror_keeps_other_settings(self):
        sections = {self.ASUS: {"scale": 1.25, "mirror": "eDP-1", "enabled": False, "position": [0, 0]},
                    self.TIANMA: {"scale": 1.25, "enabled": False}}
        out = cycle.end_native_mirror(sections, [self.ASUS, "DP-1"])
        self.assertEqual(out[self.ASUS], {"scale": 1.25, "position": [0, 0]})
        self.assertIs(out[self.TIANMA]["enabled"], False)  # not a TV section: untouched
        self.assertIn("mirror", sections[self.ASUS])  # input left untouched

    def test_native_struts_match_umbriels_cover_area(self):
        # Umbriel's cover scale for 3840x2160 over the 2048x1280 laptop is 1.875,
        # showing 2048x1152 at y 64: the same area duplicate_region keeps windows in.
        laptop = {"logical_size": {"width": 2048, "height": 1280}, "position": {"x": 0, "y": 0},
                  "usable_area": {"x": 0, "y": 42, "width": 2048, "height": 1238}}
        region, struts = cycle.duplicate_region(laptop, 3840 / 2160)
        cover = max(3840 / 2048, 2160 / 1280)
        self.assertEqual(cover, 1.875)
        shown_h = round(2160 / cover)
        self.assertEqual(region, (0, (1280 - shown_h) // 2, 2048, shown_h))
        self.assertEqual(struts, {"top": 22, "bottom": 64})

    # --- Extend keeps the user's arrangement (USER 12-14) ---------------------

    def extend_outputs(self, asus_xy, laptop_xy):
        self.asus_external.update(enabled=True, position={"x": asus_xy[0], "y": asus_xy[1]})
        self.tianma_internal.update(enabled=True, position={"x": laptop_xy[0], "y": laptop_xy[1]})
        return [self.asus_external, self.tianma_internal]

    def test_current_extend_layout_only_in_extend(self):
        outputs = self.extend_outputs((0, 0), (3072, 0))  # TV dragged left of the laptop
        self.assertEqual(cycle.current_extend_layout(outputs), {self.ASUS: [0, 0], self.TIANMA: [3072, 0]})
        self.tianma_internal["enabled"] = False  # External only: nothing to keep
        self.assertIsNone(cycle.current_extend_layout(outputs))
        self.tianma_internal["enabled"] = True
        self.asus_external.update(enabled=False, mirror="eDP-1")  # native Duplicate
        self.assertIsNone(cycle.current_extend_layout(outputs))
        self.assertIsNone(cycle.current_extend_layout([self.tianma_internal]))

    def test_extend_uses_the_users_arrangement(self):
        # User's steps: in Extend, drag the TV to the laptop's left in the
        # arrangement window; F7 round to Extend again -> the TV is still left.
        layout = {self.ASUS: [0, 0], self.TIANMA: [3072, 0]}
        self.asus_external["enabled"] = True
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal], lid_closed=False, existing_sections={},
            requested_mode="extend", extend_layout=layout)
        self.assertEqual((action, msg), ("apply", "Extend displays"))
        self.assertEqual(sections[self.ASUS]["position"], [0, 0])
        self.assertEqual(sections[self.TIANMA]["position"], [3072, 0])

    def test_extend_default_without_an_arrangement_or_for_other_screens(self):
        other = {"VST VST 0x00000001": [0, 0], self.TIANMA: [1920, 0]}  # another TV's layout
        for layout in (None, other):
            _, sections, _ = cycle.calculate_next_state(
                [self.asus_external, self.tianma_internal], lid_closed=False, existing_sections={},
                requested_mode="extend", extend_layout=layout)
            self.assertEqual(sections[self.ASUS]["position"], [0, 0])
            self.assertEqual(sections[self.TIANMA]["position"], [0, 1728])  # TV above the laptop

    def test_arrangement_does_not_change_duplicate(self):
        layout = {self.ASUS: [0, 0], self.TIANMA: [3072, 0]}
        _, sections, _ = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal], lid_closed=False, existing_sections={},
            requested_mode="duplicate", native=False, extend_layout=layout)
        self.assertEqual(sections[self.TIANMA]["position"], [0, 2160])

    def test_extend_layouts_file_per_set_of_screens(self):
        with tempfile.TemporaryDirectory() as state:
            old = os.environ.get("XDG_STATE_HOME")
            os.environ["XDG_STATE_HOME"] = state
            try:
                outputs = self.extend_outputs((0, 0), (3072, 0))
                cycle.remember_extend_layout(outputs)
                key = cycle.screens_key(outputs)
                self.assertEqual(cycle.read_extend_layouts()[key][self.TIANMA], [3072, 0])
                cycle.remember_extend_layout(self.extend_outputs((2048, 0), (0, 0)))  # moved to the right
                self.assertEqual(cycle.read_extend_layouts()[key][self.ASUS], [2048, 0])
                self.assertNotEqual(key, cycle.screens_key([self.tianma_internal]))
            finally:
                if old is None:
                    os.environ.pop("XDG_STATE_HOME", None)
                else:
                    os.environ["XDG_STATE_HOME"] = old

    def test_mirror_unit_names_are_valid(self):
        self.assertEqual(cycle.mirror_unit("HDMI-A-1"), "noctalia-display-mirror-HDMI-A-1")
        self.assertRegex(cycle.mirror_unit("weird name/1"), r"^[A-Za-z0-9_.-]+$")

    def test_cycle_from_extend_to_external(self):
        self.asus_external["enabled"] = True
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
        )
        self.assertEqual(action, "apply")
        self.assertEqual(msg, "External displays")
        self.assertTrue(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"].get("enabled") is False)
        self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertEqual(sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "]["position"], [0, 0])

    def test_explicit_mode_requested(self):
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
            requested_mode="extend",
        )
        self.assertEqual(action, "apply")
        self.assertEqual(msg, "Extend displays")

    def test_input_action_returned(self):
        action, _, _ = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
            requested_mode="input",
        )
        self.assertEqual(action, "input")

    def test_render_outputs_toml(self):
        sections = {
            "ASUSTek COMPUTER INC VP327Q W2LMMU003887 ": {"position": [0, 0], "scale": 1.25},
            "Tianma Microelectronics Ltd. TL160ADMP26 Unknown": {"enabled": False},
        }
        rendered = cycle.render_outputs_toml(sections)
        self.assertIn('[output."ASUSTek COMPUTER INC VP327Q W2LMMU003887 "]', rendered)
        self.assertIn("position = [0, 0]", rendered)
        self.assertIn("scale = 1.25", rendered)
        self.assertIn('[output."Tianma Microelectronics Ltd. TL160ADMP26 Unknown"]', rendered)
        self.assertIn("enabled = false", rendered)

    def test_lid_closed_while_internal_enabled_forces_external_only(self):
        self.asus_external["enabled"] = True
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=True,
            existing_sections={},
        )
        self.assertEqual(action, "apply")
        self.assertIn("Laptop lid is closed", msg)
        self.assertTrue(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"].get("enabled") is False)
        self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertEqual(sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "]["position"], [0, 0])

    def test_full_cycle_rotation_when_lid_open(self):
        # External -> Laptop -> Duplicate -> Extend -> External
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
        )
        self.assertEqual((action, msg), ("apply", "Laptop display"))
        self.assertIs(sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "].get("enabled"), False)
        self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])

        self.asus_external["enabled"] = False
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections=sections,
        )
        self.assertEqual((action, msg), ("duplicate", "Duplicate displays"))
        self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])

        self.asus_external["enabled"] = True
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections=sections,
            mirroring=True,
        )
        self.assertEqual((action, msg), ("apply", "Extend displays"))
        self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])

        self.asus_external["enabled"] = True
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections=sections,
        )
        self.assertEqual((action, msg), ("apply", "External displays"))
        self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertIs(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"].get("enabled"), False)

    def test_relayout_with_lid_closed(self):
        # Already external-only -> no-op on relayout
        action, _, _ = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=True,
            existing_sections={},
            requested_mode="relayout",
        )
        self.assertEqual(action, "none")

        # Laptop or Extend -> force external-only on lid close
        for ext_on in (False, True):
            self.asus_external["enabled"] = ext_on
            self.tianma_internal["enabled"] = True
            action, sections, msg = cycle.calculate_next_state(
                [self.asus_external, self.tianma_internal],
                lid_closed=True,
                existing_sections={},
                requested_mode="relayout",
            )
            self.assertEqual(action, "apply")
            self.assertIn("Laptop lid is closed", msg)
            self.assertIs(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"].get("enabled"), False)
            self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])

    def test_relayout_with_lid_open(self):
        # Any valid mode (External, Laptop, Extend) -> no-op on relayout
        for ext_on, int_on in ((True, False), (False, True), (True, True)):
            self.asus_external["enabled"] = ext_on
            self.tianma_internal["enabled"] = int_on
            action, _, _ = cycle.calculate_next_state(
                [self.asus_external, self.tianma_internal],
                lid_closed=False,
                existing_sections={},
                requested_mode="relayout",
            )
            self.assertEqual(action, "none")

        # All outputs disabled -> rescue to extend
        self.asus_external["enabled"] = False
        self.tianma_internal["enabled"] = False
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
            requested_mode="relayout",
        )
        self.assertEqual((action, msg), ("apply", "Extend displays"))
        self.assertNotIn("enabled", sections["ASUSTek COMPUTER INC VP327Q W2LMMU003887 "])
        self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])

    def test_undocked_recovery_re_enables_internal_display(self):
        # Single internal connected, disabled in live outputs
        self.tianma_internal["enabled"] = False
        for req in ("", "relayout"):
            action, sections, msg = cycle.calculate_next_state(
                [self.tianma_internal],
                lid_closed=False,
                existing_sections={
                    "ASUSTek COMPUTER INC VP327Q W2LMMU003887 ": {"position": [0, 0], "scale": 1.25},
                    "Tianma Microelectronics Ltd. TL160ADMP26 Unknown": {"position": [0, 1728], "scale": 1.0, "enabled": False},
                },
                requested_mode=req,
            )
            self.assertEqual((action, msg), ("apply", "Built-in display"))
            self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])
            self.assertEqual(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"]["position"], [0, 0])
            self.assertIn("ASUSTek COMPUTER INC VP327Q W2LMMU003887 ", sections)

        # Even if live output appears enabled while existing_sections still disables it
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.tianma_internal],
            lid_closed=False,
            existing_sections={
                "Tianma Microelectronics Ltd. TL160ADMP26 Unknown": {"position": [0, 0], "scale": 1.0, "enabled": False},
            },
            requested_mode="relayout",
        )
        self.assertEqual((action, msg), ("apply", "Built-in display"))
        self.assertNotIn("enabled", sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"])

        # Desktop-only (no internal) on relayout -> no-op (does not open panel on login)
        action, _, _ = cycle.calculate_next_state(
            [self.asus_external],
            lid_closed=False,
            existing_sections={},
            requested_mode="relayout",
        )
        self.assertEqual(action, "none")

    def test_internal_on_secondary_gpu_guards_against_panel_switch(self):
        # Already external-only -> warning on F7 without config rewrite
        action, _, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
            internal_on_secondary_gpu=True,
        )
        self.assertEqual(action, "gpu_locked_warning")
        self.assertIn("Re-login with lid open", msg)

        # Already external-only -> relayout stays silent (no-op)
        action, _, _ = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
            requested_mode="relayout",
            internal_on_secondary_gpu=True,
        )
        self.assertEqual(action, "none")

        # Internal enabled in config -> force external-only
        self.tianma_internal["enabled"] = True
        action, sections, msg = cycle.calculate_next_state(
            [self.asus_external, self.tianma_internal],
            lid_closed=False,
            existing_sections={},
            internal_on_secondary_gpu=True,
        )
        self.assertEqual(action, "apply")
        self.assertIn("Re-login with lid open", msg)
        self.assertTrue(sections["Tianma Microelectronics Ltd. TL160ADMP26 Unknown"].get("enabled") is False)

    def test_is_internal_on_secondary_gpu_detection(self):
        with tempfile.TemporaryDirectory() as drm_dir:
            card1_edp = os.path.join(drm_dir, "card1-eDP-1")
            card2_edp = os.path.join(drm_dir, "card2-eDP-1")
            os.makedirs(card1_edp)
            os.makedirs(card2_edp)

            # BIOS dGPU mode: eDP-1 connected on card1 (primary)
            with open(os.path.join(card1_edp, "status"), "w") as f:
                f.write("connected\n")
            with open(os.path.join(card2_edp, "status"), "w") as f:
                f.write("disconnected\n")
            self.assertFalse(
                cycle.is_internal_on_secondary_gpu("eDP-1", drm_sysfs=drm_dir, wlr_drm_devices="/dev/dri/card1:/dev/dri/card2")
            )

            # BIOS Auto mode: eDP-1 connected on card2 (Intel)
            with open(os.path.join(card1_edp, "status"), "w") as f:
                f.write("disconnected\n")
            with open(os.path.join(card2_edp, "status"), "w") as f:
                f.write("connected\n")
            # Lid open -> Intel is primary (card2:card1) -> False
            self.assertFalse(
                cycle.is_internal_on_secondary_gpu("eDP-1", drm_sysfs=drm_dir, wlr_drm_devices="/dev/dri/card2:/dev/dri/card1")
            )
            # Clamshell -> NVIDIA is primary (card1:card2) -> True
            self.assertTrue(
                cycle.is_internal_on_secondary_gpu("eDP-1", drm_sysfs=drm_dir, wlr_drm_devices="/dev/dri/card1:/dev/dri/card2")
            )


if __name__ == "__main__":
    unittest.main()
