"""Terminate between pending incidents, recording, explicit recovery and clearing."""

import os
import subprocess
import tempfile
from pathlib import Path

PRIVATE_VALUES = (b"14.123", b"65584ee9-d1eb-4db8-b031-209f22ba3e72", b"europe/rome")

with tempfile.TemporaryDirectory(dir=".build") as folder:
    for mode in ("legacy", "waiting", "seed", "recover", "read", "cleared"):
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "freeTripOfflineReplay"],
            env=dict(
                os.environ,
                ANDIAMO_DENY_NETWORK="1",
                TRIP_REPLAY=str(Path(folder).resolve()),
                REPLAY_MODE=mode,
            ),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        if any(value in result.stdout.lower() for value in PRIVATE_VALUES):
            raise RuntimeError(f"Private trip data in {mode} diagnostics")
        print(mode, result.stdout.decode(), flush=True)
        result.check_returncode()
        if b"Test freeTripOfflineReplay() passed" not in result.stdout:
            raise RuntimeError("Missing trip replay result")

with tempfile.TemporaryDirectory(dir=".build") as folder:
    for mode in ("direct", "restart", "read"):
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "guidanceOfflineReplay"],
            env=dict(
                os.environ,
                ANDIAMO_DENY_NETWORK="1",
                GUIDANCE_REPLAY=str(Path(folder).resolve()),
                REPLAY_MODE=mode,
            ),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        if any(value in result.stdout.lower() for value in PRIVATE_VALUES + (b"cala", b"40.05")):
            raise RuntimeError(f"Private guidance data in {mode} diagnostics")
        result.check_returncode()
        if b"Test guidanceOfflineReplay() passed" not in result.stdout:
            raise RuntimeError("Missing guidance replay result")
        print("Guidance", mode, "passed", flush=True)

with tempfile.TemporaryDirectory(dir=".build") as folder:
    for mode in ("divert", "inspect"):
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "detourOfflineReplay"],
            env=dict(
                os.environ,
                ANDIAMO_DENY_NETWORK="1",
                DETOUR_REPLAY=str(Path(folder).resolve()),
                REPLAY_MODE=mode,
            ),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        if any(value in result.stdout.lower() for value in PRIVATE_VALUES + (b"cala", b"40.05")):
            raise RuntimeError(f"Private detour data in {mode} diagnostics")
        result.check_returncode()
        if b"Test detourOfflineReplay() passed" not in result.stdout:
            raise RuntimeError("Missing detour replay result")
        print("Detour", mode, "passed", flush=True)

with tempfile.TemporaryDirectory(dir=".build") as folder:
    for mode in ("start", "return", "delete"):
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "alarmOfflineReplay"],
            env=dict(
                os.environ,
                ANDIAMO_DENY_NETWORK="1",
                ALARM_REPLAY=str(Path(folder).resolve()),
                REPLAY_MODE=mode,
            ),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        if any(value in result.stdout.lower() for value in PRIVATE_VALUES + (b"private123", b"bulletin copies")):
            raise RuntimeError(f"Private alarm data in {mode} diagnostics")
        result.check_returncode()
        if b"Test alarmOfflineReplay() passed" not in result.stdout:
            raise RuntimeError("Missing alarm replay result")
        print("Alarm", mode, "passed", flush=True)

with tempfile.TemporaryDirectory(dir=".build") as folder:
    for mode in ("swim", "resume", "delete"):
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "arrivalOfflineReplay"],
            env=dict(
                os.environ,
                ANDIAMO_DENY_NETWORK="1",
                ARRIVAL_REPLAY=str(Path(folder).resolve()),
                REPLAY_MODE=mode,
            ),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        private = PRIVATE_VALUES + (b"cala", b"40.05", b"private123", b"bulletin copies")
        if any(value in result.stdout.lower() for value in private):
            raise RuntimeError(f"Private arrival data in {mode} diagnostics")
        result.check_returncode()
        if b"Test arrivalOfflineReplay() passed" not in result.stdout:
            raise RuntimeError("Missing arrival replay result")
        print("Arrival", mode, "passed", flush=True)

with tempfile.TemporaryDirectory(dir=".build") as folder:
    for mode in ("draft", "follow", "history"):
        result = subprocess.run(
            ["swift", "test", "--skip-build", "--filter", "planHomeOfflineReplay"],
            env=dict(
                os.environ,
                ANDIAMO_DENY_NETWORK="1",
                HOME_REPLAY=str(Path(folder).resolve()),
                REPLAY_MODE=mode,
            ),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        private = PRIVATE_VALUES + (b"cala", b"40.05", b"private123", b"bulletin copies")
        if any(value in result.stdout.lower() for value in private):
            raise RuntimeError(f"Private home data in {mode} diagnostics")
        result.check_returncode()
        if b"Test planHomeOfflineReplay() passed" not in result.stdout:
            raise RuntimeError("Missing home replay result")
        print("Home", mode, "passed", flush=True)
