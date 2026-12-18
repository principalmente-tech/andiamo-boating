"""Reproduce docs/harmonics.json with UTide 0.4.0. See docs/harmonics.md."""

import csv
import datetime as dt
import hashlib
import io
import json
import sys
import zipfile
from pathlib import Path

import numpy as np
import utide
from utide.harmonics import const, sat, ut_E

NAMES = "M2 K1 N2 O1 P1 Q1 K2 S2".split()
SERIES = [
    ("Genova", 44.410, 8.925, 970177),
    ("Napoli", 40.841, 14.269, 969718),
    ("LaSpezia", 44.097, 9.858, 319318),
    ("Algeciras (ALG)", 36.177, 354.602, 99527),
    ("Algeciras (ALGE)", 36.117, 354.567, 1357464),
]
DATES = ["2020-01-01", "2022-03-20", "2025-06-21", "2026-12-18", "2028-02-29", "2030-12-31"]
INDICES = np.array([list(const.name).index(name) for name in NAMES])


def oracle(date, latitude, waves):
    # Independent minute raster plus quadratic vertex refinement.
    start = dt.datetime.fromisoformat(date).replace(tzinfo=dt.timezone.utc)
    days = start.toordinal() + np.arange(-1, 1442) / 1440
    basis = ut_E(days, days[1], const.freq[INDICES], INDICES, latitude, [0] * 4, None)
    factors = np.array([waves[n]["amplitude"] * np.exp(-1j * np.deg2rad(waves[n]["lag"]))
                        for n in NAMES])
    heights = (basis @ factors).real
    turns = []
    for minute in range(1441):
        a, b, c = heights[minute:minute + 3]
        if (a - b) * (c - b) <= 0:
            continue
        offset = (a - c) / (2 * (a + c - 2 * b))
        seconds = 60 * (minute + offset)
        if 0 <= seconds < 86400:
            turns.append([1 if b > a else -1, round(seconds, 5),
                          round(b + (c - a) * offset / 4, 10)])
    return {"unix": int(start.timestamp()), "heights": heights[1:1441:180].round(10).tolist(),
            "turns": turns}


def write_tables():
    # Only the factual satellite ratios and offsets are shared with the Swift sum.
    lines = ["// Generated satellite constants from UTide 0.4.0 (MIT, see docs/harmonics.md).",
             "extension Harmonics {", "  static let satellites: [String: [Satellite]] = ["]
    for name, index in zip(NAMES, INDICES):
        lines.append(f'    "{name}": [')
        for j in np.flatnonzero(sat.iconst == index + 1):
            p, n, s = sat.deldood[j]
            lines.append(f'      Satellite({p}, {n}, {s}, {sat.phcorr[j] * 360}, '
                         f'{sat.amprat[j]}, {sat.ilatfac[j]}),')
        lines.append("    ],")
    lines += ["  ]", "}", ""]
    Path("Sources/Coast/HarmonicsTable.swift").write_text("\n".join(lines))


def main(archive):
    assert utide.__version__ == "0.4.0"
    assert hashlib.sha256(archive.read_bytes()).hexdigest() == (
        "6680aaa9a9bfbfc1e124554f03f6ea0e97c21ef320b4ed9973aa9c193e9dcabd"
    )
    with zipfile.ZipFile(archive) as z:
        rows = list(csv.reader(io.StringIO(z.read("TICON_3.txt").decode()), delimiter="\t"))
    results = []
    for name, lat, lon, count in SERIES:
        block = [r for r in rows if float(r[0]) == lat and float(r[1]) == lon and int(r[8]) == count]
        assert len(block) == 40
        waves = {r[2].strip(): {"amplitude": float(r[3]) / 100, "lag": float(r[4])} for r in block}
        results.append({"name": name, "lat": lat, "lon": round(lon - 360 if lon > 180 else lon, 3), "count": count, "waves": waves,
                        "days": [oracle(d, lat, waves) for d in DATES]})
    Path("docs/harmonics.json").write_text(json.dumps(results, indent=2) + "\n")
    write_tables()


if __name__ == "__main__":
    main(Path(sys.argv[1]))
