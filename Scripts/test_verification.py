import unittest

from verification import accept, identity


class Verification(unittest.TestCase):
    def test_exact_snapshot(self):
        expected = identity("a"*40, "b"*40, "123", "1")
        evidence = dict(expected, conclusion="success", suites=["CoastTests", "IntegrationTests",
                        "compact", "current", "large"], images=12)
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
