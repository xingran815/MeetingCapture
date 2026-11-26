import itertools
import unittest

import numpy as np

from tests.helpers import SR, FakeModel, default_behavior, four_bursts
from qwenasr import guard
from qwenasr.pieces import pieces

OPTS = dict(win_min=10.0, win_max=30.0)


def long_window(audio):
    return len(audio) / SR > 10


class RepeatsTests(unittest.TestCase):
    def test_true_cases(self):
        self.assertTrue(guard.repeats([1, 2, 3] * 8))
        self.assertTrue(guard.repeats([7] * 24))
        self.assertTrue(guard.repeats(list(range(50)) + [1, 2, 3] * 8))

    def test_false_cases(self):
        self.assertFalse(guard.repeats([7] * 23))
        self.assertFalse(guard.repeats([1, 2] * 5))
        self.assertFalse(guard.repeats(list(range(100))))
        self.assertFalse(guard.repeats(list(range(10)) * 3))
        self.assertFalse(guard.repeats([]))


class DedupTests(unittest.TestCase):
    def test_collapses_loop(self):
        self.assertEqual(guard.dedup("x a b c a b c a b c a b c end"), "x a b c end")
        self.assertEqual(guard.dedup("ok ok ok ok ok ok done"), "ok done")

    def test_leaves_normal_text(self):
        for t in ("hello there friend", "a b a b a b", "no no no yes"):
            self.assertEqual(guard.dedup(t), t)


class WindowsTests(unittest.TestCase):
    def pieces5(self, n, gaps=None):
        P, t = [], 0
        for k in range(n):
            P.append((t, t + 5 * SR))
            t += 5 * SR + int((gaps[k % len(gaps)] if gaps else 1.0) * SR)
        return P

    def test_cover_contiguous_and_bounded(self):
        for n, gaps in ((1, None), (7, None), (20, [0.5, 1.5, 0.3]), (33, [2.0, 0.4])):
            P = self.pieces5(n, gaps)
            W = guard.windows(P, 40.0, 90.0)
            self.assertEqual(W[0][0], 0)
            self.assertEqual(W[-1][1], n)
            for (a, b), (c, d) in zip(W, W[1:]):
                self.assertEqual(b, c)
            for a, b in W:
                self.assertLess(a, b)
                self.assertLessEqual((P[b - 1][1] - P[a][0]) / SR, 90.0)
            for a, b in W[:-1]:
                self.assertGreaterEqual((P[b - 1][1] - P[a][0]) / SR, 40.0)

    def test_closes_at_widest_pause(self):
        P = self.pieces5(8, [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0])
        P = [(a + (SR * 5 if i >= 5 else 0), b + (SR * 5 if i >= 5 else 0)) for i, (a, b) in enumerate(P)]
        W = guard.windows(P, 20.0, 45.0)
        self.assertEqual(W[0][1], 5)  # the 6 s hole after piece 5 is the widest

    def test_single_long_piece_alone(self):
        P = [(0, 120 * SR), (121 * SR, 125 * SR)]
        W = guard.windows(P, 40.0, 90.0)
        self.assertEqual(W[0], (0, 1))
        self.assertEqual(W[-1][1], 2)

    def test_empty(self):
        self.assertEqual(guard.windows([], 40.0, 90.0), [])


