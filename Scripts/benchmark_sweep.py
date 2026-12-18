"""Compare bundled land against the active eligibility policy without HTTP."""
import json
import math
import subprocess
import sys
from pathlib import Path


def coastal_cells(rings):
    cells = set()
    for ring in rings:
        points = [(10 * p["lon"], 10 * p["lat"]) for p in ring]
        for (x, y), (u, v) in zip(points, points[1:]):
            # Partition at grid crossings. Each open interval belongs to one cell.
            times = {0, 1}
            for a, b in ((x, u), (y, v)):
                for edge in range(math.floor(min(a, b)) + 1, math.ceil(max(a, b))):
                    times.add((edge - a) / (b - a))
            ordered = sorted(times)
            for lo, hi in zip(ordered, ordered[1:]):
                t = (lo + hi) / 2
                cells.add((math.floor(x + t * (u - x)), math.floor(y + t * (v - y))))
    return cells


def in_envelope(cell):
    x, y = cell
    return -70 <= x < 370 and 290 <= y < 470


def discrepancies(expected, accepted):
    return expected - accepted, {cell for cell in accepted if not in_envelope(cell)}


def tally(bodies, requests, minimum):
    if len(bodies) < requests or sum(bodies) < minimum or any(n < 0 for n in bodies):
        raise ValueError("incomplete transport audit")
    return len(bodies), sum(bodies)


def sweep(executable):
    overview = json.loads(Path("Sources/Coast/Resources/Basin.json").read_text())
    cells = coastal_cells(ring for item in overview if item["kind"] == "land"
                          for ring in item["paths"])
    expected = {cell for cell in cells if in_envelope(cell)}
    if not expected:
        raise ValueError("missing reference coastline")
    result = subprocess.check_output([executable, "sweep", "."], text=True)
    accepted = {tuple(map(int, line.split())) for line in result.splitlines()}
    missing, extra = discrepancies(expected, accepted)
    print("OFFLINE policy only, no verified archive coverage. Coastal cells", len(expected),
          "eligible", len(expected - missing), "missing", len(missing), "exterior", len(extra))
    for reason, failures in (("missing", missing), ("overreach", extra)):
        for x, y in sorted(failures):
            print(reason, "southwest", x / 10, y / 10)
    if missing or extra:
        raise SystemExit(1)


if __name__ == "__main__":
    sweep(sys.argv[1] if len(sys.argv) > 1 else ".build/release/Bench")
