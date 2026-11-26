import unittest

import numpy as np

from tests.helpers import SR, signal
from qwenasr import pieces as pc


class PiecesTests(unittest.TestCase):
    def test_two_bursts_two_ranges(self):
        x = signal([(1, 4), (5, 8)], 9)
        r = pc.pieces(x)
        self.assertEqual(len(r), 2)
        self.assertLessEqual(r[0][0], 1 * SR)
        self.assertGreaterEqual(r[0][1], 4 * SR)
        self.assertLessEqual(r[0][1], r[1][0])
        self.assertGreaterEqual(r[1][1], 8 * SR)

    def test_short_hole_closed_long_hole_kept(self):
        self.assertEqual(len(pc.pieces(signal([(1, 4), (4.2, 7.2)], 8.5))), 1)
        self.assertEqual(len(pc.pieces(signal([(1, 4), (4.6, 7.6)], 8.5))), 2)

    def test_blip_under_60ms_dropped(self):
        x = signal([(1, 4), (8.0, 8.03)], 10)  # 30 ms burst at a frame boundary
        r = pc.pieces(x)
        self.assertEqual(len(r), 1)
        self.assertLess(r[0][1], 5 * SR)

    def test_only_blip_gives_nothing(self):
        self.assertEqual(pc.pieces(signal([(2.0, 2.03)], 6)), [])

    def test_short_pieces_merged(self):
        x = signal([(1, 1.8), (2.8, 3.6), (4.6, 5.4)], 7)
        r = pc.pieces(x)
        self.assertLess(len(r), 3)
        self.assertLessEqual(r[0][0], 1 * SR)
        self.assertGreaterEqual(r[-1][1], 5.4 * SR)

    def test_long_burst_cut_to_max(self):
        for max_s in (20.0, 10.0):
            x = signal([(3, 53)], 59)
            r = pc.pieces(x, max_s=max_s)
            self.assertGreaterEqual(len(r), int(50 / max_s))
            for a, b in r:
                self.assertLessEqual((b - a) / SR, max_s + 0.2 + 0.05)
            for (a, b), (c, d) in zip(r, r[1:]):
                # a cut piece's end pad runs into the next piece (about `pad` s), by design or not
                self.assertLessEqual(b - c, int(0.1 * SR) + 1)

    def test_ranges_stay_inside_signal(self):
        x = signal([(0, 3), (6, 9)], 9.0)  # speech touches both ends
        x = np.concatenate([x, signal([], 6)])  # keep >10% silence for the threshold
        x2 = signal([(0, 3)], 12)
        for sig in (x, x2, signal([(0.0, 2.5), (9.5, 12)], 12)):
            for a, b in pc.pieces(sig):
                self.assertGreaterEqual(a, 0)
                self.assertLessEqual(b, len(sig))
                self.assertLess(a, b)

    def test_empty_short_and_silent(self):
        self.assertEqual(pc.pieces(np.zeros(0, np.float32)), [])
        self.assertEqual(pc.pieces(np.zeros(100, np.float32)), [])
        self.assertEqual(pc.pieces(np.zeros(SR * 3, np.float32)), [])


class UnitsTests(unittest.TestCase):
    def test_words(self):
        self.assertEqual(pc.units("hello big world"), 3)
        self.assertEqual(pc.units(""), 0)
        self.assertEqual(pc.units("... !!"), 0)

    def test_chinese_characters(self):
        self.assertAlmostEqual(pc.units("你好世界"), 2.4)
        self.assertAlmostEqual(pc.units("你"), 0.6)

    def test_mixed(self):
        self.assertAlmostEqual(pc.units("hello 你好 world"), 2 + 1.2)


if __name__ == "__main__":
    unittest.main()