class TranscribeTests(unittest.TestCase):
    def setUp(self):
        self.x = four_bursts()
        self.P = pieces(self.x)
        self.assertEqual(len(self.P), 4, "fixture should give 4 pieces")

    def run_it(self, behavior=default_behavior, spread=True, model=None, opts=None, **kw):
        m = model or FakeModel(behavior)
        st = {}
        out = guard.transcribe(m, self.x, opts={**OPTS, "spread": spread, **(opts or {})}, stats=st, **kw)
        return m, out, st

    def test_good_window_one_result(self):
        m, out, st = self.run_it(spread=False)
        self.assertEqual(len(out), 1)
        s, e, text = out[0]
        self.assertEqual(s, self.P[0][0] / SR)
        self.assertEqual(e, self.P[-1][1] / SR)
        self.assertTrue(text.startswith("w1 w2"))
        self.assertEqual((st["windows"], st["split"]), (1, 0))

    def test_good_window_spread_over_its_pieces(self):
        m, out, st = self.run_it()
        self.assertEqual((st["windows"], st["split"]), (1, 0))
        self.assertEqual(len(out), 4)
        for (s, e, _), (a, b) in zip(out, self.P):
            self.assertEqual((s, e), (a / SR, b / SR))
        self.assertEqual(" ".join(t for *_, t in out).split(), [f"w{k}" for k in range(1, 61)])

    def test_loop_window_is_split(self):
        def b(audio):
            return (itertools.cycle([1, 2, 3]), -0.1) if long_window(audio) else default_behavior(audio)
        m, out, st = self.run_it(b, spread=False)
        self.assertEqual(st["loops"], 1)
        self.assertEqual(st["split"], 1)
        self.assertEqual(len(out), 2)
        self.assertEqual(out[0][0], self.P[0][0] / SR)
        self.assertEqual(out[1][1], self.P[-1][1] / SR)
        for _, _, t in out:
            self.assertNotIn("w1 w2 w3 w1 w2 w3", t)
            self.assertTrue(t.startswith("w1 w2"))

    def test_loop_window_split_halves_are_spread(self):
        def b(audio):
            return (itertools.cycle([1, 2, 3]), -0.1) if long_window(audio) else default_behavior(audio)
        m, out, st = self.run_it(b)
        self.assertEqual((st["loops"], st["split"]), (1, 1))
        self.assertEqual(len(out), 4)  # each half is a good window of two pieces
        for (s, e, t), (a, bb) in zip(out, self.P):
            self.assertEqual((s, e), (a / SR, bb / SR))
            self.assertNotIn("w1 w2 w3 w1 w2 w3", t)
        self.assertEqual(" ".join(t for *_, t in out[:2]).split(), [f"w{k}" for k in range(1, 31)])
        self.assertEqual(" ".join(t for *_, t in out[2:]).split(), [f"w{k}" for k in range(1, 31)])

    def test_short_text_window_is_split(self):
        def b(audio):
            toks, lp = default_behavior(audio)
            return (toks[: len(toks) // 4], lp) if long_window(audio) else (toks, lp)
        m, out, st = self.run_it(b, spread=False)
        self.assertEqual(st["short"], 1)
        self.assertEqual(st["split"], 1)
        self.assertEqual(len(out), 2)
        self.assertEqual(out[0][2].count("w"), 30)  # two 3 s pieces, 15 words each
        m, out, st = self.run_it(b)  # spread: the same words, one row per piece
        self.assertEqual((st["short"], st["split"], len(out)), (1, 1, 4))
        self.assertEqual([t.count("w") for *_, t in out], [15, 15, 15, 15])
        self.assertEqual([(s, e) for s, e, _ in out], [(a / SR, bb / SR) for a, bb in self.P])

    def test_low_logprob_window_is_split(self):
        def b(audio):
            toks, _ = default_behavior(audio)
            return toks, (-0.5 if long_window(audio) else -0.1)
        m, out, st = self.run_it(b, spread=False)
        self.assertEqual(st["low"], 1)
        self.assertEqual(st["short"], 0)
        self.assertEqual(len(out), 2)
        m, out, st = self.run_it(b)
        self.assertEqual((st["low"], st["split"], len(out)), (1, 1, 4))

    def test_small_logprob_gap_not_split(self):
        def b(audio):
            toks, _ = default_behavior(audio)
            return toks, (-0.12 if long_window(audio) else -0.1)
        m, out, st = self.run_it(b, spread=False)
        self.assertEqual(st["split"], 0)
        self.assertEqual(len(out), 1)
        m, out, st = self.run_it(b)
        self.assertEqual(st["split"], 0)
        self.assertEqual(len(out), 4)

    def test_each_range_decoded_once(self):
        def b(audio):
            toks, lp = default_behavior(audio)
            return (toks[: len(toks) // 4], lp) if long_window(audio) else (toks, lp)
        m, out, st = self.run_it(b)
        keys = [c["key"] for c in m.calls]
        self.assertEqual(len(keys), len(set(keys)))
        self.assertEqual(st["calls"], len(m.calls))

    def test_decoder_memo(self):
        m = FakeModel()
        d = guard.Decoder(m)
        a, b = self.P[0]
        r1 = d(self.x, a, b)
        r2 = d(self.x, a, b)
        self.assertIs(r1, r2)
        self.assertEqual(len(m.calls), 1)
        self.assertEqual(d.calls, 1)

    def test_language_passed_through(self):
        m, _, _ = self.run_it(language="de", system_prompt="context")
        self.assertTrue(m.calls)
        for c in m.calls:
            self.assertEqual(c["language"], "German")
            self.assertEqual(c["system_prompt"], "context")
        m2, _, _ = self.run_it()
        for c in m2.calls:
            self.assertIsNone(c["language"])

    def test_empty_track(self):
        m = FakeModel()
        st = {}
        self.assertEqual(guard.transcribe(m, np.zeros(0, np.float32), stats=st), [])
        self.assertEqual(st["windows"], 0)
        self.assertEqual(m.calls, [])

    def test_loop_detected_early_stops_decoding(self):
        m = FakeModel(lambda a: (itertools.cycle([1, 2, 3]), -0.1))
        d = guard.Decoder(m)
        r = d(self.x, *self.P[0])
        self.assertTrue(r["loop"])
        self.assertLessEqual(r["n"], 28)


if __name__ == "__main__":
    unittest.main()
