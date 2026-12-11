"""Tests for score.py: tagged references and the looped count. Invented sentences only."""
import importlib.util, os, tempfile, unittest

_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "score.py")
_spec = importlib.util.spec_from_file_location("score", _path)
score = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(score)

class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def write(self, name, text):
        p = os.path.join(self.dir.name, name)
        with open(p, "w", encoding="utf-8") as f: f.write(text)
        return p

class ReferenceTests(Base):
    def test_inline_tags_are_not_words(self):
        ref = score.reference(self.write("r.txt", "mix: {de}Ich {de}bin {en}back {en}again\n"))
        self.assertEqual(ref, [("ich", "de"), ("bin", "de"), ("back", "en"), ("again", "en")])

    def test_untagged_language_line(self):
        ref = score.reference(self.write("r.txt", "de: Ich bin hier\n"))
        self.assertEqual(ref, [("ich", "de"), ("bin", "de"), ("hier", "de")])

    def test_mixed_file_and_untagged_mix_line(self):
        ref = score.reference(self.write("r.txt", "de: Guten Tag\nmix: {en}see {de}Sie\nmix: plain words\nnoise line\n"))
        self.assertEqual([l for _, l in ref], ["de", "de", "en", "de", "mix", "mix"])
        self.assertEqual(len(ref), 6)

    def test_recall_per_language(self):
        ref = self.write("r.txt", "mix: {de}Ich {de}bin {en}back {en}again\n")
        hyp = self.write("h.txt", "[00:00:01] You: ich bin zurueck again\n")
        r = score.score(ref, hyp)
        self.assertEqual(r["words"], 4)
        self.assertEqual(r["recall"], {"de": 1.0, "en": 0.5})
        self.assertEqual((r["sub"], r["del"], r["ins"]), (1, 0, 0))

    def test_perfect_hypothesis_wer_zero(self):
        ref = self.write("r.txt", "de: Ich bin hier\nmix: {de}Ich {en}need {en}coffee\n")
        hyp = self.write("h.txt", "[00:00:01] Speaker 1: Ich bin hier.\n[00:00:05] You: Ich need coffee!\n")
        r = score.score(ref, hyp)
        self.assertEqual(r["wer"], 0)
        self.assertEqual(r["words"], 6)
        self.assertEqual(r["recall"], {"de": 1.0, "en": 1.0})

class LoopedTests(Base):
    def count(self, text): return score.looped(self.write("h.txt", text))

    def test_counts_each_repeat_of_long_line(self):
        t = "the cat sat down\nsomething else entirely here\nthe cat sat down\nthe cat sat down\n"
        self.assertEqual(self.count(t), 2)

    def test_short_lines_ignored(self):
        self.assertEqual(self.count("one two three\none two three\none two three\n"), 0)

    def test_prefixes_and_timestamps_ignored(self):
        t = ("[00:00:01] Speaker 1: we will meet at noon\n"
             "[00:00:09] You: we will meet at noon\n"
             "[00:01:30] Speaker 2: we will meet at noon\n")
        self.assertEqual(self.count(t), 2)

    def test_punctuation_and_case_still_loop(self):
        self.assertEqual(self.count("We will meet, at noon.\nwe WILL meet at noon!\n"), 1)

    def test_different_lines_do_not_loop(self):
        self.assertEqual(self.count("we will meet at noon\nwe will meet at one\n"), 0)

    def test_score_reports_looped(self):
        ref = self.write("r.txt", "de: eins zwei drei vier\n")
        hyp = self.write("h.txt", "eins zwei drei vier\neins zwei drei vier\n")
        self.assertEqual(score.score(ref, hyp)["looped"], 1)

if __name__ == "__main__":
    unittest.main()
