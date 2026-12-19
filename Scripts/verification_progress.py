"""Emit bounded test events. Raw logs remain in the runner's temporary directory."""
import os
import re
import signal
import subprocess
import time


XCTEST = re.compile(r"Test Case '[-+]\[[\w.]+ ([A-Za-z_]\w{0,119})\]' (started|passed|failed|skipped)\b")
SWIFT = re.compile(r"Test ([A-Za-z_]\w{0,119})\([^)]*\) (started|passed|failed|skipped)\b")
# Minutes without test milestones. A successful simulator case took almost 17 min.
LIMITS = {"package": 10, "audit": 15, "journey": 30}


class Progress:
    def __init__(self, label, now):
        self.label = label
        self.started = self.last = self.reported = now
        self.active = None
        self.completed = self.failures = 0

    def observe(self, line, now):
        match = XCTEST.search(line) or SWIFT.search(line)
        if not match:
            return
        test, event = match.groups()
        if event == "started" and self.active == test:
            return
        if event != "started" and test != self.active:
            return
        duration = 0 if event == "started" else int(now - self.last)
        self.last = now
        self.active = test if event == "started" else None
        self.completed += int(event != "started")
        self.failures += int(event == "failed")
        print(f"{self.label} {test} {event} {duration}s completed={self.completed} "
              f"failed={self.failures}", flush=True)

    def tick(self, now, kind, growing):
        # During compilation there are no test boundaries. Once a test starts,
        # repetitive logs must not keep a hung test alive indefinitely.
        building = not self.active and not self.completed
        if building and growing:
            self.last = now
        limit = 30 if building else LIMITS[kind]
        elapsed = int(now - self.last)
        if now - self.reported >= 60:
            self.reported = now
            state = self.active or ("preparing" if building else "between-tests")
            print(f"{self.label} {state} {elapsed}s since progress, completed={self.completed} "
                  f"failed={self.failures}, elapsed={int(now-self.started)}s", flush=True)
        return elapsed >= limit * 60


def stop_group(child):
    # Kill the whole command group, including any helpers that ignored TERM.
    try:
        os.killpg(child.pid, signal.SIGTERM)
        try:
            child.wait(timeout=10)
        except subprocess.TimeoutExpired:
            pass
        os.killpg(child.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    child.wait(timeout=10)


def run_logged(label, args, log, kind, interval=2):
    progress = Progress(label, time.monotonic())
    print(f"Starting {label}", flush=True)
    with log.open("wb") as writer, log.open("rb") as reader:
        child = subprocess.Popen(args, stdout=writer, stderr=subprocess.STDOUT, start_new_session=True)
        partial = b""
        try:
            while True:
                code = child.poll()
                now = time.monotonic()
                new = reader.read(1024 * 1024)
                lines = (partial + new).split(b"\n")
                partial = lines.pop()[-8192:]
                for line in lines:
                    progress.observe(line.decode(errors="replace"), now)
                if len(new) == 1024 * 1024:
                    continue
                if code is not None:
                    progress.observe(partial.decode(errors="replace"), now)
                    print(f"Finished {label} exit={code} elapsed={int(now-progress.started)}s", flush=True)
                    return code
                if progress.tick(now, kind, bool(new)):
                    reason = (f"{label} watchdog timeout during {progress.active or 'test preparation or transition'} "
                              f"after {int(now-progress.last)}s without progress")
                    print(f"::error::{reason}", flush=True)
                    stop_group(child)
                    writer.write(f"\nerror: {reason}\n".encode())
                    return 124
                time.sleep(interval)
        finally:
            if child.poll() is None:
                stop_group(child)
