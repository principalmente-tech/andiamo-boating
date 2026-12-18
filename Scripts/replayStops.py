"""Run cold search readers against the same on-disk library, with no transport."""
import json
import os
import sqlite3
import subprocess
import tempfile
from pathlib import Path

with tempfile.TemporaryDirectory(dir=".build") as directory:
    root = Path(directory).resolve()
    database = root / "chart.sqlite"
    for step in ("seed", "replace", "updated", "recover", "remaining", "empty", "failed"):
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "stopIndexReplay"],
            env=dict(os.environ, ANDIAMO_DENY_NETWORK="1", STOP_REPLAY=str(root), REPLAY_MODE=step),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        for phrase in (b"Myrtle Steps", b"SaffronBeforeDusk"):
            if phrase in result.stdout or (database.exists() and phrase in database.read_bytes()):
                raise RuntimeError("Private content in diagnostics or shared chart")
        print(step, result.stdout.decode(), flush=True)
        result.check_returncode()
        if b"Test stopIndexReplay() passed" not in result.stdout:
            raise RuntimeError(f"Missing stop index replay result at {step}")
        if b"Test stopIndexReplayVisitShelter() passed" not in result.stdout:
            raise RuntimeError(f"Missing visit shelter replay result at {step}")
        if b"Test stopIndexReplayBays() passed" not in result.stdout:
            raise RuntimeError(f"Missing bay replay result at {step}")
        if step == "updated":
            with sqlite3.connect(database) as db:
                key, = db.execute("SELECT current FROM areas WHERE name='East'").fetchone()
                data, = db.execute("SELECT data FROM blocks WHERE id=?", (key,)).fetchone()
                db.execute("UPDATE blocks SET data=x'00' WHERE id=?", (json.loads(data)["names"],))
