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


LANG_TOK, GERMAN, TURKISH, FRENCH, OTHER = 100, 101, 102, 103, 7
TOKEN_TABLE = {"language": [LANG_TOK], " German": [GERMAN], " Turkish": [TURKISH], " French": [FRENCH],
               " Spanish": [104]}


class LangTokenizer(FakeTokenizer):
    """encode() like a HF tokenizer: a name unknown to the table is two tokens."""

    def encode(self, text, add_special_tokens=True):
        assert add_special_tokens is False
        return list(TOKEN_TABLE.get(text, [900, 901]))


class LangFakeModel(FakeModel):
    """A FakeModel whose stream_generate runs `logits_processors` on fake logits the way
    mlx_audio's generate_step does: processor(tokens, logits) once per generated step, then
    logprobs = logits - logsumexp(logits), then the greedy token. Steps 0 and 1 naturally
    prefer `pref` (default: a token that is not `language`, then French); later steps prefer
    the behaviour's text tokens. `raw`/`processed`/`chosen` record every step of the last call."""

    def __init__(self, behavior=default_behavior, pref=(OTHER, FRENCH)):
        super().__init__(behavior)
        self._tokenizer = LangTokenizer()
        self.pref = pref
        self.kwargs = []
        self.raw, self.processed, self.chosen = [], [], []
        self.lang_scores = {FRENCH: 20.0, TURKISH: 5.0, GERMAN: 3.0, LANG_TOK: 1.0, OTHER: 2.0}

    def _language_name(self, code):
        if code == "zz":
            return None
        return {"de": "German", "en": "English", "tr": "Turkish", "fr": "French", "es": "Spanish",
                "xx": "Foo Bar"}.get(code, code)

    def stream_generate(self, audio, max_tokens=100, system_prompt=None, language=None,
                        logits_processors=None, **kw):
        mx = self.mx
        a = np.asarray(audio)
        self.kwargs.append(dict(language=language, logits_processors=logits_processors, **kw))
        self.calls.append(dict(n=len(a), key=(len(a), hashlib.md5(a.tobytes()).hexdigest()),
                               language=language, system_prompt=system_prompt, max_tokens=max_tokens))
        toks, lp = self.behavior(a)
        want = [None, None] + list(itertools.islice(toks, max(0, max_tokens - 2)))
        self.raw, self.processed, self.chosen = [], [], []
        for step, nat in enumerate(want[:max_tokens]):
            base = np.random.default_rng(step).uniform(-1, 1, VOCAB).astype(np.float32) + float(lp)
            if nat is None:
                for t, v in self.lang_scores.items():
                    base[t] = v
                base[self.pref[step]] = 30.0
            else:
                base[nat] = 30.0
            logits = mx.array(base)[None, :]
            self.raw.append(base.copy())
            for p in logits_processors or []:
                logits = p(self.chosen, logits)
            self.processed.append(np.array(logits[0]))
            logprobs = logits - mx.logsumexp(logits, axis=-1, keepdims=True)
            tok = int(mx.argmax(logprobs, axis=-1).item())
            self.chosen.append(tok)
            yield tok, logprobs[0]
