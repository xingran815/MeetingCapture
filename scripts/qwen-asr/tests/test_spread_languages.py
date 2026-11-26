"""M11: spreading a window's text over its pieces, and the two-language restriction."""
import json
import os
import random
import sys
import tempfile
import unittest
from unittest import mock

import numpy as np

from tests.helpers import (FRENCH, GERMAN, LANG_TOK, OTHER, SR, TURKISH, VOCAB, FakeModel,
                           LangFakeModel, default_behavior, four_bursts, signal)
from qwenasr import guard
from qwenasr.pieces import pieces, units
import transcribe

OPTS = dict(win_min=10.0, win_max=30.0)


def words(rows):
    return " ".join(t for *_, t in rows).split()


class SpreadTests(unittest.TestCase):
    def parts(self, *own):
        return [(float(i * 10), float(i * 10 + 5), t) for i, t in enumerate(own)]

    def test_order_kept_nothing_lost_or_duplicated(self):
        rng = random.Random(7)
        for _ in range(200):
            n = rng.randint(1, 6)
            own = [" ".join("x" * rng.randint(1, 4) for _ in range(rng.randint(0, 9))) for _ in range(n)]
            text = " ".join(f"t{k}" for k in range(rng.randint(1, 60)))
            rows = guard.spread(text, self.parts(*own))
            self.assertEqual(words(rows), text.split())
            self.assertLessEqual(len(rows), n)

    def test_rows_keep_their_pieces_times_in_order(self):
        P = self.parts("a b c", "d e f", "g h i")
        rows = guard.spread("1 2 3 4 5 6 7 8 9", P)
        self.assertEqual(len(rows), 3)
        for (s, e, _), (a, b, _) in zip(rows, P):
            self.assertEqual((s, e), (a, b))

    def test_proportional_to_own_decode_length(self):
        rows = guard.spread("a b c d e f g h", self.parts("x y z", "x"))
        self.assertEqual([t for *_, t in rows], ["a b c d e f", "g h"])
        rows = guard.spread("a b c d", self.parts("x", "x", "x", "x"))
        self.assertEqual([t for *_, t in rows], ["a", "b", "c", "d"])

    def test_piece_with_empty_own_decode_gets_a_small_share(self):
        text = " ".join(f"t{k}" for k in range(20))
        rows = guard.spread(text, self.parts("", "a b c d e f g"))
        self.assertEqual(words(rows), text.split())
        self.assertEqual(len(rows), 2)
        first, second = (len(t.split()) for *_, t in rows)
        self.assertLess(first, second)
        self.assertGreater(second, 10)

    def test_piece_with_no_words_gets_no_row(self):
        rows = guard.spread("only", self.parts("a", "b", "c"))
        self.assertEqual(words(rows), ["only"])
        self.assertEqual(len(rows), 1)
        self.assertIn((rows[0][0], rows[0][1]), [(p[0], p[1]) for p in self.parts("a", "b", "c")])

    def test_chinese_joins_without_spaces(self):
        rows = guard.spread("你好世界我们开始吧", self.parts("你好世界", "我们开始吧"))
        self.assertEqual([t for *_, t in rows], ["你好世界", "我们开始吧"])
        self.assertNotIn(" ", "".join(t for *_, t in rows))

    def test_chinese_punctuation_stays_attached(self):
        rows = guard.spread("你好，世界。", self.parts("你好世界"))
        self.assertEqual(rows[0][2], "你好，世界。")

    def test_chinese_split_keeps_every_character(self):
        text = "今天我们来讨论一下这个项目的进度"
        rows = guard.spread(text, self.parts("今天我们来讨论", "一下这个", "项目的进度"))
        self.assertEqual("".join(t for *_, t in rows), text)
        self.assertEqual(len(rows), 3)

    def test_english_words_joined_by_single_spaces(self):
        rows = guard.spread("hello, big   world", self.parts("a b c"))
        self.assertEqual(rows[0][2], "hello, big world")

    def test_single_part_gets_whole_text_and_times(self):
        rows = guard.spread("one two three", [(3.0, 9.0, "x")])
        self.assertEqual(rows, [(3.0, 9.0, "one two three")])

    def test_no_parts_no_rows(self):
        self.assertEqual(guard.spread("a b", []), [])

    def test_punctuation_only_atoms_do_not_count_as_words(self):
        rows = guard.spread("a b - c d", self.parts("x y", "x y"))
        self.assertEqual(words(rows), "a b - c d".split())
        self.assertEqual([t.split()[0] for *_, t in rows], ["a", "c"])


