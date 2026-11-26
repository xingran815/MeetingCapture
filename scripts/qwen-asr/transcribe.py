#!/usr/bin/env python3
"""Transcribe a recording with Qwen3-ASR-1.7B (M11 first version), offline.

  transcribe.py <recording.m4a|.wav> [-o out.txt] [--languages de,tr | --language de]

Reads a COPY of a MeetingCapture recording: ch1 is the user's mic (`You`), ch2 the call audio
(`Others`). Prefer `<base>_clean.m4a` (echo already removed from the mic) when there is one.
A one-channel file is read as call audio. Writes `[hh:mm:ss] You: text` lines, the app's
transcript format, so `MeetingCaptureCLI --summarize-only out.txt` can write a report.

Unsure in v1: a line's time is its window's start, and a window can be 90 s long, so the order
of turns between You and Others inside a window is not kept. The input file is only read.
"""
import argparse
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from qwenasr import audio, guard, model  # noqa: E402


def stamp(s):
    s = int(s)
    return f"{s // 3600:02d}:{s % 3600 // 60:02d}:{s % 60:02d}"


def lines(tracks, m, language=None, log=None, languages=None):
    """[(start_s, speaker, text)] for the tracks of one recording, ordered by time."""
    names = ["You", "Others"] if len(tracks) >= 2 else ["Others"]
    out = []
    for name, x in zip(names, tracks):
        if audio.is_quiet(x):
            if log:
                log(f"{name}: nothing to hear, skipped")
            continue
        st = {}
        t0 = time.time()
        for a, _, text in guard.transcribe(m, x, language=language, stats=st, languages=languages):
            out.append((a, name, " ".join(text.split())))
        if log:
            log(f"{name}: {len(x) / audio.SR:.0f} s in {time.time() - t0:.0f} s, {json.dumps(st)}")
    out.sort(key=lambda r: (r[0], r[1]))
    return out


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n")[1])
    p.add_argument("recording")
    p.add_argument("-o", "--output", help="transcript path (default: <recording>.qwen.txt)")
    p.add_argument("--language", help="force one language, e.g. de (default: Qwen finds it)")
    p.add_argument("--languages", help="the languages spoken, e.g. de,tr: Qwen picks among these only")
    a = p.parse_args(argv)
    src = os.path.abspath(a.recording)
    out = a.output or os.path.splitext(src)[0] + ".qwen.txt"
    if os.path.abspath(out) == src:
        p.error("the output would overwrite the recording")
    log = lambda s: print(s, file=sys.stderr, flush=True)  # noqa: E731
    t0 = time.time()
    m = model.load()
    log(f"model loaded in {time.time() - t0:.0f} s")
    tracks = audio.read_tracks(src)
    rows = lines(tracks, m, a.language, log, a.languages.split(",") if a.languages else None)
    tmp = out + ".part"
    with open(tmp, "w", encoding="utf-8") as f:
        for s, who, text in rows:
            f.write(f"[{stamp(s)}] {who}: {text}\n")
    os.replace(tmp, out)
    import mlx.core as mx
    log(f"wrote {len(rows)} lines to {out} in {time.time() - t0:.0f} s, peak {mx.get_peak_memory() / 1e9:.1f} GB")


if __name__ == "__main__":
    main()
