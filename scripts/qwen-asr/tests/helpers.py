"""Shared fixtures: synthetic audio and a fake Qwen model. Nothing here loads a real model."""
import hashlib
import itertools
import os
import sys

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

SR = 16000
VOCAB = 4096


def signal(bursts, total_s, sr=SR, amp=0.3, floor=0.001, seed=1):
    """Float32 track: low noise everywhere, loud noise in each (start_s, end_s) burst."""
    rng = np.random.default_rng(seed)
    x = (rng.standard_normal(int(total_s * sr)) * floor).astype(np.float32)
    for a, b in bursts:
        ia, ib = int(round(a * sr)), int(round(b * sr))
        x[ia:ib] = rng.uniform(-amp, amp, ib - ia).astype(np.float32)
    return x


def four_bursts():
    """4 bursts of 3 s separated by 0.8 s pauses, 1 s of silence either side."""
    b, t = [], 1.0
    for _ in range(4):
        b.append((t, t + 3.0))
        t += 3.8
    return signal(b, t + 1.0)


def speech_frames(audio):
    n = len(audio) // 320
    rms = np.sqrt((np.asarray(audio)[: n * 320].reshape(n, 320) ** 2).mean(1))
    return int((rms > 0.05).sum())


def default_behavior(audio):
    """One word per 10 loud frames (0.2 s): (token ids, mean logprob)."""
    return list(range(1, speech_frames(audio) // 10 + 1)), -0.1


class FakeTokenizer:
    def decode(self, tokens, skip_special_tokens=True):
        return " ".join(f"w{t}" for t in tokens)


class FakeModel:
    """What guard.Decoder uses. `behavior(audio) -> (iterable of ids, mean logprob)`."""

    def __init__(self, behavior=default_behavior):
        import mlx.core as mx

        self.mx = mx
        self.behavior = behavior
        self.calls = []
        self._tokenizer = FakeTokenizer()

    def _language_name(self, code):
        return {"de": "German", "en": "English", "tr": "Turkish"}.get(code, code)

    def extract_language(self, text):
        return "English", text

    def stream_generate(self, audio, max_tokens=100, system_prompt=None, language=None):
        a = np.asarray(audio)
        self.calls.append(dict(
            n=len(a), key=(len(a), hashlib.md5(a.tobytes()).hexdigest()),
            language=language, system_prompt=system_prompt, max_tokens=max_tokens))
        toks, lp = self.behavior(a)
        vec = self.mx.full((VOCAB,), lp)
        for t in itertools.islice(toks, max_tokens):
            yield t, vec
