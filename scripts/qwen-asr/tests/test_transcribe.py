import os
import re
import tempfile
import unittest
from unittest import mock

import numpy as np
import soundfile as sf

from tests.helpers import FakeModel, signal
import transcribe


def speech_track():
    return signal([(1, 4)], 8)


def quiet_track(n=8):
    return np.full(16000 * n, 1e-5, np.float32)


class StampTests(unittest.TestCase):
    def test_stamp(self):
        self.assertEqual(transcribe.stamp(0), "00:00:00")
        self.assertEqual(transcribe.stamp(59), "00:00:59")
        self.assertEqual(transcribe.stamp(3661), "01:01:01")
        self.assertEqual(transcribe.stamp(59.9), "00:00:59")


class LinesTests(unittest.TestCase):
    def test_two_tracks_sorted_you_others(self):
        you = signal([(5, 8)], 10, seed=2)
        others = signal([(1, 4)], 10, seed=3)
        rows = transcribe.lines([you, others], FakeModel())
        self.assertEqual([r[1] for r in rows], ["Others", "You"])
        self.assertLess(rows[0][0], rows[1][0])
        self.assertEqual(rows[0][2].split()[0], "w1")

    def test_quiet_track_skipped(self):
        log = []
        rows = transcribe.lines([quiet_track(), speech_track()], FakeModel(), log=log.append)
        self.assertEqual({r[1] for r in rows}, {"Others"})
        self.assertTrue(any(s.startswith("You: nothing to hear") for s in log))

    def test_one_track_is_others(self):
        rows = transcribe.lines([speech_track()], FakeModel())
        self.assertTrue(rows)
        self.assertEqual({r[1] for r in rows}, {"Others"})

    def test_language_forwarded(self):
        m = FakeModel()
        transcribe.lines([speech_track()], m, language="de")
        self.assertTrue(m.calls and all(c["language"] == "German" for c in m.calls))


def write_recording(d, name="rec.wav"):
    p = os.path.join(d, name)
    ch0 = np.full(48000 * 6, 1e-5, np.float32)
    ch1 = signal([(1, 4)], 6, sr=48000)
    sf.write(p, np.stack([ch0, ch1], 1), 48000, subtype="PCM_16")
    return p


class MainTests(unittest.TestCase):
    def test_refuses_output_equal_to_input(self):
        with tempfile.TemporaryDirectory() as d:
            p = write_recording(d)
            with open(p, "rb") as f:
                before = f.read()
            with mock.patch.object(transcribe.model, "load", side_effect=AssertionError("loaded")) as ld:
                with self.assertRaises(SystemExit) as cm, mock.patch("sys.stderr"):
                    transcribe.main([p, "-o", p])
                self.assertEqual(cm.exception.code, 2)
                ld.assert_not_called()
            with open(p, "rb") as f:
                self.assertEqual(f.read(), before)

    def test_refuses_same_file_via_relative_spelling(self):
        with tempfile.TemporaryDirectory() as d:
            p = write_recording(d)
            alt = os.path.join(d, ".", "rec.wav")
            with mock.patch.object(transcribe.model, "load", side_effect=AssertionError):
                with self.assertRaises(SystemExit), mock.patch("sys.stderr"):
                    transcribe.main([p, "-o", alt])

    def test_writes_file_atomically(self):
        with tempfile.TemporaryDirectory() as d:
            p = write_recording(d)
            out = os.path.join(d, "t.txt")
            with mock.patch.object(transcribe.model, "load", return_value=FakeModel()), \
                    mock.patch("sys.stderr"):
                transcribe.main([p, "-o", out])
            self.assertTrue(os.path.exists(out))
            self.assertFalse(os.path.exists(out + ".part"))
            with open(out, encoding="utf-8") as f:
                text = f.read().splitlines()
            self.assertTrue(text)
            for ln in text:
                self.assertRegex(ln, r"^\[\d\d:\d\d:\d\d\] Others: w1 ")
            self.assertEqual(sorted(os.listdir(d)), ["rec.wav", "t.txt"])

    def test_default_output_name(self):
        with tempfile.TemporaryDirectory() as d:
            p = write_recording(d)
            with mock.patch.object(transcribe.model, "load", return_value=FakeModel()), \
                    mock.patch("sys.stderr"):
                transcribe.main([p])
            self.assertTrue(os.path.exists(os.path.join(d, "rec.qwen.txt")))

    def test_failure_keeps_existing_output(self):
        with tempfile.TemporaryDirectory() as d:
            p = write_recording(d)
            out = os.path.join(d, "t.txt")
            with open(out, "w") as f:
                f.write("old\n")
            with mock.patch.object(transcribe.model, "load", return_value=FakeModel()), \
                    mock.patch.object(transcribe, "lines", side_effect=RuntimeError("boom")), \
                    mock.patch("sys.stderr"):
                with self.assertRaises(RuntimeError):
                    transcribe.main([p, "-o", out])
            with open(out) as f:
                self.assertEqual(f.read(), "old\n")
            self.assertFalse(os.path.exists(out + ".part"))


if __name__ == "__main__":
    unittest.main()
