import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from verification import accept, identity, verify_files


class Verification(unittest.TestCase):
    def test_incomplete_artifacts(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.assertFalse(verify_files(root, {"images": 3}))
            for label in ("compact", "current", "large"):
                (root / (label + "-1.jpg")).write_bytes(b"")
            self.assertFalse(verify_files(root, {"images": 3}))

    def test_missing_device(self):
        from verification import validate_matrix
        with TemporaryDirectory() as tmp:
            expected = identity("a"*40, "b"*40, "123", "1")
            self.assertFalse(validate_matrix(Path(tmp), expected))

    def test_complete_ui_partition(self):
        from verification import ui_groups
        audits, journeys = ui_groups()
        self.assertEqual(len(audits), 4)
        self.assertGreaterEqual(len(journeys), 22)
        self.assertFalse(set(audits) & set(journeys))
        self.assertIn("testStayAndAlarmDecisions", audits)
        self.assertIn("testMOBPriority", journeys)

    def test_fresh_journey_host(self):
        from unittest.mock import patch, call
        from verification import restart
        with patch("verification.output") as command:
            restart("device")
            self.assertEqual(command.call_args_list, [
                call("xcrun", "simctl", "shutdown", "device"),
                call("xcrun", "simctl", "bootstatus", "device", "-b")])

    def test_interrupted_audit(self):
        from verification import interrupted_audit
        timeout = "error: Failed to get list of active applications: Accessibility error kAXErrorIPCTimeout"
        self.assertTrue(interrupted_audit(timeout))
        self.assertTrue(interrupted_audit("error: com.apple.xcode.xctest.accessibilityAudit Code=-56 "))
        for failure in ["", "error: XCTAssertTrue failed", "error: hit area", "error: app crashed",
                        timeout + "\nerror: XCTAssertEqual failed", timeout + "\nAudit finding contrast"]:
            self.assertFalse(interrupted_audit(failure))

    def test_cold_matches(self):
        from verification import cold_matches
        live = dict(features=17, holes=0, forecastSeries=4)
        cold = dict(live, restoredSelection=1, stops=1, gaps=2, sections=2,
                    injectedHazardEvents=1, responses=0, responseBytes=0, requests=2)
        self.assertTrue(cold_matches(live, cold))
        for key in cold:
            partial = cold.copy()
            del partial[key]
            self.assertFalse(cold_matches(live, partial), key)
        for key, value in dict(features=14, responses=1, requests=1, restoredSelection=0,
                               forecastSeries=3, stops=0, injectedHazardEvents=0).items():
            self.assertFalse(cold_matches(live, dict(cold, **{key: value})), key)

    def test_exact_snapshot(self):
        expected = identity("a"*40, "b"*40, "123", "1")
        evidence = dict(expected, conclusion="success", suites=["CoastTests", "IntegrationTests",
                        "compact", "current", "large"], profiles=True, images=12)
        self.assertTrue(accept(expected, evidence))
        for key, bad in dict(sha="c"*40, tree="a"*40, workflow="other", conclusion="cancelled",
                             images=0, suites=["current"], attempt="2").items():
            self.assertFalse(accept(expected, dict(evidence, **{key: bad})))
        for key in evidence:
            partial = evidence.copy()
            partial.pop(key)
            self.assertFalse(accept(expected, partial))


class ProgressTests(unittest.TestCase):
    def test_progress_and_timeouts(self):
        from contextlib import redirect_stdout
        from io import StringIO
        from verification_progress import Progress
        log = StringIO()
        with redirect_stdout(log):
            p = Progress("current", 0)
            self.assertFalse(p.tick(1799, "journey", True))
            self.assertTrue(p.tick(3599, "journey", False))
            p.observe("Test Case '-[AndiamoUITests.AndiamoUITests testMOB]' started.", 3600)
            p.observe("noise secret Test Case '-[SomeType testMOB]' started.", 3800)
            self.assertFalse(p.tick(4610, "journey", True))
            self.assertTrue(p.tick(5400, "journey", True))
            p.observe("Test Case '-[AndiamoUITests.AndiamoUITests testMOB]' failed (1800s).", 5401)
            p.observe("◇ Test trip() started.", 5402)
            p.observe("✔ Test trip() passed after 0.041 seconds.", 5403)
            self.assertEqual((p.completed, p.failures, p.active), (2, 1, None))
            self.assertTrue(p.tick(6003, "package", False))
            self.assertFalse(p.tick(6003, "audit", False))
        self.assertNotIn("secret", log.getvalue())
        self.assertIn("testMOB 1010s", log.getvalue())

    def test_real_process_failure_and_stall(self):
        import sys
        from unittest.mock import patch
        from verification_progress import run_logged
        with TemporaryDirectory() as tmp:
            log = Path(tmp) / "case.log"
            command = [sys.executable, "-uc", "print('◇ Test trip() started.'); "]
            self.assertEqual(run_logged("suite", command[:2] + [command[2] + "exit(7)"],
                                        log, "package", .01), 7)
            with patch.dict("verification_progress.LIMITS", package=0):
                self.assertEqual(run_logged("suite", command[:2] + [command[2] + "import time; time.sleep(10)"],
                                            log, "package", .01), 124)
            self.assertIn("watchdog timeout during trip", log.read_text())

    def test_batches_and_checkpoints(self):
        from verification import checkpoint, ui_groups, ui_batches
        audits, journeys = ui_groups()
        first, *batches = ui_batches()
        self.assertEqual(audits, first)
        self.assertEqual(len(batches), 4)
        self.assertEqual(sum(batches, []), sorted(journeys))
        with TemporaryDirectory() as tmp:
            folder = Path(tmp) / "evidence"
            folder.mkdir()
            (folder / "report.json").write_text("{}")
            (folder / "compact.txt").write_text("a" * 50000 + "last failure")
            (folder / "compact.log").write_text("private")
            (folder / "compact-1.jpg").write_bytes(b"image")
            checkpoint(folder, "journey1", "compact")
            files = folder.parent / "checkpoints" / "journey1"
            self.assertEqual(sorted(p.name for p in files.iterdir()),
                             ["compact-1.jpg", "compact.txt", "report.json"])
            self.assertTrue((files / "compact.txt").read_text().endswith("last failure"))
            self.assertLessEqual((files / "compact.txt").stat().st_size, 8192)

    def test_split_simulator_gate(self):
        import json
        import os
        from unittest.mock import patch
        import verification as v

        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = dict(RUNNER_TEMP=tmp, PHONE="compact", GITHUB_RUN_ID="1", GITHUB_RUN_ATTEMPT="1",
                       GITHUB_REPOSITORY="principalmente-tech/andiamo-boating", GITHUB_EVENT_NAME="push",
                       GITHUB_REF_NAME="verification/51344253db0a9e02", GITHUB_SHA="a"*40, ImageVersion="test")
            env["GITHUB_WORKFLOW_REF"] = env["GITHUB_REPOSITORY"] + "/.github/workflows/ios-verification.yml@ref"
            sizes = []
            def command(label, args, log, kind):
                sizes.append(sum(str(x).startswith("-only-testing:") for x in args))
                Path(args[-1]).mkdir()
                log.write_text("Test Case passed")
                return 0

            def tool(*args):
                if args[0] == "git":
                    return "a"*40
                if args[0] == "xcodebuild":
                    return "Xcode 26.6"
                if "summary" in args:
                    return json.dumps(dict(totalTestCount=sizes[-1], passedTests=sizes[-1],
                                           failedTests=0, skippedTests=0))
                if "attachments" in args:
                    args[-1].mkdir()
                    title = ("Day Night standard largest Collapsed Inspector Full list "
                             "Guidance Detour Fuel stay-review alarm-return ·")
                    (args[-1] / "manifest.json").write_text(json.dumps(
                        [{"attachments": [{"suggestedHumanReadableName": title, "exportedFileName": "file"}]}]))
                if args[0] == "sips":
                    args[-1].write_bytes(b"scene")
                return "26.5"

            old = Path.cwd()
            with patch.dict(os.environ, env), patch.object(v, "output", tool), \
                    patch.object(v, "run_logged", command), patch.object(v, "boot", return_value="device"):
                try:
                    os.chdir(root)
                    Path("Package.resolved").write_text("{}")
                    v.run("prepare")
                    v.run("decisions")
                    with self.assertRaises(SystemExit):
                        v.run("finish")
                    for stage in v.UI[1:]:
                        v.run(stage)
                    v.run("profiles")
                    v.run("finish")
                    report = json.loads((root / "evidence/report.json").read_text())
                    self.assertEqual(report["conclusion"], "success")
                    self.assertEqual(sizes, list(map(len, v.ui_batches())))
                    evidence = root / "evidence"
                    legacy = dict(report, compactGroups=list(map(len, v.ui_groups())))
                    self.assertFalse(v.verify_files(evidence, legacy, "compact"))
                    del legacy["layout"]
                    self.assertTrue(v.verify_files(evidence, legacy, "compact"))
                    (evidence / "compact-journey3.txt").write_text("")
                    self.assertFalse(v.verify_files(evidence, report, "compact"))
                finally:
                    os.chdir(old)


if __name__ == "__main__":
    unittest.main()
