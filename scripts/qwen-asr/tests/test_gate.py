"""M12: the sureness gate in guard.transcribe, and spread's `by_time` share."""
import unittest

import numpy as np

from tests.helpers import SR, FakeModel, default_behavior, signal
from qwenasr import guard
from qwenasr.pieces import pieces

OPTS = dict(win_min=7.0, win_max=12.0)


def track(n=6):
    """n bursts of growing length, 0.8 s apart: several pieces, several windows under OPTS."""
    b, t = [], 1.0
    for k in range(n):
        b.append((t, t + 3.0 + 0.5 * k))
        t += 3.0 + 0.5 * k + 0.8
    return signal(b, t + 1.0)


def layout(x, opts=OPTS):
    P = pieces(x)
    W = guard.windows(P, opts["win_min"], opts["win_max"])
    return P, W, [(P[i][0], P[j - 1][1]) for i, j in W]


def scripted(ranges, script):
    """Behavior: a window's decode (matched by length) follows script[index] = (n tokens or
    list of ids, lp); anything else is the default (one word per 0.2 s of loud audio).
    Window tokens are 1000+ so they can be told from piece tokens."""
    by_len = {b - a: k for k, (a, b) in enumerate(ranges)}

    def behavior(audio):
        k = by_len.get(len(audio))
        if k is None or k not in script:
            return default_behavior(audio)
        toks, lp = script[k]
        if isinstance(toks, int):
            toks = list(range(1000 * (k + 1), 1000 * (k + 1) + toks))
        return toks, lp

    return behavior


def rate_tokens(rng, k, secs, rate=5):
    return int(secs * rate)


def window_secs(r):
    return (r[1] - r[0]) / SR


def words(rows):
    return " ".join(t for *_, t in rows).split()


def piece_calls(model, ranges):
    """Decodes that are not a top-level window."""
    wl = {b - a for a, b in ranges}
    return [c for c in model.calls if c["n"] not in wl]


