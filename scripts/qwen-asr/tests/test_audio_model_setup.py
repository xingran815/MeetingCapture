import os
import re
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import numpy as np
import soundfile as sf

from tests.helpers import ROOT, signal
from qwenasr import audio, model


class AudioTests(unittest.TestCase):
    def test_read_tracks_two_channels(self):
        t = np.arange(48000 * 2) / 48000
        ch0 = (0.5 * np.sin(2 * np.pi * 440 * t)).astype(np.float32)
        ch1 = (0.1 * np.sin(2 * np.pi * 1000 * t)).astype(np.float32)
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "r.wav")
            sf.write(p, np.stack([ch0, ch1], 1), 48000, subtype="PCM_16")
            tracks = audio.read_tracks(p)
        self.assertEqual(len(tracks), 2)
        for x in tracks:
            self.assertEqual(x.dtype, np.float32)
            self.assertAlmostEqual(len(x), 32000, delta=64)
        peak = lambda x: np.fft.rfftfreq(len(x), 1 / 16000)[np.abs(np.fft.rfft(x)).argmax()]  # noqa: E731
        self.assertAlmostEqual(peak(tracks[0]), 440, delta=3)
        self.assertAlmostEqual(peak(tracks[1]), 1000, delta=3)
        self.assertGreater(np.abs(tracks[0]).max(), 3 * np.abs(tracks[1]).max())

    def test_read_tracks_mono(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "m.wav")
            sf.write(p, signal([(0.2, 0.8)], 1.0, sr=44100), 44100, subtype="PCM_16")
            tracks = audio.read_tracks(p)
        self.assertEqual(len(tracks), 1)
        self.assertAlmostEqual(len(tracks[0]), 16000, delta=64)

    def test_is_quiet(self):
        self.assertTrue(audio.is_quiet(np.full(16000, 1e-5, np.float32)))
        self.assertTrue(audio.is_quiet(np.zeros(16000, np.float32)))
        self.assertTrue(audio.is_quiet(np.zeros(10, np.float32)))
        tone = (0.3 * np.sin(2 * np.pi * 300 * np.arange(16000) / 16000)).astype(np.float32)
        self.assertFalse(audio.is_quiet(tone))

    def test_is_quiet_looks_at_loud_five_percent(self):
        x = np.zeros(16000 * 4, np.float32)
        x[: 16000 // 4] = 0.3 * np.sin(np.arange(16000 // 4) * 0.2)  # ~6% of the frames
        self.assertFalse(audio.is_quiet(x))


class ModelTests(unittest.TestCase):
    def test_snapshot_missing_is_helpful(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {"QWEN_HOME": d}):
            with self.assertRaises(SystemExit) as cm:
                model.snapshot()
        msg = str(cm.exception)
        self.assertIn("setup.sh", msg)
        self.assertIn(d, msg)
        self.assertIn("isn't installed", msg)

    def test_snapshot_found(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {"QWEN_HOME": d}):
            p = Path(d) / "hf/hub/models--mlx-community--Qwen3-ASR-1.7B-8bit/snapshots" / model.REVISION
            p.mkdir(parents=True)
            (p / "config.json").write_text("{}")
            self.assertEqual(model.snapshot(), p)

    def test_offline_env(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {"QWEN_HOME": d}):
            os.environ.pop("HF_HUB_OFFLINE", None)
            model.offline_env()
            self.assertEqual(os.environ["HF_HUB_OFFLINE"], "1")
            self.assertEqual(os.environ["TRANSFORMERS_OFFLINE"], "1")
            self.assertEqual(os.environ["HF_HOME"], str(Path(d) / "hf"))
            self.assertEqual(os.environ["HF_HUB_DISABLE_TELEMETRY"], "1")


class SetupFilesTests(unittest.TestCase):
    def test_setup_pins_same_revision_and_repo(self):
        s = (Path(ROOT) / "setup.sh").read_text()
        rev = re.search(r"^REV=(\w+)$", s, re.M).group(1)
        repo = re.search(r"^REPO=(\S+)$", s, re.M).group(1)
        self.assertEqual(rev, model.REVISION)
        self.assertEqual(repo, model.REPO)
        self.assertRegex(rev, r"^[0-9a-f]{40}$")
        self.assertIn("--require-hashes", s)

    def test_requirements_every_package_hashed(self):
        lines = (Path(ROOT) / "requirements.lock").read_text().splitlines()
        pkgs, cur = {}, None
        for ln in lines:
            if not ln.strip() or ln.lstrip().startswith("#"):
                continue
            m = re.match(r"^([A-Za-z0-9][A-Za-z0-9._-]*(?:\[[^\]]*\])?)==\S+", ln)
            if m:
                cur = m.group(1)
                pkgs[cur] = 0
            elif ln.strip().startswith("--hash=sha256:"):
                self.assertIsNotNone(cur, "hash before any package")
                self.assertRegex(ln.strip(), r"^--hash=sha256:[0-9a-f]{64}( \\)?$")
                pkgs[cur] += 1
            else:
                self.fail(f"unexpected requirements line (unpinned, URL or option?): {ln!r}")
        self.assertGreater(len(pkgs), 5)
        for name, n in pkgs.items():
            self.assertGreater(n, 0, f"{name} has no --hash")


if __name__ == "__main__":
    unittest.main()
