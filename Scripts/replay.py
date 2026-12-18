"""Exercise transaction boundaries in fresh processes with transport denied."""
import json
import os
import sqlite3
import subprocess
import tempfile
from pathlib import Path


os.environ["ANDIAMO_DENY_NETWORK"] = "1"

with tempfile.TemporaryDirectory(dir=".build") as root:
    def run(mode, status=0):
        result = subprocess.run([".build/debug/Bench", mode, root])
        if result.returncode != status:
            raise RuntimeError(f"{mode} returned {result.returncode}")

    def execute(sql, params=()):
        with sqlite3.connect(Path(root) / "chart.sqlite") as db:
            return db.execute(sql, params).fetchall()

    def block(key):
        data, = execute("SELECT data FROM blocks WHERE id=?", (key,))[0]
        return json.loads(data)

    def interrupt(action):
        execute(f"""CREATE TRIGGER interrupt BEFORE {action}
                    BEGIN SELECT RAISE(ABORT,'interrupted'); END""")

    run("write")
    interrupt("DELETE ON active")
    run("read")
    assert execute("PRAGMA user_version") == [(0,)]
    execute("DROP TRIGGER interrupt")
    run("read")
    assert execute("PRAGMA user_version") == [(2,)]
    run("stage", 73)
    run("paused")
    run("outage")
    run("read")
    interrupt("UPDATE ON areas")
    run("blocked")
    execute("DROP TRIGGER interrupt")
    run("read")
    run("commit", 74)
    run("committed")
    current, = execute("SELECT current FROM areas")[0]
    execute("UPDATE blocks SET data=x'00' WHERE id=?", (block(current)["names"],))
    run("recovered")
    run("recovered")
    run("overlap")
    interrupt("DELETE ON blocks")
    run("cleanupBlocked")
    execute("DROP TRIGGER interrupt")
    run("cleanup")
    run("survivor")
    assert not execute("PRAGMA foreign_key_check")
    assert execute("PRAGMA integrity_check") == [("ok",)]

with tempfile.TemporaryDirectory(dir=".build") as root:
    run("write")
    run("read")
    current, = execute("SELECT current FROM areas")[0]
    first = block(current)["sections"][0]["chunks"][0]
    execute("UPDATE blocks SET data=x'00' WHERE id=?", (first,))
    run("missing")

# Use separate Swift processes so an in-memory ledger cannot mask a failed commit.
with tempfile.TemporaryDirectory(dir=".build") as root:
    for mode in ("write", "read"):
        subprocess.run(
            ["swift", "test", "-j", "4", "--filter", "warningReplay"],
            env=dict(os.environ, WARNING_REPLAY=str(Path(root).resolve()), REPLAY_MODE=mode),
            check=True,
        )

# The reader has no fixture path and must rely on the persisted archive.
if os.environ.get("TIDE_ARCHIVE"):
    with tempfile.TemporaryDirectory(dir=".build") as root:
        for mode in ("write", "read"):
            env = dict(os.environ, TIDE_REPLAY=str(Path(root).resolve()), REPLAY_MODE=mode)
            if mode == "read":
                del env["TIDE_ARCHIVE"]
            subprocess.run(
                ["swift", "test", "-j", "4", "--filter", "tideReplay"],
                env=env,
                check=True,
            )
else:
    print("Tide archive replay skipped. Set TIDE_ARCHIVE to the pinned ZIP for cold recovery.")

with tempfile.TemporaryDirectory(dir=".build") as root:
    for mode in ("legacy", "convert", "edit", "undo", "repair", "loss"):
        subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "passageReplay"],
            env=dict(os.environ, PASSAGE_REPLAY=str(Path(root).resolve()), REPLAY_MODE=mode),
            check=True,
        )

with tempfile.TemporaryDirectory(dir=".build") as root:
    for mode in ("seed", "local", "undo", "home", "restart"):
        subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "suggestionReplay"],
            env=dict(os.environ, SUGGEST_REPLAY=str(Path(root).resolve()), REPLAY_MODE=mode),
            check=True,
        )

with tempfile.TemporaryDirectory(dir=".build") as root:
    for mode in ("seed", "undo", "restore", "apply", "review", "pair", "confirm", "reuse", "loss"):
        subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "departureReplay"],
            env=dict(os.environ, TIME_REPLAY=str(Path(root).resolve()), REPLAY_MODE=mode),
            check=True,
        )

with tempfile.TemporaryDirectory(dir=".build") as root:
    for mode in ("write", "read"):
        subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "departureLandmarkReplay"],
            env=dict(os.environ, CROSSING_REPLAY=str(Path(root).resolve()), REPLAY_MODE=mode),
            check=True,
        )

with tempfile.TemporaryDirectory(dir=".build") as root:
    for mode in ("write", "reconnect", "reopen"):
        subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "refreshReplay"],
            env=dict(os.environ, REFRESH_ROOT=str(Path(root).resolve()), REFRESH_MODE=mode),
            check=True,
        )

with tempfile.TemporaryDirectory(dir=".build") as root:
    for mode in ("write", "approve", "correct", "reopen"):
        subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "fuelBoatReplay"],
            env=dict(os.environ, FUEL_ROOT=str(Path(root).resolve()), FUEL_MODE=mode),
            check=True,
        )

with tempfile.TemporaryDirectory(dir=".build") as root:
    for mode in ("seed", "suggest", "pair", "undo", "replace", "changed", "loss"):
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "stopPassageReplay"],
            env=dict(os.environ, STOP_PASSAGE_ROOT=str(Path(root).resolve()), REPLAY_MODE=mode),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        print(mode, result.stdout.decode(), flush=True)
        result.check_returncode()
        if b"Test stopPassageReplay() passed" not in result.stdout:
            raise RuntimeError(f"Missing stop passage replay result at {mode}")