class SpreadInTranscribeTests(unittest.TestCase):
    def setUp(self):
        self.x = four_bursts()
        self.P = pieces(self.x)

    def go(self, **opts):
        m = FakeModel()
        return m, guard.transcribe(m, self.x, opts={**OPTS, **opts}, stats={})

    def test_default_is_on(self):
        self.assertTrue(guard.DEFAULTS["spread"])

    def test_rows_per_piece_with_window_words(self):
        m, rows = self.go()
        self.assertEqual(len(rows), 4)
        self.assertEqual([(s, e) for s, e, _ in rows], [(a / SR, b / SR) for a, b in self.P])
        self.assertEqual(words(rows), [f"w{k}" for k in range(1, 61)])
        self.assertEqual([len(t.split()) for *_, t in rows], [15] * 4)

    def test_spread_off_is_one_row(self):
        m, rows = self.go(spread=False)
        self.assertEqual(len(rows), 1)
        self.assertEqual((rows[0][0], rows[0][1]), (self.P[0][0] / SR, self.P[-1][1] / SR))

    def test_cov_zero_means_no_spread(self):
        m, rows = self.go(cov=0)
        self.assertEqual(len(rows), 1)

    def test_spread_text_is_the_windows_not_the_pieces(self):
        def b(audio):  # the window says more than the pieces do
            toks, lp = default_behavior(audio)
            return (toks + [900, 901], lp) if len(audio) / SR > 10 else (toks, lp)
        m = FakeModel(b)
        rows = guard.transcribe(m, self.x, opts=OPTS, stats={})
        self.assertEqual(words(rows)[-2:], ["w900", "w901"])
        self.assertEqual(len(words(rows)), 62)

    def test_silent_window_text_gives_no_rows(self):
        m = FakeModel(lambda a: ([], -0.1))
        self.assertEqual(guard.transcribe(m, self.x, opts=OPTS, stats={}), [])


