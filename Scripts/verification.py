"""Clean hosted simulator run. Only export synthetic scenes and bounded diagnostics."""
import json
import os
import re
import shutil
import subprocess
import time
import sys
from pathlib import Path

from verification_progress import run_logged

PHONES = {"current": "iPhone 17", "compact": "iPhone 17e", "large": "iPhone 17 Pro Max"}
SUITES = ["CoastTests", "IntegrationTests"]


def ui_groups():
    source = Path(__file__).resolve().parents[1] / "UITests/AndiamoUITests.swift"
    all_tests = re.findall(r"\bfunc (test\w+)\(", source.read_text())
    audits = ["testOpeningPlanningAudit", "testFuelAudit", "testSeparateClearanceAudit", "testStayAndAlarmDecisions"]
    if len(set(all_tests)) != len(all_tests) or not set(audits).issubset(all_tests):
        raise ValueError("Unexpected UI test list")
    return audits, [test for test in all_tests if test not in audits]


def ui_batches():
    audits, journeys = ui_groups()
    # Reuse one build and one simulator. Each test belongs to exactly one batch.
    ordered = sorted(journeys)
    return [audits] + [ordered[i * len(ordered) // 4:(i + 1) * len(ordered) // 4] for i in range(4)]


UI = ["decisions", "journey1", "journey2", "journey3", "journey4"]


def log_name(phone, stage):
    if stage in SUITES:
        return stage
    return phone if stage == "journey1" else phone + "-" + stage


def identity(sha, tree, run, attempt):
    repo = "principalmente-tech/andiamo-boating"
    return dict(repository=repo, event="push", branch="verification/51344253db0a9e02",
                workflow=".github/workflows/ios-verification.yml", sha=sha, tree=tree,
                url=f"https://github.com/{repo}/actions/runs/{run}", attempt=attempt)


def accept(expected, report):
    return (all(report.get(k) == v for k, v in expected.items())
            and report.get("conclusion") == "success" and report.get("images", 0) > 0 and report.get("profiles") is True
            and sorted(report.get("suites", [])) == sorted(SUITES + list(PHONES)))


def validate_matrix(root, expected):
    folders = sorted(root.glob("native-*"))
    if len(folders) != len(PHONES):
        return False
    combined = dict(expected, suites=[], profiles=False, images=0, conclusion="success")
    for phone in PHONES:
        folder = root / f"native-{phone}-{expected['sha']}-{expected['attempt']}"
        file = folder / "report.json"
        if not file.is_file():
            return False
        report = json.loads(file.read_text())
        if (any(report.get(k) != v for k, v in expected.items())
                or report.get("conclusion") != "success"
                or not verify_files(folder, report, phone)):
            return False
        combined["images"] += report["images"]
        combined["suites"].extend(report["suites"])
        if phone == "current":
            combined["profiles"] = report.get("profiles")
    return accept(expected, combined)


def cold_matches(live, cold):
    return (all(key in live and live[key] == cold.get(key) for key in ("features", "holes", "forecastSeries"))
            and cold.get("responses") == cold.get("responseBytes") == 0
            and cold.get("requests", 0) >= 2 and cold.get("restoredSelection") == 1
            and cold.get("stops") == 1 and cold.get("sections", 0) >= 2
            and cold.get("injectedHazardEvents", 0) > 0 and cold.get("gaps", 0) > 0)


def verify_files(folder, report, phone=None):
    if sum(p.stat().st_size for p in folder.iterdir()) > 32 * 1024**2:
        return False
    images = list(folder.glob("*.jpg"))
    if len(images) != report.get("images") or any(p.stat().st_size == 0 for p in images):
        return False
    phones = [phone] if phone else list(PHONES)
    suites = SUITES if "current" in phones else []
    if sorted(report.get("suites", [])) != sorted(suites + phones):
        return False
    required = ["inventory.txt"] + [name + ".txt" for name in suites + phones]
    # Older snapshots used one journey invocation. Preserve independent validation
    # of their original counts and files during the transition.
    layout = report.get("layout", 1)
    if layout not in (1, 2):
        return False
    groups = ui_batches() if layout == 2 else ui_groups()
    required.extend(name + "-decisions.txt" for name in phones)
    if layout == 2:
        required.extend(log_name(name, stage) + ".txt" for name in phones for stage in UI[2:])
    for name in phones:
        if report.get(name) != f"platform=iOS Simulator,name={PHONES[name]},OS=26.5":
            return False
        if layout == 2 and not 0 < report.get("auditImages", 0) < report.get("images", 0):
            return False
        counts = report.get(name + "Tests", {})
        if report.get(name + "Groups") != [len(group) for group in groups]:
            return False
        if (counts.get("totalTestCount", 0) != sum(report[name + "Groups"])
                or counts["totalTestCount"] != counts.get("passedTests")):
            return False
        scenes = [p.name for p in images if p.name.startswith(name + "-")]
        for marker in ("Day", "Night", "standard", "largest", "Collapsed", "Inspector",
                       "Full list", "Guidance", "Detour", "Fuel", "stay-review", "alarm-return"):
            if not any(marker in scene for scene in scenes):
                return False
    for coast in (("Liguria", "Cyrenaica") if suites else ()):
        for suffix in (".json", "-cold.json"):
            path = folder / (coast + suffix)
            if not path.is_file():
                return False
            metrics = json.loads(path.read_text())
            if metrics.get("complete") != 1 or not metrics.get("features"):
                return False
            if suffix == "-cold.json":
                if coast == "Liguria" and (metrics.get("divertedSections", 0) < 3 or metrics.get("divertedStops") != 1):
                    return False
                if coast == "Cyrenaica" and not 0 <= metrics.get("route20NMMS", -1) <= 3000:
                    return False
                if not cold_matches(live, metrics):
                    return False
            else:
                live = metrics
                if not live.get("responseBytes") or not live.get("peakRSS"):
                    return False
    return all((folder / file).is_file() and (folder / file).stat().st_size for file in required)


def output(*args):
    return subprocess.check_output(args, text=True, timeout=240).strip()


def interrupted_audit(log):
    errors = [line for line in log.splitlines() if "error:" in line]
    return (bool(errors) and not re.search(r"Audit finding (?!timeout )|XCTAssert|Fatal error", log)
            and all("kAXErrorIPCTimeout" in error or
                    "com.apple.xcode.xctest.accessibilityAudit Code=-56 " in error
                    for error in errors))


def restart(device):
    # Start the journeys with a fresh SpringBoard after the accessibility scans.
    output("xcrun", "simctl", "shutdown", device)
    output("xcrun", "simctl", "bootstatus", device, "-b")


def boot(model):
    devices = json.loads(output("xcrun", "simctl", "list", "devices", "available", "-j"))
    phone, = [d for d in devices["devices"]["com.apple.CoreSimulator.SimRuntime.iOS-26-5"]
              if d["name"] == model]
    output("xcrun", "simctl", "bootstatus", phone["udid"], "-b")
    return phone["udid"]


def diagnostic_scenes(device, build, folder, name):
    """Keep simulator-only captures separate from XCTest evidence after bootstrap failure."""
    sim = ["xcrun", "simctl"]
    bundle = "org.andiamo.chart"
    output(*sim, "install", device, build / "Build/Products/Debug-iphonesimulator/Andiamo.app")
    for title, mode, size, level, extra in [
        ("opening", "Day", "standard", "Collapsed", []),
        ("harbor", "Day", "standard", "Collapsed", []),
        ("bay", "Day", "standard", "Inspector", ["--bays"]),
        ("return", "Day", "largest", "Inspector", ["--departures", "0"]),
        ("helm", "Day", "largest", "Collapsed", ["--guided", "held"]),
        ("stay", "Day", "standard", "Inspector", ["--guided", "stay"]),
        ("detour", "Day", "standard", "Full list", ["--guided", "detour"]),
        ("alarm", "Night", "largest", "Full list", ["--guided", "alarm-return"]),
    ]:
        args = [] if title == "opening" else ["--busy", mode, size, level, *extra]
        output(*sim, "launch", "--terminate-running-process", device, bundle, *args)
        time.sleep(6)
        frame = build / "diagnostic.png"
        output(*sim, "io", device, "screenshot", str(frame))
        image = build / "diagnostic.jpg"
        output("sips", "-s", "format", "jpeg", "-s", "formatOptions", "80",
               str(frame), "--out", str(image))
        if image.stat().st_size + sum(p.stat().st_size for p in folder.glob("*.jpg")) <= 29 * 1024**2:
            image.rename(folder / f"diagnostic-{name}-{title}.jpg")
        subprocess.run([*sim, "terminate", device, bundle], check=False, timeout=120)


def profiles(build, folder):
    devices = json.loads(output("xcrun", "simctl", "list", "devices", "available", "-j"))
    phone, = [d for d in devices["devices"]["com.apple.CoreSimulator.SimRuntime.iOS-26-5"]
              if d["name"] == PHONES["current"]]
    sim = ["xcrun", "simctl"]
    device = phone["udid"]
    bundle = "org.andiamo.chart"
    output(*sim, "bootstatus", device, "-b")
    output(*sim, "install", device, build / "Build/Products/Debug-iphonesimulator/Andiamo.app")
    data = Path(output(*sim, "get_app_container", device, bundle, "data")) / "Documents"
    complete = True
    for coast in ("Liguria", "Cyrenaica"):
        for cold in (False, True):
            print(f"Profiling {coast} {'offline' if cold else 'online'}", flush=True)
            file = data / (coast + ("-cold" if cold else "") + ".json")
            if file.exists():
                raise ValueError("Unexpected prior data")
            env = dict(os.environ, SIMCTL_CHILD_ANDIAMO_PROFILE=coast,
                       SIMCTL_CHILD_ANDIAMO_DENY_NETWORK=str(int(cold)))
            subprocess.run([*sim, "launch", "--terminate-running-process", device, bundle],
                           env=env, check=True, timeout=120)
            deadline = time.monotonic() + (240 if cold else 600)
            while not file.exists() and time.monotonic() < deadline:
                time.sleep(1)
            output(*sim, "terminate", device, bundle)
            if not file.exists():
                complete = False
                break
            metrics = json.loads(file.read_text())
            if not all(type(value) is int for value in metrics.values()):
                raise ValueError("Unredacted metrics")
            (folder / file.name).write_text(json.dumps(metrics, indent=2))
            if not metrics["complete"]:
                complete = False
                break
    return complete



def checkpoint(folder, stage, phone):
    """Early diagnostic preview only. Reserve 1 MiB per job for all seven previews."""
    target = folder.parent / "checkpoints" / stage
    target.mkdir(parents=True)
    label = log_name(phone, stage)
    for stem in ("report.json", label + ".txt", label + "-stack.txt"):
        path = folder / stem
        if path.is_file():
            (target / stem).write_bytes(path.read_bytes()[-8192:])
    if stage in UI and (folder / (label + ".txt")).exists():
        earliest = (folder / (label + ".txt")).stat().st_mtime_ns
        images = sorted((path for path in folder.glob("*.jpg") if path.stat().st_mtime_ns >= earliest),
                        key=lambda path: path.stat().st_mtime_ns)
        if images and images[-1].stat().st_size <= 96000:
            shutil.copyfile(images[-1], target / images[-1].name)


def run_stage(stage):
    env = os.environ
    temp = Path(env["RUNNER_TEMP"])
    folder = temp / "evidence"
    phone = env["PHONE"]
    suites = SUITES if phone == "current" else []
    stages = ["prepare", *suites, *UI, "profiles", "finish"]
    if stage not in stages:
        raise ValueError("Unknown verification stage")
    report = identity(output("git", "rev-parse", "HEAD"), output("git", "rev-parse", "HEAD^{tree}"),
                      env["GITHUB_RUN_ID"], env["GITHUB_RUN_ATTEMPT"])
    if stage == "prepare":
        folder.mkdir()
        report.update(layout=2, images=0, suites=[], conclusion="incomplete", separateChecks=[])
    else:
        saved = json.loads((folder / "report.json").read_text())
        if any(saved.get(k) != v for k, v in report.items()) or saved["conclusion"] != "incomplete":
            raise ValueError("Unexpected verification snapshot")
        report = saved

    def save():
        (folder / "report.json").write_text(json.dumps(report, indent=2))

    for key in ("repository", "event_name", "ref_name", "sha"):
        field = {"ref_name": "branch", "event_name": "event"}.get(key, key)
        if env["GITHUB_" + key.upper()] != report[field]:
            raise ValueError(key)
    if env["GITHUB_WORKFLOW_REF"].split("@")[0] != report["repository"] + "/" + report["workflow"]:
        raise ValueError("workflow path")
    if stage == "prepare":
        version = output("xcodebuild", "-version")
        sdk = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version")
        inventory = [env["ImageVersion"], version, output("swift", "--version"),
                     output("xcodebuild", "-showsdks"), output("xcrun", "simctl", "list", "devices", "available")]
        (folder / "inventory.txt").write_text("\n".join(inventory))
        print(version.splitlines()[0], "SDK", sdk, flush=True)
        if version.splitlines()[0] != "Xcode 26.6" or sdk != "26.5":
            raise ValueError("Unexpected Apple toolchain")
        lock = Path("Andiamo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        lock.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile("Package.resolved", lock)
        save()
        return

    def execute(name, args):
        log = temp / (name + ".log")
        kind = "package" if name in SUITES else "audit" if stage == "decisions" else "journey"
        code = run_logged(name, args, log, kind)
        if code and name in SUITES:
            crashes = Path.home() / "Library/Logs/DiagnosticReports"
            for crash in sorted(crashes.glob("*Andiamo*.ips"), key=lambda f: f.stat().st_mtime, reverse=True):
                if crash.stat().st_mtime < log.stat().st_mtime - 90:
                    break
                try:
                    payload = json.loads(crash.read_text().split("\n", 1)[1])
                    stack = payload["threads"][payload["faultingThread"]]["frames"]
                    symbols = [frame.get("symbol", "?")[:250] for frame in stack[:45]]
                    (folder / (name + "-stack.txt")).write_text("\n".join(symbols))
                    break
                except (KeyError, IndexError, ValueError):
                    continue
        lines = log.read_text(errors="replace").splitlines()
        selected = [s for s in lines if re.search(
            r"Audit finding|Interaction count|error:|warning:|failed|passed after|Executed |skipped|Test Case |TEST |SwiftDriver |Fatal error|recorded an issue|signal |^\s*\d+\s+0x", s, re.I)]
        # Keep the last failure even if a long build filled the earlier log.
        diagnostic = "\n".join(selected[-3000:] + lines[-40:])
        diagnostic = re.sub(r"https?://\S+|\S+@\S+|/Users/[^/]+|[-+]?\d{1,3}\.\d{4,}", "[removed]", diagnostic)
        limit = 500000 if name in SUITES else 128000
        diagnostic = diagnostic.encode()[-limit:].decode(errors="ignore")
        (folder / (name + ".txt")).write_text(diagnostic)
        if code:
            print(f"Failure in {name}, see checkpoint and final diagnostics", flush=True)
        if name in SUITES:
            external = {"liveTides", "tideReplay", "liveWarningFeeds", "liveReleaseIndex",
                        "liveLegEvidence", "liveLegSeabed", "warningReplay", "realOfflineRepair"}
            for line in lines:
                if " skipped." in line:
                    match = re.search(r"Test (\w+)\(\) skipped", line)
                    if not match or match[1] not in external:
                        return False
                    report["separateChecks"].append(match[1])
            if not any(re.search(r"Test run with [1-9]\d* tests? .*passed", s) for s in lines):
                return False
        return code == 0

    if stage in SUITES:
        suite = stage
        if execute(suite, ["swift", "test", "--force-resolved-versions", "--no-parallel", "-Xswiftc", "-Osize", "--filter", suite]):
            report["suites"].append(suite)
        save()
        if suite not in report["suites"]:
            raise SystemExit(f"{suite} did not pass")
        return

    if stage == "finish":
        if (sum(p.stat().st_size for p in folder.iterdir()) > 31 * 1024**2
                or not verify_files(folder, report, phone)):
            raise SystemExit("Incomplete simulator verification")
        report["conclusion"] = "success"
        save()
        return

    name = phone
    if stage == "profiles":
        if name == "current" and report.get(name + "Groups"):
            report["profiles"] = profiles(temp / "build", folder)
            save()
            if not report["profiles"]:
                raise SystemExit("Incomplete profiles")
        if (temp / "device-id").exists():
            output("xcrun", "simctl", "shutdown", (temp / "device-id").read_text())
        return

    index = UI.index(stage)
    tests = ui_batches()[index]
    used = sum(p.stat().st_size for p in folder.glob(name + "-*.jpg"))
    project = ["-project", "Andiamo.xcodeproj", "-scheme", "Andiamo",
               "-onlyUsePackageVersionsFromResolvedFile", "CODE_SIGNING_ALLOWED=NO",
               "ONLY_ACTIVE_ARCH=YES", "SWIFT_ENABLE_EXPLICIT_MODULES=NO", "SWIFT_OPTIMIZATION_LEVEL=-Osize"]
    destination = f"platform=iOS Simulator,name={PHONES[name]},OS=26.5"
    if index == 0:
        report[name] = destination
        (temp / "device-id").write_text(boot(PHONES[name]))
        report[name + "Tests"] = dict(totalTestCount=0, passedTests=0, failedTests=0, skippedTests=0)
        report[name + "Groups"] = []
        save()
    if report[name + "Groups"] != [len(group) for group in ui_batches()[:index]]:
        raise SystemExit("Previous UI batches incomplete")
    counts = report[name + "Tests"]
    device_id = (temp / "device-id").read_text()
    if index == 1:
        restart(device_id)
    label = log_name(name, stage)
    args = project + ["-destination", destination, "-derivedDataPath", temp / "build"]
    common = [*args, "-parallel-testing-enabled", "NO"]
    result = temp / (label + ".xcresult")
    actions = ["clean", "build", "test"] if index == 0 else ["test-without-building"]
    checks = ["-only-testing:AndiamoUITests/AndiamoUITests/" + test for test in tests]
    passed = execute(label, ["xcodebuild", *actions, *common, *checks,
                             "-resultBundlePath", result])
    if not passed and index == 0 and interrupted_audit((temp / (label + ".log")).read_text(errors="replace")):
        # Keep the failed scan visible. Count only a complete fresh group after reboot.
        (folder / (label + ".txt")).rename(folder / (label + "-interrupted.txt"))
        report["interruptedAudit"] = True
        save()
        restart(device_id)
        result = temp / (label + "-reboot.xcresult")
        passed = execute(label, ["xcodebuild", "test-without-building", *common, *checks,
                                 "-resultBundlePath", result])
    if not result.exists():
        raise SystemExit("Missing Xcode result")
    summary = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "summary",
                                "--path", result))
    for key in counts:
        counts[key] += summary[key]
    report[name + "Groups"].append(summary["totalTestCount"])
    save()
    if not summary["totalTestCount"]:
        raise SystemExit("No UI tests executed")
    before = report["images"]
    export = temp / (label + "-attachments")
    output("xcrun", "xcresulttool", "export", "attachments", "--path", result,
           "--output-path", export)
    for item in json.loads((export / "manifest.json").read_text()):
        for attachment in item["attachments"]:
            title = attachment["suggestedHumanReadableName"]
            if not any(marker in title for marker in ("·", "MOB ", "Opening chart", "Local search", "New passage", "Independent return", "Later blocked crossing")):
                continue
            source = export / attachment["exportedFileName"]
            image = temp / "scene.jpg"
            for size, quality in [(1390, 68), (1100, 60), (900, 52)]:
                output("sips", "-Z", str(size), "-s", "format", "jpeg", "-s", "formatOptions",
                       str(quality), str(source), "--out", image)
                if image.stat().st_size <= 96000:
                    break
            used += image.stat().st_size
            if used + sum(p.stat().st_size for p in folder.glob("diagnostic-*.jpg")) > 29 * 1024**2:
                raise ValueError("Incomplete capture at size cap")
            report["images"] += 1
            title = re.sub(r"[^\w .·()-]", "_", title)
            image.rename(folder / f"{name}-{report['images']}-{title[:120]}.jpg")
    save()
    if before == report["images"] and summary["failedTests"]:
        diagnostic_scenes(device_id, temp / "build", folder, name)
    shutil.rmtree(export)
    shutil.rmtree(result)
    if (not passed or (index == 0 and before == report["images"])
            or summary["totalTestCount"] != len(tests)
            or summary["passedTests"] != len(tests) or summary["skippedTests"]):
        raise SystemExit(f"Incomplete {stage}")
    if index == len(UI) - 1:
        if report["images"] == report["auditImages"]:
            raise SystemExit("No journey screenshots")
        report["suites"].append(name)
        save()
    elif index == 0:
        report["auditImages"] = report["images"]
        save()


def run(stage):
    try:
        run_stage(stage)
    finally:
        if stage in SUITES + UI:
            checkpoint(Path(os.environ["RUNNER_TEMP"]) / "evidence", stage, os.environ["PHONE"])


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--stage":
        run(sys.argv[2])
    elif len(sys.argv) == 1:
        packages = SUITES if os.environ["PHONE"] == "current" else []
        for stage in ["prepare", *packages, *UI, "profiles", "finish"]:
            run(stage)
    else:
        _, directory, sha, tree, run_id, attempt = sys.argv
        root = Path(directory)
        if not validate_matrix(root, identity(sha, tree, run_id, attempt)):
            raise SystemExit("Unverified snapshot")
