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

The pieces are decoded only to check the window, and on test sets that changed the text in 2 of
60 windows while costing half the time. With `gate_lp` set (M12, off by default), a top-level
window is trusted without its pieces when its own mean log-probability is at least `gate_lp`,
it didn't loop, and its tokens per second are at least `gate_rate` x the recording's median;
its text is then spread over the pieces by their length, not by their decodes (rougher times).
Each result carries its start time in seconds, so lines can be timed and ordered.
"""
import re

import numpy as np

from .pieces import SR, pieces, units

DEFAULTS = dict(gap=0.3, smin=2.0, smax=20.0, pad=0.1, win_min=40.0, win_max=90.0,
                loop=True, cov=0.9, lpd=0.04, spread=True, gate_lp=None, gate_rate=0.6)


def repeats(tokens):
    """The tokens end in one unit of n tokens repeated at least 4 times and 24 tokens in all."""
    for n in range(1, 31):
        k = max(4, -(-24 // n))
        if len(tokens) >= n * k and all(
            tokens[-n:] == tokens[-n * (j + 1): -n * j] for j in range(1, k)
        ):
            return True
    return False


_ATOM = re.compile(r"[㐀-鿿]|[^\s㐀-鿿]+")
_HAN1 = re.compile(r"[㐀-鿿]")
_CJK = re.compile(r"[\u3000-\u303f\u3400-\u9fff\uff00-\uffef]")  # Han and CJK punctuation: no space between


def spread(text, parts, by_time=False):
    """A window's text, which is better than its pieces' own decodes, split back over those
    pieces in proportion to how much each piece's own decode said, so each line keeps its
    piece's time. Words near a boundary can land one piece early or late (unsure by design).
    `by_time`: in proportion to each piece's length instead (no piece decodes needed). Shares
    by seconds of speech, and moving boundaries to the nearest sentence end, were tried in M12
    and placed words no closer to v1's times, so they aren't here."""
    atoms = _ATOM.findall(text)
    if not parts or not atoms:
        return [(parts[0][0], parts[-1][1], text)] if parts else []
    weight = [0.6 if _HAN1.fullmatch(a) else (1.0 if re.search(r"[^\W_]", a) else 0.0) for a in atoms]
    share = [max(b - a, 0.1) for a, b, *_ in parts] if by_time else [max(units(t), 0.5) for *_, t in parts]
    total_w, total_s = sum(weight) or 1.0, sum(share)
    bounds, acc = [], 0.0
    for s in share:
        acc += s
        bounds.append(acc / total_s * total_w)
    out = [[] for _ in parts]
    done, k = 0.0, 0
    for a, w in zip(atoms, weight):
        while k < len(parts) - 1 and done + w / 2 > bounds[k]:
            k += 1
        out[k].append(a)
        done += w
    rows = []
    for (a, b, _), words in zip(parts, out):
        if words:
            s = ""
            for wd in words:
                s += wd if not s or (_CJK.match(wd[0]) and _CJK.match(s[-1])) else " " + wd
            rows.append((a, b, s))
    return rows


def dedup(text):
    return re.sub(r"((?:\S+\s+){1,12}?)\1{3,}", r"\1", text)


class Decoder:
    """Decodes sample ranges of one track with a loaded mlx-audio Qwen3-ASR model, once each."""

    def __init__(self, model, loop=True, language=None, system_prompt=None, languages=None):
        self.m, self.loop = model, loop
        self.language, self.system_prompt = language, system_prompt
        self.memo, self.calls, self.audio_s = {}, 0, 0.0
        self.allowed, self._masks = None, {}
        if languages and not language:
            # Qwen writes `language <Name><asr_text>` before the text, each name one token.
            # Only the chosen names are allowed at that step, so it can't pick a third language.
            tok = self.m._tokenizer
            self.lang_tok = tok.encode("language", add_special_tokens=False)[0]
            self.allowed = []
            for code in languages:
                name = self.m._language_name(code)
                ids = tok.encode(" " + name, add_special_tokens=False) if name else []  # " German": one token after "language"
                if not name or len(ids) != 1:
                    raise ValueError(f"unsupported language: {code}")
                self.allowed.append(ids[0])

    def _only_allowed(self, true_lp):
        """A logits processor: first token `language`, then one of the allowed names. The
        unrestricted log-probabilities of those two steps go into `true_lp`, so the guard's
        sureness check sees what the model would have said, not the forced 0."""
        import mlx.core as mx

        state = {"step": 0}

        def proc(tokens, logits):
            step = state["step"]
            state["step"] += 1
            if step > 1:
                return logits
            true_lp.append(logits - mx.logsumexp(logits, axis=-1, keepdims=True))
            keep = [self.lang_tok] if step == 0 else self.allowed
            key = (step, logits.shape[-1])
            if key not in self._masks:
                m = np.full(logits.shape[-1], -np.inf, dtype=np.float32)
                m[keep] = 0.0
                self._masks[key] = mx.array(m)
            return logits + self._masks[key]

        return proc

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
        true_lp = []
        extra = {"logits_processors": [self._only_allowed(true_lp)]} if self.allowed else {}
        for tok, logp in self.m.stream_generate(np.asarray(c), max_tokens=cap,
                                                system_prompt=self.system_prompt, language=lang, **extra):
            toks.append(int(tok))
            step = len(toks) - 1
            lps.append(true_lp[step].reshape(-1)[int(tok)] if step < len(true_lp) else logp[int(tok)])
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


def transcribe(model, x, opts=None, language=None, system_prompt=None, stats=None, languages=None):
    """[(start_s, end_s, text)] for one 16 kHz mono float32 track. `language` forces one;
    `languages` (e.g. ["de", "tr"]) lets Qwen choose per decode among those only."""
    o = {**DEFAULTS, **(opts or {})}
    st = stats if stats is not None else {}
    for k in ("windows", "loops", "short", "low", "split", "leaf", "gated"):
        st.setdefault(k, 0)
    d = Decoder(model, o["loop"], language, system_prompt, languages)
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
            if not L["text"]:
                return []
            if o["spread"] and o["cov"]:
                return spread(L["text"], leaves(i, j))
            return [(P[i][0] / SR, P[j - 1][1] / SR, L["text"])]
        st["split"] += 1
        mid = (P[i][0] + P[j - 1][1]) / 2
        w = P[j - 1][1] - P[i][0]
        k = max(range(i + 1, j), key=lambda k: (P[k][0] - P[k - 1][1]) / SR - 4 * abs(P[k][0] - mid) / w)
        return rec(i, k) + rec(k, j)

    W = windows(P, o["win_min"], o["win_max"])
    trusted = [False] * len(W)
    if o["gate_lp"] is not None and W:
        tops = [d(x, P[i][0], P[j - 1][1]) for i, j in W]
        rates = [L["n"] / max((P[j - 1][1] - P[i][0]) / SR, 1e-3) for L, (i, j) in zip(tops, W)]
        med = float(np.median(rates))
        trusted = [not L["loop"] and L["text"] != "" and L["lp"] >= o["gate_lp"] and r >= o["gate_rate"] * med
                   for L, r in zip(tops, rates)]
    out = []
    for (i, j), ok in zip(W, trusted):
        st["windows"] += 1
        if ok:
            st["gated"] += 1
            L = d(x, P[i][0], P[j - 1][1])
            parts = [(P[k][0] / SR, P[k][1] / SR, "") for k in range(i, j)]
            out += spread(L["text"], parts, by_time=True) if o["spread"] else [(parts[0][0], parts[-1][1], L["text"])]
        else:
            out += rec(i, j)
    st["calls"], st["decoded_s"] = d.calls, round(d.audio_s, 1)
    return out