class LanguageDecoderTests(unittest.TestCase):
    def setUp(self):
        self.x = four_bursts()
        self.P = pieces(self.x)

    def decode(self, m, languages=("de", "tr"), **kw):
        d = guard.Decoder(m, languages=list(languages), **kw)
        return d, d(self.x, *self.P[0])

    def test_first_two_tokens_forced(self):
        m = LangFakeModel()  # naturally prefers a non-language token, then French
        self.decode(m)
        self.assertEqual(m.chosen[0], LANG_TOK)
        self.assertIn(m.chosen[1], (GERMAN, TURKISH))
        self.assertEqual(m.chosen[1], TURKISH)  # the likelier of the two allowed
        self.assertEqual(m.chosen[2:5], [1, 2, 3])

    def test_only_allowed_names_at_step_two(self):
        for natural in (FRENCH, GERMAN, TURKISH, OTHER, LANG_TOK, 104, 5):
            with self.subTest(natural=natural):
                m = LangFakeModel(pref=(OTHER, natural))
                self.decode(m)
                self.assertIn(m.chosen[1], (GERMAN, TURKISH))
                finite = np.flatnonzero(np.isfinite(m.processed[1]))
                self.assertEqual(sorted(finite.tolist()), [GERMAN, TURKISH])
                finite0 = np.flatnonzero(np.isfinite(m.processed[0]))
                self.assertEqual(finite0.tolist(), [LANG_TOK])

    def test_single_language_list_is_forced(self):
        m = LangFakeModel(pref=(OTHER, FRENCH))
        self.decode(m, languages=["de"])
        self.assertEqual(m.chosen[:2], [LANG_TOK, GERMAN])

    def test_later_steps_untouched(self):
        m = LangFakeModel()
        self.decode(m)
        self.assertGreater(len(m.chosen), 5)
        for s in range(2, len(m.chosen)):
            np.testing.assert_array_equal(m.processed[s], m.raw[s])

    def test_allowed_steps_keep_their_logit_values(self):
        m = LangFakeModel()
        self.decode(m)
        for t in (GERMAN, TURKISH):
            self.assertEqual(m.processed[1][t], m.raw[1][t])
        self.assertEqual(m.processed[0][LANG_TOK], m.raw[0][LANG_TOK])

    def test_recorded_lp_is_the_unrestricted_one(self):
        def logsm(v):
            v = v.astype(np.float64)
            return v - (v.max() + np.log(np.exp(v - v.max()).sum()))
        m = LangFakeModel()
        _, r = self.decode(m)
        want = np.mean([logsm(m.raw[s])[t] for s, t in enumerate(m.chosen)])
        self.assertAlmostEqual(r["lp"], float(want), places=3)
        # not the forced value: the forced steps alone would sit near 0
        forced = np.mean([0.0, 0.0] + [logsm(m.raw[s])[t] for s, t in enumerate(m.chosen) if s > 1])
        self.assertLess(r["lp"], float(forced) - 0.5)
        self.assertEqual(r["n"], len(m.chosen))

    def test_lp_equals_the_unrestricted_decode_when_model_agrees(self):
        # the model's own first choices are the allowed ones, so both runs pick the same tokens
        a = LangFakeModel(pref=(LANG_TOK, TURKISH))
        b = LangFakeModel(pref=(LANG_TOK, TURKISH))
        _, ra = self.decode(a)
        d = guard.Decoder(b)
        rb = d(self.x, *self.P[0])
        self.assertEqual(a.chosen, b.chosen)
        self.assertAlmostEqual(ra["lp"], rb["lp"], places=5)
        self.assertEqual(ra["n"], rb["n"])

    def test_processor_given_only_when_restricting(self):
        m = LangFakeModel()
        self.decode(m)
        self.assertEqual(len(m.kwargs[0]["logits_processors"]), 1)
        m2 = LangFakeModel()
        guard.Decoder(m2)(self.x, *self.P[0])
        self.assertIsNone(m2.kwargs[0]["logits_processors"])
        self.assertEqual(m2.chosen[0], OTHER)  # unrestricted run keeps the model's own choice

    def test_forced_language_wins_over_languages(self):
        m = LangFakeModel()
        d = guard.Decoder(m, language="de", languages=["de", "tr"])
        self.assertIsNone(d.allowed)
        d(self.x, *self.P[0])
        self.assertIsNone(m.kwargs[0]["logits_processors"])
        self.assertEqual(m.kwargs[0]["language"], "German")

    def test_empty_or_none_languages_do_not_restrict(self):
        for langs in (None, []):
            m = LangFakeModel()
            d = guard.Decoder(m, languages=langs)
            self.assertIsNone(d.allowed)
            d(self.x, *self.P[0])
            self.assertIsNone(m.kwargs[0]["logits_processors"])

    def test_every_decode_starts_fresh(self):
        m = LangFakeModel()
        d = guard.Decoder(m, languages=["de", "tr"])
        d(self.x, *self.P[0])
        first = list(m.chosen)
        d(self.x, *self.P[1])
        self.assertEqual(m.chosen[:2], first[:2])
        self.assertEqual(m.chosen[0], LANG_TOK)
        self.assertIn(m.chosen[1], (GERMAN, TURKISH))
        for s in range(2, len(m.chosen)):
            np.testing.assert_array_equal(m.processed[s], m.raw[s])

    def test_one_token_decode_does_not_crash(self):
        m = LangFakeModel(lambda a: ([], -0.1))
        d = guard.Decoder(m, languages=["de", "tr"])
        r = d(self.x, *self.P[0])
        self.assertEqual(r["n"], 2)
        self.assertTrue(np.isfinite(r["lp"]))

    def test_bad_languages_raise_value_error(self):
        m = LangFakeModel()
        for langs in (["de", "xx"],  # " Foo Bar" is two tokens
                      ["zz"],  # unknown: no name
                      ["de", "qq"]):  # name falls back to the code, " qq" is two tokens
            with self.subTest(langs=langs):
                with self.assertRaises(ValueError):
                    guard.Decoder(m, languages=langs)

    def test_bad_language_error_names_the_code(self):
        with self.assertRaisesRegex(ValueError, "xx"):
            guard.Decoder(LangFakeModel(), languages=["xx"])
        self.assertEqual(LangFakeModel().calls, [])

    def test_bad_language_raises_from_transcribe_before_decoding(self):
        m = LangFakeModel()
        with self.assertRaises(ValueError):
            guard.transcribe(m, self.x, opts=OPTS, languages=["de", "zz"])
        self.assertEqual(m.calls, [])


