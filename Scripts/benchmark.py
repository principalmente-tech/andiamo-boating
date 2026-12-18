import os
import subprocess
import sys
import tempfile
import threading
from collections import Counter
from pathlib import Path

sys.dont_write_bytecode = True
from benchmark_sweep import sweep, tally


def profile(scene, tmp):
    peak = 0
    done = threading.Event()

    def sample():
        nonlocal peak
        while not done.wait(0.005):
            try:
                peak = max(peak, sum(f.stat().st_size for f in Path(tmp).rglob("*") if f.is_file()))
            except FileNotFoundError:
                pass  # SQLite can remove a journal during the walk.

    fingerprints = []
    bodies = []
    by_host = Counter()
    phases = ["installation", "replacement"]
    valid = True
    sampler = threading.Thread(target=sample)
    with subprocess.Popen(["stdbuf", "-oL", ".build/release/Bench", scene, tmp],
                          env=dict(os.environ, ANDIAMO_AUDIT="1"), stdout=subprocess.PIPE,
                          text=True) as child:
        sampler.start()
        try:
            for line in child.stdout:
                print(line, end="", flush=True)
                if line.startswith("Transport "):
                    size = int(line.split()[-1])
                    bodies.append(size)
                    by_host[line.split()[1]] += size
                elif line.startswith("Requests "):
                    try:
                        tally(bodies, int(line.split()[1]), int(line.split()[4]))
                    except ValueError:
                        valid = False
                        print("UNVERIFIED transport audit")
                    phase = phases.pop(0) if phases else "unexpected"
                    valid &= phase != "unexpected"
                    print(scene, phase, "all requests", len(bodies), "response bytes", sum(bodies),
                          "by host", dict(by_host), "headroom", 250_000_000 - sum(bodies), flush=True)
                    bodies.clear()
                    by_host.clear()
                elif line.startswith("Fingerprint "):
                    fingerprints.append(line.split()[1])
            _, status, usage = os.wait4(child.pid, 0)
            child.returncode = os.waitstatus_to_exitcode(status)
        finally:
            done.set()
            sampler.join()
    print(scene, "peak chart storage bytes (5 ms samples)", peak, "peak RSS KiB", usage.ru_maxrss,
          flush=True)
    if not valid or child.returncode or phases or bodies or len(fingerprints) != 1:
        print("UNVERIFIED incomplete profile", scene, "unassigned bytes", sum(bodies))
        return False
    cold = subprocess.run([".build/release/Bench", "realRead", tmp, fingerprints[0]],
                          env=dict(os.environ, ANDIAMO_DENY_NETWORK="1"))
    return cold.returncode == 0


if __name__ == "__main__":
    sweep(".build/release/Bench")
    failed = False
    for scene in ["busy", "sparse"]:
        with tempfile.TemporaryDirectory(dir=".build") as tmp:
            failed |= not profile(scene, tmp)
    if os.getenv("LIVE_BASIN") == "1":
        with tempfile.TemporaryDirectory(dir=".build") as tmp:
            run = subprocess.run([".build/release/Bench", "basin", tmp],
                                 env=dict(os.environ, ANDIAMO_AUDIT="1"))
            failed |= run.returncode != 0
    raise SystemExit(int(failed))
