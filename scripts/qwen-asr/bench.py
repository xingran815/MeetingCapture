#!/usr/bin/env python3
"""Run the transcriber over a folder of test sets: <sets>/<name>.wav (mono, 16 kHz) ->
<out>/<name>.txt, plus <out>/meta.jsonl with time, speed and memory. Scoring is separate.

  bench.py <sets-dir> <out-dir> [--split test] [--only ascend,muscat_tr] [--opt cov=0.9 ...]
"""
import argparse
import glob
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from qwenasr import audio, guard, model  # noqa: E402


PAIRS = {"ascend": ("zh", "en"), "fleurs_fren": ("fr", "en"), "fleurs_inter": ("de", "tr"),
         "fleurs_tight": ("de", "tr"),
         **{f"{c}_{l}": (l, "en") for c, ls in (("cose", "de es fr"), ("csf", "de es fr zh"),
                                                  ("muscat", "de tr vi zh")) for l in ls.split()}}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("sets")
    p.add_argument("out")
    p.add_argument("--split", default="test")
    p.add_argument("--only", default="")
    p.add_argument("--language", default=None)
    p.add_argument("--pairs", action="store_true", help="tell Qwen each set's two languages")
    p.add_argument("--opt", action="append", default=[])
    a = p.parse_args()
    opts = {k: json.loads(v) for k, v in (kv.split("=", 1) for kv in a.opt)}
    os.makedirs(a.out, exist_ok=True)
    names = sorted(os.path.basename(f)[:-4] for f in glob.glob(os.path.join(a.sets, "*.wav")))
    names = [n for n in names if n.endswith("_" + a.split) and
             (not a.only or n.rsplit("_", 1)[0] in a.only.split(","))]
    if a.pairs and (missing := sorted({n.rsplit("_", 1)[0] for n in names} - PAIRS.keys())):
        p.error(f"--pairs: no language pair for {', '.join(missing)}")
    t0 = time.time()
    m = model.load()
    load_s = time.time() - t0
    import mlx.core as mx
    for n in names:
        dst = os.path.join(a.out, n + ".txt")
        if os.path.exists(dst):
            continue
        x = audio.read_tracks(os.path.join(a.sets, n + ".wav"))[0]
        st = {}
        t = time.time()
        langs = PAIRS[n.rsplit("_", 1)[0]] if a.pairs else None
        rows = guard.transcribe(m, x, opts, language=a.language, stats=st, languages=langs)
        el = time.time() - t
        with open(dst, "w", encoding="utf-8") as f:
            f.write("\n".join(r[2] for r in rows))
        meta = dict(set=n, audio_s=round(len(x) / audio.SR, 1), sec=round(el, 1),
                    x_real=round(len(x) / audio.SR / el, 2), load_s=round(load_s, 1),
                    peak_gb=round(mx.get_peak_memory() / 1e9, 2), opts=opts, language=a.language, languages=langs, stats=st)
        with open(os.path.join(a.out, "meta.jsonl"), "a") as f:
            f.write(json.dumps(meta) + "\n")
        print(n, meta["x_real"], "x", meta["peak_gb"], "GB", flush=True)
        mx.clear_cache()


if __name__ == "__main__":
    main()
