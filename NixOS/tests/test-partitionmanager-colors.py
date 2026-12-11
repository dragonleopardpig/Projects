#!/usr/bin/env python3
"""KDE Partition Manager file-system colours vs kpmcore's hard-coded black labels.

Usage: test-partitionmanager-colors.py PARTITIONMANAGER_KCFG OVERRIDE_RC

kpmcore (src/gui/partwidget.cpp) fills each partition block with the file-system
colour -- used part colour.darker(105), free part colour.lighter(120) -- and labels
it Qt::black, or Qt::white on colour.darker(190) when the block is selected.  The
theme cannot change that label, so a dark colour (LUKS maroon 170,30,77) gave
black text on maroon.  With the overrides applied:
  * every file system's black label reaches WCAG AA (4.5:1) on both parts;
  * every overridden colour keeps the white label >= 4.5:1 when selected;
  * every overridden colour stays distinct from all other colours.
"""
import colorsys
import re
import sys

MIN_RATIO = 4.5
MIN_DISTANCE = 20  # RGB distance an override keeps from every other colour


def qt_scale_value(rgb, factor, lighter):
    """QColor::lighter / QColor::darker (Qt 6 qcolor.cpp), 16-bit HSV value."""
    h, s, v = colorsys.rgb_to_hsv(*(c / 255 for c in rgb))
    s16, v16 = round(s * 65535), round(v * 65535)
    if lighter:
        v16 = factor * v16 // 100
        if v16 > 65535:  # overflow: Qt takes it out of the saturation
            s16 = max(0, s16 - (v16 - 65535))
            v16 = 65535
    else:
        v16 = v16 * 100 // factor
    return tuple(round(c * 255) for c in colorsys.hsv_to_rgb(h, s16 / 65535, v16 / 65535))


def darker(rgb, f):
    return qt_scale_value(rgb, f, lighter=False)


def lighter(rgb, f):
    return qt_scale_value(rgb, f, lighter=True)


def lum(rgb):
    lin = [x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4 for x in (c / 255 for c in rgb)]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]


def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


BLACK, WHITE = (0, 0, 0), (255, 255, 255)


def idle_black(c):
    return min(ratio(BLACK, darker(c, 105)), ratio(BLACK, lighter(c, 120)))


def selected_white(c):
    a = darker(c, 190)
    return min(ratio(WHITE, darker(a, 105)), ratio(WHITE, lighter(a, 120)))


def rgb_of(text):
    parts = [int(x) for x in text.split(',')]
    assert len(parts) == 3 and all(0 <= x <= 255 for x in parts), text
    return tuple(parts)


def kcfg_defaults(path):
    text = open(path).read()
    entry = re.search(r'<entry key="fileSystemColorCode\$\(FileSystem\)".*?</entry>', text, re.S).group(0)
    names = re.findall(r'<value>([^<]+)</value>', entry)
    defaults = {m[0]: rgb_of(m[1]) for m in re.findall(r'<default param="([^"]+)">([^<]+)</default>', entry)}
    assert len(names) >= 30 and set(names) == set(defaults), 'kcfg layout changed'
    return names, defaults


def overrides(path):
    group, out = None, {}
    for line in open(path):
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        m = re.fullmatch(r'\[(.+)\]', line)
        if m:
            group = m.group(1)
            continue
        key, val = (s.strip() for s in line.split('=', 1))
        assert group == 'KDE Partition Manager', f'{key} outside [KDE Partition Manager]'
        m = re.fullmatch(r'fileSystemColorCode(\w+)', key)
        assert m, f'unexpected key {key}'
        out[m.group(1)] = rgb_of(val)
    return out


def main(kcfg, rc):
    names, defaults = kcfg_defaults(kcfg)
    over = overrides(rc)
    unknown = set(over) - set(names)
    assert not unknown, f'not a kpmcore file system: {sorted(unknown)}'
    assert over, 'no overrides found'
    colours = {n: over.get(n, defaults[n]) for n in names}
    failures = []
    for n in names:
        c = colours[n]
        b = idle_black(c)
        tag = 'override' if n in over else 'default '
        line = f'{n:16} {tag} {c}: black label {b:.2f}:1'
        if n in over:
            w = selected_white(c)
            line += f', selected white {w:.2f}:1'
            if w < MIN_RATIO:
                failures.append(line + ' (selected white too low)')
            for m in names:
                if m != n:
                    d = sum((x - y) ** 2 for x, y in zip(c, colours[m])) ** 0.5
                    if d < MIN_DISTANCE:
                        failures.append(f'{n} {c} is too close to {m} {colours[m]} ({d:.0f})')
        if b < MIN_RATIO:
            failures.append(line + ' (black label too low)')
        print(('FAIL ' if b < MIN_RATIO else 'ok   ') + line)
    if failures:
        print('\n' + '\n'.join(failures), file=sys.stderr)
        sys.exit(1)
    print(f'all {len(names)} file-system colours carry a readable black label')


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
