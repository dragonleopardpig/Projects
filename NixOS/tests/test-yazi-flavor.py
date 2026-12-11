#!/usr/bin/env python3
"""Noctalia's Yazi flavor template, rendered for both modes, keeps text readable.

Usage: test-yazi-flavor.py PALETTE_JSON FLAVOR_TEMPLATE

PALETTE_JSON is the theme's palette (noctalia/suite/theme.nix -> palette:
{"dark": {...}, "light": {...}}).  Each {{colors.<name>.default.hex}} token is
filled the way Noctalia does (terminal_normal_blue -> terminal.normal.blue), the
result must parse as TOML, and then for each mode:
  * a style with fg and bg (badges, tabs, modes, counters, progress bars) must
    reach 4.5:1 between the two;
  * a text style with only fg is drawn on the terminal background: 4.5:1 there.
Decorative styles (borders, solid marker bars) are not text and are skipped.
Regression: Yazi's presets drew dark text on dark badges under Noctalia's light
terminal palette, whose "white" and "gray" are dark.
"""
import json
import re
import sys
import tomllib

MIN_RATIO = 4.5
TOKEN = re.compile(r'\{\{\s*colors\.([a-z_]+)\.default\.hex\s*\}\}')
DECORATIVE = re.compile(r'^(border|border_style|marker_\w+|separator_style)$')


def lookup(palette, name):
    if name in palette:
        return palette[name]
    m = re.fullmatch(r'terminal_(normal|bright)_(\w+)', name)
    if m:
        return palette['terminal'][m.group(1)][m.group(2)]
    m = re.fullmatch(r'terminal_(\w+)', name)
    if m and m.group(1) in palette['terminal']:
        return palette['terminal'][m.group(1)]
    raise KeyError(f'palette has no colour for token {name!r}')


def render(template, palette):
    return TOKEN.sub(lambda m: lookup(palette, m.group(1)), template)


def lum(hexcol):
    h = hexcol.lstrip('#')
    lin = [x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4
           for x in (int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]


def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


def styles(doc):
    for section, table in doc.items():
        for key, val in table.items():
            if isinstance(val, dict):
                yield f'{section}.{key}', key, val
            elif key == 'rules':
                for i, rule in enumerate(val):
                    yield f'{section}.rules[{i}]', 'rule', rule


def check(mode, palette, template):
    doc = tomllib.loads(render(template, palette))
    bg_term = palette['terminal']['background']
    failures, checked = [], 0
    for where, key, st in styles(doc):
        if DECORATIVE.match(key):
            continue
        fg, bg = st.get('fg'), st.get('bg')
        if fg is None or not fg.startswith('#'):
            continue
        against = bg if bg and bg.startswith('#') else bg_term
        r = ratio(fg, against)
        checked += 1
        line = f'{mode:5} {where:24} {fg} on {against}: {r:.2f}:1'
        print(('FAIL ' if r < MIN_RATIO else 'ok   ') + line)
        if r < MIN_RATIO:
            failures.append(line)
    assert checked >= 30, f'{mode}: only {checked} text styles found'
    return failures


def main(palette_json, template_path):
    palettes = json.load(open(palette_json))
    template = open(template_path).read()
    assert TOKEN.search(template), 'template has no colour tokens'
    failures = [f for mode in ('dark', 'light') for f in check(mode, palettes[mode], template)]
    if failures:
        print('\n' + '\n'.join(failures), file=sys.stderr)
        sys.exit(1)
    print('Yazi flavor: every text style reaches 4.5:1 in dark and light')


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
