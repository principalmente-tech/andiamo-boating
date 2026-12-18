"""Clean hosted simulator run. Only export synthetic scenes and bounded diagnostics."""
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

PHONES = {"current": "iPhone 17", "compact": "iPhone 17e", "large": "iPhone 17 Pro Max"}
SUITES = ["CoastTests", "IntegrationTests"]


def identity(sha, tree, run, attempt):
    repo = "principalmente-tech/andiamo-boating"
    return dict(repository=repo, event="push", branch="verification/51344253db0a9e02",
                workflow=".github/workflows/ios-verification.yml", sha=sha, tree=tree,
                url=f"https://github.com/{repo}/actions/runs/{run}", attempt=attempt)


def accept(expected, report):
    return (all(report.get(k) == v for k, v in expected.items())
            and report.get("conclusion") == "success" and report.get("images", 0) > 0
            and sorted(report.get("suites", [])) == sorted(SUITES + list(PHONES)))


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def run():
    env = os.environ
    temp = Path(env["RUNNER_TEMP"])
    folder = temp / "evidence"
    folder.mkdir()
    report = identity(output("git", "rev-parse", "HEAD"), output("git", "rev-parse", "HEAD^{tree}"),
                      env["GITHUB_RUN_ID"], env["GITHUB_RUN_ATTEMPT"])
    report.update(images=0, suites=[], conclusion="incomplete")

    def save():
        (folder / "report.json").write_text(json.dumps(report, indent=2))

    save()
    for key in ("repository", "event_name", "ref_name", "sha"):
        field = {"ref_name": "branch", "event_name": "event"}.get(key, key)
        if env["GITHUB_" + key.upper()] != report[field]:
            raise ValueError(key)
    if env["GITHUB_WORKFLOW_REF"].split("@")[0] != report["repository"] + "/" + report["workflow"]:
        raise ValueError("workflow path")
    version = output("xcodebuild", "-version")
    sdk = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version")
    inventory = [env["ImageVersion"], version, output("swift", "--version"),
                 output("xcodebuild", "-showsdks"), output("xcrun", "simctl", "list", "devices", "available")]
    (folder / "inventory.txt").write_text("\n".join(inventory))
    print(*inventory, sep="\n")
    if version.splitlines()[0] != "Xcode 26.6" or sdk != "26.5":
        raise ValueError("Unexpected Apple toolchain")
    lock = Path("Andiamo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
    lock.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile("Package.resolved", lock)

    def execute(name, args):
        print("Starting", name, flush=True)
        log = temp / (name + ".log")
        with log.open("w") as stream:
            result = subprocess.run(args, stdout=stream, stderr=subprocess.STDOUT)
        lines = log.read_text(errors="replace").splitlines()
        selected = [s for s in lines if re.search(
            r"error:|warning:|failed|passed after|Executed |skipped|Test Case |TEST ", s, re.I)]
        diagnostic = "\n".join(selected[:3000] + lines[-12:])
        diagnostic = re.sub(r"https?://\S+|\S+@\S+|/Users/[^/]+|[-+]?\d{1,3}\.\d{4,}", "[removed]", diagnostic)
        diagnostic = diagnostic.encode()[:500000].decode(errors="ignore")
        (folder / (name + ".txt")).write_text(diagnostic)
        print(name, result.returncode, diagnostic[:1500])
        return result.returncode == 0 and not any(re.search(r"\bskipped\b", s, re.I)
                                                  and not re.search(r"\b0 skipped", s) for s in selected)

    failed = False
    for suite in SUITES:
        if execute(suite, ["swift", "test", "--force-resolved-versions", "--filter", suite]):
            report["suites"].append(suite)
        else:
            failed = True
        save()
    project = ["-project", "Andiamo.xcodeproj", "-scheme", "Andiamo",
               "-onlyUsePackageVersionsFromResolvedFile", "CODE_SIGNING_ALLOWED=NO"]
    used = 0
    for name, device in PHONES.items():
        destination = f"platform=iOS Simulator,name={device},OS=26.5"
        report[name] = destination
        save()
        result = temp / (name + ".xcresult")
        args = project + ["-destination", destination]
        if not execute(name, ["xcodebuild", "clean", "build", "test", *args,
                              "-parallel-testing-enabled", "NO", "-resultBundlePath", result]):
            failed = True
        if not result.exists():
            break
        summary = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "summary",
                                    "--path", result))
        counts = {k: summary[k] for k in ("totalTestCount", "passedTests", "failedTests", "skippedTests")}
        report[name + "Tests"] = counts
        save()
        export = temp / (name + "-attachments")
        output("xcrun", "xcresulttool", "export", "attachments", "--path", result,
               "--output-path", export)
        before = report["images"]
        for item in json.loads((export / "manifest.json").read_text()):
            for attachment in item["attachments"]:
                title = attachment["suggestedHumanReadableName"]
                if not any(marker in title for marker in ("·", "MOB ", "Opening chart", "Local search", "New passage", "Independent return", "Later blocked crossing")):
                    continue
                source = export / attachment["exportedFileName"]
                image = temp / "scene.jpg"
                output("sips", "-s", "format", "jpeg", "-s", "formatOptions", "75",
                       str(source), "--out", image)
                used += image.stat().st_size
                if used > 89 * 1024**2:
                    raise ValueError("Incomplete capture at size cap")
                report["images"] += 1
                title = re.sub(r"[^\w .·()-]", "_", title)
                image.rename(folder / f"{name}-{report['images']}-{title[:120]}.jpg")
        if counts["totalTestCount"] != counts["passedTests"] or not counts["passedTests"] or before == report["images"]:
            failed = True
        else:
            report["suites"].append(name)
        save()
    if failed or len(report["suites"]) != 5:
        raise SystemExit("Incomplete simulator verification")
    report["conclusion"] = "success"
    save()


if __name__ == "__main__":
    run()
