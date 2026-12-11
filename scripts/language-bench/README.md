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

## One-language English: AMI (issue 37)

| Source | What is used | Licence |
|---|---|---|
| [AMI Meeting Corpus](https://groups.inf.ed.ac.uk/ami/corpus/) | the four headsets of ES2004a, IS1009a, TS3003a and EN2002b (663 MB) and the manual annotations 1.6.2 (23 MB): real meetings in English, many speakers not native | CC BY 4.0 |

`ami.py build` turns each meeting into a two-track call (headset 0 as the mic, the other three as the other side), each headset turned down 40 dB outside its own speaker's annotated speech, because every headset also hears the others. `ami.py score` gives word error per track and together, and looped lines.

```bash
A=dev/tmp/ami; M=https://groups.inf.ed.ac.uk/ami
mkdir -p $A/download $A/ann
for m in ES2004a IS1009a TS3003a EN2002b; do for h in 0 1 2 3; do
  curl -sSLf -o $A/download/$m.Headset-$h.wav $M/AMICorpusMirror/amicorpus/$m/audio/$m.Headset-$h.wav
done; done
curl -sSLf -o $A/download/ann.zip $M/AMICorpusAnnotations/ami_public_manual_1.6.2.zip && unzip -q $A/download/ann.zip -d $A/ann
uv venv -p 3.12 $A/.venv && uv pip install -p $A/.venv/bin/python numpy rapidfuzz
$A/.venv/bin/python -I scripts/language-bench/ami.py build $A/download $A/ann $A/sets
# then, for each meeting: MeetingCaptureCLI --transcribe-only <copy of $A/sets/<m>.wav> --model … --model-folder … --no-aec
$A/.venv/bin/python -I scripts/language-bench/ami.py score $A/sets ES2004a <the .txt beside the copy>
```
