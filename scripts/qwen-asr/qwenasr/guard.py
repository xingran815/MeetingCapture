"""Guarded long windows for Qwen3-ASR (M11).

Qwen reads long windows best, but on a long window it can loop, stop early, or translate one
language into the other. So a track is cut into short pieces at its pauses, the pieces are
grouped into windows of `win_min`..`win_max` seconds, and each window is decoded whole. A
window is split in two at its widest pause, and each half tried again, when:
  - the decode repeats itself (`loop`),
  - its text has fewer than `cov` x the words of its short pieces decoded one by one,
  - its mean token log-probability is more than `lpd` under that of its short pieces
    (a translation shows up this way).
A single piece is the last resort. Settings are the lab's tuned ones (final_qwen17).
Each result carries its start time in seconds, so lines can be timed and ordered.
"""
import re

import numpy as np

from .pieces import SR, pieces, units

DEFAULTS = dict(gap=0.3, smin=2.0, smax=20.0, pad=0.1, win_min=40.0, win_max=90.0,
                loop=True, cov=0.9, lpd=0.04)


def repeats(tokens):
    """The tokens end in one unit of n tokens repeated at least 4 times and 24 tokens in all."""
    for n in range(1, 31):
        k = max(4, -(-24 // n))
        if len(tokens) >= n * k and all(
            tokens[-n:] == tokens[-n * (j + 1): -n * j] for j in range(1, k)
        ):
            return True
    return False


def dedup(text):
    return re.sub(r"((?:\S+\s+){1,12}?)\1{3,}", r"\1", text)


class Decoder:
    """Decodes sample ranges of one track with a loaded mlx-audio Qwen3-ASR model, once each."""

    def __init__(self, model, loop=True, language=None, system_prompt=None):
        self.m, self.loop = model, loop
        self.language, self.system_prompt = language, system_prompt
        self.memo, self.calls, self.audio_s = {}, 0, 0.0

    def __call__(self, x, a, b):
        key = (a, b)
        if key in self.memo:
            return self.memo[key]
        import mlx.core as mx

        c = x[a:b]
        if len(c) < SR // 2:
            c = np.pad(c, (0, SR // 2 - len(c)))
        cap = int(30 + 14 * len(c) / SR)
        lang = self.m._language_name(self.language) if self.language else None
        toks, lps, looped = [], [], False
        for tok, logp in self.m.stream_generate(np.asarray(c), max_tokens=cap,
                                                system_prompt=self.system_prompt, language=lang):
            toks.append(int(tok))
            lps.append(logp[int(tok)])
            if self.loop and len(toks) >= 24 and len(toks) % 4 == 0 and repeats(toks):
                looped = True
                break
        self.calls += 1
        self.audio_s += len(c) / SR
        raw = self.m._tokenizer.decode(toks, skip_special_tokens=True)
        found, text = self.m.extract_language(raw)
        r = dict(text=str(text).strip(), lang=found, loop=looped or len(toks) >= cap,
                 lp=float(mx.mean(mx.stack(lps))) if lps else 0.0, n=len(toks))
        self.memo[key] = r
        return r


def windows(P, mn, mx_):
    """Greedy: close a window at its widest pause once it is at least `mn` s, before `mx_` s."""
    W, i, n = [], 0, len(P)
    while i < n:
        j, best = i, None
        while j < n and ((P[j][1] - P[i][0]) / SR <= mx_ or j == i):
            if j == n - 1:
                best = (1e9, j)
                break
            g = P[j + 1][0] - P[j][1]
            if (P[j][1] - P[i][0]) / SR >= mn and (best is None or g > best[0]):
                best = (g, j)
            j += 1
        if best is None:
            best = (0, max(i, j - 1))
        W.append((i, best[1] + 1))
        i = best[1] + 1
    return W


def transcribe(model, x, opts=None, language=None, system_prompt=None, stats=None):
    """[(start_s, end_s, text)] for one 16 kHz mono float32 track."""
    o = {**DEFAULTS, **(opts or {})}
    st = stats if stats is not None else {}
    for k in ("windows", "loops", "short", "low", "split", "leaf"):
        st.setdefault(k, 0)
    d = Decoder(model, o["loop"], language, system_prompt)
    P = pieces(x, gap=o["gap"], min_s=o["smin"], max_s=o["smax"], pad=o["pad"])

    def short(k):
        r = d(x, *P[k])
        return dedup(r["text"]) if r["loop"] else r["text"]

    def leaves(i, j):
        return [(P[k][0] / SR, P[k][1] / SR, t) for k in range(i, j) if (t := short(k))]

    def rec(i, j):
        if j - i == 1:
            st["leaf"] += 1
            return leaves(i, j)
        L = d(x, P[i][0], P[j - 1][1])
        bad = False
        if L["loop"] and o["loop"]:
            st["loops"] += 1
            bad = True
        elif o["cov"] and units(L["text"]) < o["cov"] * units("\n".join(t for *_, t in leaves(i, j))):
            st["short"] += 1
            bad = True
        if not bad and o["lpd"]:
            q = [d(x, *P[k]) for k in range(i, j)]
            ls = sum(v["lp"] * v["n"] for v in q) / max(1, sum(v["n"] for v in q))
            if L["lp"] < ls - o["lpd"]:
                st["low"] += 1
                bad = True
        if not bad:
            return [(P[i][0] / SR, P[j - 1][1] / SR, L["text"])] if L["text"] else []
        st["split"] += 1
        mid = (P[i][0] + P[j - 1][1]) / 2
        w = P[j - 1][1] - P[i][0]
        k = max(range(i + 1, j), key=lambda k: (P[k][0] - P[k - 1][1]) / SR - 4 * abs(P[k][0] - mid) / w)
        return rec(i, k) + rec(k, j)

    out = []
    for i, j in windows(P, o["win_min"], o["win_max"]):
        st["windows"] += 1
        out += rec(i, j)
    st["calls"], st["decoded_s"] = d.calls, round(d.audio_s, 1)
    return out
