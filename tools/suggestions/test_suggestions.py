"""python3 -m unittest discover -s tools/suggestions -p 'test_*.py'"""

import unittest

import benchmark
import build


class BenchmarkTest(unittest.TestCase):
    def test_context_stops_at_punctuation(self):
        self.assertEqual(
            list(benchmark.contexts("Hey, I don’t know. Do you?")),
            [(None, "<s>", "hey"), (None, None, "i"), (None, "i", "don't"), ("i", "don't", "know"),
             (None, "<s>", "do"), ("<s>", "do", "you")])

    def test_edits(self):
        self.assertEqual(benchmark.distance("teh", "the"), 1)
        self.assertEqual(benchmark.distance("tomorow", "tomorrow"), 1)
        self.assertEqual(benchmark.distance("cat", "elephant"), 3)
        self.assertLess(benchmark.edit_cost("tge", "the"), benchmark.edit_cost("tpe", "the"))

    def test_scores_a_tiny_table(self):
        data = benchmark.Data(["you", "see", "soon", "sooner"], {"see": ["you"]}, {})
        result, _ = benchmark.score(data, ["see you soon"], [("yuo", "you")])
        self.assertEqual(result["next3"], 0.5)
        self.assertEqual(result["typo1"], 1)
        # s-tap, tap, s-tap: five keys for thirteen characters.
        self.assertAlmostEqual(result["saved"], 1 - 5 / 13)


class ShippedDataTest(unittest.TestCase):
    def test_files_are_well_formed(self):
        self.assertEqual(build.lint(), [])


if __name__ == "__main__":
    unittest.main()
