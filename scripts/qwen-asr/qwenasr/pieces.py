"""Cut a 16 kHz mono track into speech pieces at its pauses.

An energy detector: a frame is speech when it is above a threshold set between the track's
noise floor (10th percentile) and its speech level (90th percentile). Ported from the M11
model lab (dev/tmp/asr-lab/code/segment.py), where these settings were tuned on the tune
halves only. Unsure: it has no idea of voice, so steady loud noise counts as speech.
"""
import re

import numpy as np

SR = 16000
HOP = 320  # 20 ms frames


def frame_db(x):
    n = len(x) // HOP
    rms = np.sqrt((x[: n * HOP].reshape(n, HOP) ** 2).mean(1) + 1e-12)
    return 20 * np.log10(rms)


def speech_frames(x):
    e = frame_db(x)
    lo, hi = np.percentile(e, 10), np.percentile(e, 90)
    return e > max(lo + 6, hi - 28), e


def pieces(x, gap=0.3, min_s=2.0, max_s=20.0, pad=0.1):
    """Sample ranges [(a, b)] of speech: holes under `gap` closed, blips under 60 ms dropped,
    pieces under `min_s` merged into the nearer neighbour while under `max_s`, and pieces over
    `max_s` cut at their quietest 100 ms in the second half."""
    if len(x) < HOP:
        return []
    s, e = speech_frames(x)
    n = len(s)
    runs, i = [], 0
    while i < n:
        if s[i]:
            j = i
            while j < n and s[j]:
                j += 1
            if (j - i) * HOP / SR >= 0.06:
                runs.append([i, j])
            i = j
        else:
            i += 1
    m = []
    for r in runs:
        if m and (r[0] - m[-1][1]) * HOP / SR < gap:
            m[-1][1] = r[1]
        else:
            m.append(list(r))
    changed = True
    while changed and len(m) > 1:
        changed = False
        for i, r in enumerate(m):
            if (r[1] - r[0]) * HOP / SR < min_s:
                near = []
                if i > 0:
                    near.append((r[0] - m[i - 1][1], i - 1))
                if i < len(m) - 1:
                    near.append((m[i + 1][0] - r[1], i))
                for _, k in sorted(near):
                    if (m[k + 1][1] - m[k][0]) * HOP / SR <= max_s:
                        m[k][1] = m[k + 1][1]
                        del m[k + 1]
                        changed = True
                        break
                if changed:
                    break
    cut = []
    for a, b in m:
        while (b - a) * HOP / SR > max_s:
            lo = a + int(max_s * 0.5 * SR / HOP)
            hi = a + int(max_s * SR / HOP)
            w = np.convolve(e[lo:hi], np.ones(5) / 5, "same")
            c = lo + int(w.argmin())
            cut.append((a, c))
            a = c
        cut.append((a, b))
    out = []
    for k, (a, b) in enumerate(cut):
        s0 = a * HOP - int(pad * SR)
        s1 = b * HOP + int(pad * SR)
        if k and cut[k - 1][1] * HOP >= s0:
            prev = cut[k - 1][1]
            s0 = max(prev * HOP if prev == a else s0, (prev + a) * HOP // 2)
        out.append((max(0, s0), min(len(x), s1)))
    return out


_HAN = re.compile(r"[㐀-鿿]")


def units(text):
    """Rough amount of text: words, with a Chinese character as 0.6 of one."""
    return len(_HAN.findall(text)) * 0.6 + len(re.findall(r"[^\W_]+", _HAN.sub(" ", text)))
