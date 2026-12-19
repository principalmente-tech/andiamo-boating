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
