import unittest

from benchmark_sweep import coastal_cells, discrepancies, tally


class BasinTests(unittest.TestCase):
    def test_crossing_and_negative_longitude(self):
        ring = [{"lon": -0.19, "lat": 35.02}, {"lon": 0.21, "lat": 35.02}]
        self.assertEqual(coastal_cells([ring]), {(x, 350) for x in range(-2, 3)})

    def test_sweep_detects_missing_disabled_and_exterior(self):
        self.assertEqual(
            discrepancies({(1, 310), (2, 310)}, {(1, 310), (-71, 300)}),
            ({(2, 310)}, {(-71, 300)}),
        )

    def test_retry_bytes_and_incomplete_audit(self):
        self.assertEqual(tally([60, 42, 2], 2, 100), (3, 104))
        with self.assertRaises(ValueError):
            tally([99], 2, 100)


if __name__ == "__main__":
    unittest.main()
