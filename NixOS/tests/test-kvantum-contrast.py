#!/usr/bin/env python3
"""Text-on-highlight contrast of a Kvantum theme (kvconfig + svg).

Usage: test-kvantum-contrast.py THEME_DIR...   (THEME_DIR/NAME.kvconfig + NAME.svg)

Kvantum paints a widget state's text with the section's text.<state>.color on
top of the SVG element <interior.element>-<state>.  Each state checked here is
one the style really draws text on (read from Kvantum.cpp):
  ItemView     pressed = selected row in the focused view, toggled = selected
  MenuItem     toggled = hovered item, pressed = item being clicked
  MenuBarItem  toggled = hovered, pressed = menu open
  buttons, combos, headers, tabs: their own focused/pressed/toggled fills
A state whose element is missing from the SVG has no fill and is skipped.
Every remaining pair must reach WCAG AA (4.5:1).  Regression: KvOloNeon-light
kept the dark theme's text on the dark teal #007b65 selection (black on teal).
"""
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

MIN_RATIO = 4.5
KEY = {'normal': 'text.normal.color', 'focused': 'text.focus.color',
       'pressed': 'text.press.color', 'toggled': 'text.toggle.color'}
ALL = ('normal', 'focused', 'pressed', 'toggled')
CHECKS = [
    ('PanelButtonCommand', ALL),
    ('PanelButtonTool', ALL),
    ('ComboBox', ALL),
    ('HeaderSection', ALL),
    ('Tab', ('focused', 'toggled')),
    ('ItemView', ('focused', 'pressed', 'toggled')),
    ('MenuItem', ('pressed', 'toggled')),
    ('MenuBarItem', ('pressed', 'toggled')),
]
# (section, state, element): text of one section drawn on another's fill
EXTRA = [('Progressbar', 'toggled', 'itemview-toggled')]  # bar inside a selected row

XLINK = '{http://www.w3.org/1999/xlink}href'
NAMED = {'white': '#ffffff', 'black': '#000000'}


def parse_kvconfig(path):
    sections, cur = {}, None
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith(('#', ';')):
            continue
        m = re.fullmatch(r'\[(.+)\]', line)
        if m:
            cur = sections.setdefault(m.group(1), {})
        elif '=' in line and cur is not None:
            k, v = line.split('=', 1)
            cur[k.strip()] = v.strip()
    return sections


def lookup(sections, name, key):
    seen = set()
    while name and name not in seen:
        seen.add(name)
        sec = sections.get(name, {})
        if key in sec:
            return sec[key]
        name = sec.get('inherits')
    return None


def rgba(c):
    c = NAMED.get(c.lower(), c)
    h = c.lstrip('#')
    if len(h) == 3:
        h = ''.join(ch * 2 for ch in h)
    r, g, b = (int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
    a = int(h[6:8], 16) / 255 if len(h) == 8 else 1.0  # Kvantum: #RRGGBBAA
    return r, g, b, a


def over(top, bottom):
    r, g, b, a = top
    return tuple(a * t + (1 - a) * u for t, u in zip((r, g, b), bottom[:3])) + (1.0,)


def lum(c):
    lin = [x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4 for x in c[:3]]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]


def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


class Svg:
    def __init__(self, path):
        self.root = ET.parse(path).getroot()
        self.parent = {c: p for p in self.root.iter() for c in p}
        self.byid = {e.get('id'): e for e in self.root.iter() if e.get('id')}

    @staticmethod
    def prop(e, k):
        m = re.search(r'(?:^|;)\s*' + k + r'\s*:\s*([^;]+)', e.get('style') or '')
        return m.group(1).strip() if m else e.get(k)

    def inherited_fill(self, e):
        while e is not None:
            f = self.prop(e, 'fill')
            if f:
                return f
            e = self.parent.get(e)
        return None

    def gradient_stops(self, gid, depth=0):
        g = self.byid.get(gid)
        if g is None or depth > 5:
            return []
        stops = [self.prop(s, 'stop-color') for s in g if s.tag.endswith('stop')]
        stops = [s for s in stops if s]
        if not stops:
            ref = (g.get(XLINK) or g.get('href') or '').lstrip('#')
            return self.gradient_stops(ref, depth + 1)
        return stops

    def fills(self, e, opacity=1.0, depth=0):
        """Colours (rgba, opacity applied) the element paints, first painted shape."""
        if e is None or depth > 10:
            return []
        op = self.prop(e, 'opacity')
        opacity *= float(op) if op else 1.0
        if e.tag.endswith('use'):
            ref = self.byid.get((e.get(XLINK) or e.get('href') or '').lstrip('#'))
            return self.fills(ref, opacity, depth + 1)
        if e.tag.endswith('g'):
            for child in e:
                got = self.fills(child, opacity, depth + 1)
                if got:
                    return got
            return []
        f = self.inherited_fill(e)
        if not f or f == 'none':
            return []
        fo = self.prop(e, 'fill-opacity')
        alpha = opacity * (float(fo) if fo else 1.0)
        m = re.fullmatch(r'url\(#([^)]+)\)', f)
        cols = self.gradient_stops(m.group(1)) if m else [f]
        out = []
        for c in cols:
            r, g, b, a = rgba(c)
            out.append((r, g, b, a * alpha))
        return out


def check_theme(theme_dir):
    theme_dir = Path(theme_dir)
    kv = next(theme_dir.glob('*.kvconfig'))
    svg = Svg(kv.with_suffix('.svg'))
    secs = parse_kvconfig(kv)
    window = rgba(secs['GeneralColors']['window.color'])
    pairs = []
    for section, states in CHECKS:
        element = lookup(secs, section, 'interior.element')
        for st in states:
            pairs.append((section, st, f'{element}-{st}'))
    pairs += EXTRA
    failures, checked = [], 0
    for section, st, eid in pairs:
        text = lookup(secs, section, KEY[st])
        fills = svg.fills(svg.byid.get(eid))
        if not text or not fills:
            continue
        for fill in fills:
            bg = over(fill, window)
            r = ratio(over(rgba(text), bg), bg)
            checked += 1
            line = f'{kv.stem}: [{section}] {KEY[st]}={text} on {eid} ' \
                   f'#{"".join(f"{round(x * 255):02x}" for x in bg[:3])}: {r:.2f}:1'
            print(('FAIL ' if r < MIN_RATIO else 'ok   ') + line)
            if r < MIN_RATIO:
                failures.append(line)
    assert checked >= 10, f'{kv.stem}: only {checked} text/fill pairs found -- SVG ids changed?'
    return failures


def main(argv):
    if not argv:
        sys.exit(__doc__)
    failures = [f for d in argv for f in check_theme(d)]
    if failures:
        print(f'\n{len(failures)} text colour(s) below {MIN_RATIO}:1 on their fill', file=sys.stderr)
        sys.exit(1)
    print('all text/fill pairs reach WCAG AA')


if __name__ == '__main__':
    main(sys.argv[1:])