class GateTests(unittest.TestCase):
    def setUp(self):
        self.x = track()
        self.P, self.W, self.R = layout(self.x)
        self.assertGreaterEqual(len(self.W), 3)
        self.assertTrue(any(j - i > 1 for i, j in self.W))

    def run_t(self, script, **opts):
        model = FakeModel(scripted(self.R, script))
        st = {}
        rows = guard.transcribe(model, self.x, {**OPTS, **opts}, stats=st)
        return model, rows, st

    def sure(self, rate=5):
        return {k: (int(window_secs(r) * rate), -0.1) for k, r in enumerate(self.R)}

    def test_gate_off_by_default_same_rows_and_calls(self):
        script = self.sure()
        m1, r1, s1 = self.run_t(script)
        m2, r2, s2 = self.run_t(script, gate_lp=None)
        self.assertEqual(r1, r2)
        self.assertEqual([c["key"] for c in m1.calls], [c["key"] for c in m2.calls])
        self.assertEqual(s1["gated"], 0)
        self.assertTrue(piece_calls(m1, self.R))

    def test_sure_window_trusted_pieces_never_decoded(self):
        m, rows, st = self.run_t(self.sure(), gate_lp=-0.5)
        self.assertEqual(st["gated"], len(self.W))
        self.assertEqual(st["windows"], len(self.W))
        self.assertEqual(piece_calls(m, self.R), [])
        want = [w for k in range(len(self.R)) for w in
                (f"w{1000 * (k + 1) + n}" for n in range(int(window_secs(self.R[k]) * 5)))]
        self.assertEqual(words(rows), want)
        starts = [P[0] / SR for P in self.P]
        ends = [P[1] / SR for P in self.P]
        for a, b, _ in rows:
            self.assertIn(a, starts)
            self.assertIn(b, ends)

    def test_rows_in_time_order_and_inside_pieces(self):
        _, rows, _ = self.run_t(self.sure(), gate_lp=-0.5)
        self.assertEqual([r[0] for r in rows], sorted(r[0] for r in rows))
        for (_, e1, _), (s2, _, _) in zip(rows, rows[1:]):
            self.assertLessEqual(e1, s2)

    def test_low_lp_falls_back_to_pieces(self):
        script = self.sure()
        script[0] = (script[0][0], -2.0)
        m, rows, st = self.run_t(script, gate_lp=-0.5)
        self.assertEqual(st["gated"], len(self.W) - 1)
        i, j = self.W[0]
        self.assertTrue(piece_calls(m, self.R))
        for k in range(i, j):
            self.assertTrue(any(c["n"] == self.P[k][1] - self.P[k][0] for c in m.calls))

    def test_lp_exactly_at_threshold_is_trusted(self):
        script = {k: (v[0], -0.25) for k, v in self.sure().items()}
        _, _, st = self.run_t(script, gate_lp=-0.25)
        self.assertEqual(st["gated"], len(self.W))

    def test_looping_window_falls_back_even_with_high_lp(self):
        script = self.sure()
        k = next(k for k, (i, j) in enumerate(self.W) if j - i > 1)
        script[k] = ([1, 2, 3] * 20, -0.01)
        m, _, st = self.run_t(script, gate_lp=-0.5)
        self.assertEqual(st["gated"], len(self.W) - 1)
        i, j = self.W[k]
        self.assertTrue(any(c["n"] == self.P[i][1] - self.P[i][0] for c in m.calls))

    def test_empty_text_window_falls_back(self):
        script = self.sure()
        script[0] = ([], -0.01)
        m, _, st = self.run_t(script, gate_lp=-0.5)
        self.assertEqual(st["gated"], len(self.W) - 1)
        self.assertTrue(piece_calls(m, self.R))

    def test_low_token_rate_falls_back_even_with_high_lp(self):
        script = self.sure()
        script[1] = (max(1, int(window_secs(self.R[1]) * 5 * 0.3)), -0.01)  # 30% of the median rate
        _, _, st = self.run_t(script, gate_lp=-0.5)
        self.assertEqual(st["gated"], len(self.W) - 1)

    def test_rate_just_over_gate_rate_is_trusted(self):
        script = self.sure()
        script[1] = (int(window_secs(self.R[1]) * 5 * 0.8), -0.01)
        _, _, st = self.run_t(script, gate_lp=-0.5)
        self.assertEqual(st["gated"], len(self.W))

    def test_gate_rate_option_is_used(self):
        script = self.sure()
        script[1] = (int(window_secs(self.R[1]) * 5 * 0.8), -0.01)
        _, _, st = self.run_t(script, gate_lp=-0.5, gate_rate=0.95)
        self.assertEqual(st["gated"], len(self.W) - 1)

    def test_mix_of_trusted_and_untrusted(self):
        script = self.sure()
        script[0] = (script[0][0], -3.0)
        script[2] = (script[2][0], -3.0)
        m, rows, st = self.run_t(script, gate_lp=-0.5)
        trusted = [k for k in range(len(self.W)) if k not in (0, 2)]
        self.assertEqual(st["gated"], len(trusted))
        self.assertEqual([r[0] for r in rows], sorted(r[0] for r in rows))
        for k in trusted:
            i, j = self.W[k]
            lo, hi = self.P[i][0] / SR, self.P[j - 1][1] / SR
            mine = [t for a, b, t in rows if lo <= a and b <= hi]
            self.assertEqual(" ".join(mine).split(),
                             [f"w{1000 * (k + 1) + n}" for n in range(int(window_secs(self.R[k]) * 5))])
        # untrusted windows (0 and 2): default old path, text from the pieces' own decodes
        for k in (0, 2):
            i, j = self.W[k]
            lo, hi = self.P[i][0] / SR, self.P[j - 1][1] / SR
            mine = [t for a, b, t in rows if lo <= a and b <= hi]
            self.assertTrue(mine)
            self.assertFalse(any(w.startswith("w1") and len(w) == 5 for w in " ".join(mine).split()))

    def test_trusted_window_audio_decoded_once(self):
        m, _, _ = self.run_t(self.sure(), gate_lp=-0.5)
        keys = [c["key"] for c in m.calls]
        self.assertEqual(len(keys), len(set(keys)))
        self.assertEqual(len(keys), len(self.W))

    def test_untrusted_window_audio_decoded_once_too(self):
        script = self.sure()
        script[0] = (script[0][0], -3.0)
        m, _, _ = self.run_t(script, gate_lp=-0.5)
        keys = [c["key"] for c in m.calls]
        self.assertEqual(len(keys), len(set(keys)))

    def test_gate_with_spread_off_gives_one_row_per_window(self):
        _, rows, st = self.run_t(self.sure(), gate_lp=-0.5, spread=False)
        self.assertEqual(len(rows), len(self.W))
        for (a, b, _), (i, j) in zip(rows, self.W):
            self.assertEqual((a, b), (self.P[i][0] / SR, self.P[j - 1][1] / SR))

    def test_silent_track_no_rows_no_crash(self):
        for x in (np.zeros(SR * 5, np.float32), signal([], 5.0), np.zeros(0, np.float32),
                  np.zeros(100, np.float32)):
            m = FakeModel()
            st = {}
            rows = guard.transcribe(m, x, {**OPTS, "gate_lp": -0.5}, stats=st)
            self.assertEqual(rows, [])
            self.assertEqual(st["gated"], 0)


class SpreadByTimeTests(unittest.TestCase):
    def parts(self, n):
        return [(float(i * 10), float(i * 10 + 5), "") for i in range(n)]

    def counts(self, rows):
        return [len(t.split()) for *_, t in rows]

    def test_by_time_follows_lengths(self):
        text = " ".join(f"t{k}" for k in range(30))
        P = [(0.0, 20.0, ""), (20.0, 30.0, "")]
        rows = guard.spread(text, P, by_time=True)
        self.assertEqual(self.counts(rows), [20, 10])
        self.assertEqual(words(rows), text.split())