class LanguageTranscribeTests(unittest.TestCase):
    def test_every_decode_restricted_in_transcribe(self):
        x = four_bursts()
        m = LangFakeModel(pref=(OTHER, FRENCH))
        seen = []
        orig = m.stream_generate

        def spy(*a, **k):
            for tok_step in orig(*a, **k):
                yield tok_step
            seen.append(tuple(m.chosen[:2]))
        m.stream_generate = spy
        rows = guard.transcribe(m, x, opts=OPTS, stats={}, languages=["de", "tr"])
        self.assertTrue(rows)
        self.assertTrue(seen)
        self.assertEqual(set(seen), {(LANG_TOK, TURKISH)})
        self.assertTrue(all(k["logits_processors"] for k in m.kwargs))

    def test_languages_none_adds_no_processor(self):
        m = LangFakeModel()
        guard.transcribe(m, four_bursts(), opts=OPTS, stats={})
        self.assertTrue(all(k["logits_processors"] is None for k in m.kwargs))


class TranscribeScriptLanguagesTests(unittest.TestCase):
    def test_lines_pass_languages(self):
        m = LangFakeModel()
        rows = transcribe.lines([signal([(1, 4)], 8)], m, languages=["de", "tr"])
        self.assertTrue(rows)
        self.assertTrue(m.kwargs and all(k["logits_processors"] for k in m.kwargs))

    def test_lines_without_languages_unrestricted(self):
        m = LangFakeModel()
        transcribe.lines([signal([(1, 4)], 8)], m)
        self.assertTrue(all(k["logits_processors"] is None for k in m.kwargs))

    def test_lines_forward_to_guard(self):
        with mock.patch.object(transcribe.guard, "transcribe", return_value=[(1.0, 2.0, "hi")]) as g:
            transcribe.lines([signal([(1, 4)], 8)], FakeModel(), language="de", languages=["de", "tr"])
        self.assertEqual(g.call_args.kwargs["languages"], ["de", "tr"])
        self.assertEqual(g.call_args.kwargs["language"], "de")

    def run_main(self, argv):
        import soundfile as sf
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "rec.wav")
            sf.write(p, np.stack([np.full(48000 * 6, 1e-5, np.float32),
                                  signal([(1, 4)], 6, sr=48000)], 1), 48000, subtype="PCM_16")
            m = LangFakeModel()
            with mock.patch.object(transcribe.model, "load", return_value=m), \
                    mock.patch.object(transcribe, "lines", wraps=transcribe.lines) as ln, \
                    mock.patch("sys.stderr"):
                transcribe.main([p, "-o", os.path.join(d, "t.txt")] + argv)
            with open(os.path.join(d, "t.txt"), encoding="utf-8") as f:
                return m, ln, f.read()

    def test_main_languages_flag(self):
        m, ln, text = self.run_main(["--languages", "de,tr"])
        self.assertEqual(ln.call_args.args[4], ["de", "tr"])
        self.assertTrue(m.kwargs and all(k["logits_processors"] for k in m.kwargs))
        self.assertIn("Others:", text)

    def test_main_without_flag_passes_none(self):
        m, ln, _ = self.run_main([])
        self.assertIsNone(ln.call_args.args[4])
        self.assertTrue(all(k["logits_processors"] is None for k in m.kwargs))

    def test_main_single_language_in_languages_flag(self):
        m, ln, _ = self.run_main(["--languages", "de"])
        self.assertEqual(ln.call_args.args[4], ["de"])


class BenchPairsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import bench
        cls.bench = bench

    def test_every_named_set_has_a_pair(self):
        P = self.bench.PAIRS
        want = {"ascend", "fleurs_fren", "fleurs_inter", "fleurs_tight"}
        want |= {f"cose_{l}" for l in "de es fr".split()}
        want |= {f"csf_{l}" for l in "de es fr zh".split()}
        want |= {f"muscat_{l}" for l in "de tr vi zh".split()}
        self.assertEqual(set(P), want)

    def test_pairs_are_two_different_codes(self):
        for k, v in self.bench.PAIRS.items():
            with self.subTest(k=k):
                self.assertEqual(len(v), 2)
                self.assertTrue(all(isinstance(c, str) and len(c) == 2 for c in v))
                self.assertNotEqual(v[0], v[1])

    def test_pair_values(self):
        P = self.bench.PAIRS
        self.assertEqual(P["ascend"], ("zh", "en"))
        self.assertEqual(P["fleurs_inter"], ("de", "tr"))
        self.assertEqual(P["muscat_vi"], ("vi", "en"))
        self.assertEqual(P["csf_zh"], ("zh", "en"))
        self.assertEqual(P["cose_es"], ("es", "en"))

    def test_set_name_lookup_matches_split_suffix(self):
        for n in ("ascend_test", "muscat_tr_test", "fleurs_tight_test", "csf_zh_dev"):
            self.assertIn(n.rsplit("_", 1)[0], self.bench.PAIRS)

    def run_bench(self, argv):
        with tempfile.TemporaryDirectory() as d:
            sets, out = os.path.join(d, "sets"), os.path.join(d, "out")
            os.makedirs(sets)
            for n in ("muscat_tr_test", "ascend_test"):
                open(os.path.join(sets, n + ".wav"), "wb").close()
            with mock.patch.object(sys, "argv", ["bench.py", sets, out] + argv), \
                    mock.patch.object(self.bench.model, "load", return_value=object()), \
                    mock.patch.object(self.bench.audio, "read_tracks",
                                      return_value=[np.zeros(SR * 2, np.float32)]), \
                    mock.patch.object(self.bench.guard, "transcribe",
                                      return_value=[(0.0, 1.0, "hi")]) as g, \
                    mock.patch("builtins.print"):
                self.bench.main()
            with open(os.path.join(out, "meta.jsonl")) as f:
                meta = [json.loads(ln) for ln in f]
            return g, meta

    def test_main_pairs_flag_passes_each_sets_pair(self):
        g, meta = self.run_bench(["--pairs"])
        self.assertEqual([c.kwargs["languages"] for c in g.call_args_list], [("zh", "en"), ("tr", "en")])
        self.assertEqual({m["set"]: m["languages"] for m in meta},
                         {"ascend_test": ["zh", "en"], "muscat_tr_test": ["tr", "en"]})

    def test_main_without_pairs_unrestricted(self):
        g, meta = self.run_bench([])
        self.assertTrue(all(c.kwargs["languages"] is None for c in g.call_args_list))
        self.assertTrue(all(m["languages"] is None for m in meta))


if __name__ == "__main__":
    unittest.main()
