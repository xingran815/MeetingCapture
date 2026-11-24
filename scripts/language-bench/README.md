# Two-language bench (M10)

Scores transcription of calls that switch language, on public recordings with transcripts. Nothing here touches a user recording, and no audio goes in git: everything downloaded stays in one folder outside it, `dev/tmp/language-bench` below.

| Source | What is used | Licence |
|---|---|---|
| [MUSCAT](https://huggingface.co/datasets/goodpiku/muscat-eval) | shard 0 of 12 (489 MB): real German-English and Turkish-English conversations, one microphone, transcribed by segment | CC BY 4.0 |
| [FLEURS](https://huggingface.co/datasets/google/fleurs) | `de_de` and `tr_tr` dev (228 and 199 MB): read sentences, joined here into German-Turkish | CC BY 4.0 |

No open German-Turkish conversation with a transcript was found, so FLEURS stands in: real voices, but read, and the switches are made. The pauses in all sets are made too (`build.py`), because the sources come cut up.

```bash
B=dev/tmp/language-bench; H=https://huggingface.co/datasets
mkdir -p $B/data/muscat $B/data/fleurs/de $B/data/fleurs/tr
curl -sSL -o $B/muscat.parquet $H/goodpiku/muscat-eval/resolve/main/data/train-00000-of-00012.parquet
for l in de tr; do
  curl -sSL -o $B/data/fleurs/$l/dev.tsv $H/google/fleurs/resolve/main/data/${l}_$l/dev.tsv
  curl -sSL $H/google/fleurs/resolve/main/data/${l}_$l/audio/dev.tar.gz | tar xz -C $B/data/fleurs/$l
done
uv venv -p 3.12 $B/.venv && uv pip install -p $B/.venv/bin/python numpy scipy duckdb
$B/.venv/bin/python -I scripts/language-bench/unpack.py $B/muscat.parquet $B/data/muscat
$B/.venv/bin/python -I scripts/language-bench/build.py $B
swift build -c release --build-system native
scripts/language-bench/bench.sh $B <model folder> both mylabel tune
```

Four sets of about 4 minutes, each with a `tune` and a `test` half that share no sentence. Settings are chosen on `tune` only. `score.py` gives the word error rate and, per language, the share of its words that came out right.
