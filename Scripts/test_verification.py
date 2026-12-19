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


if __name__ == "__main__":
    unittest.main()
