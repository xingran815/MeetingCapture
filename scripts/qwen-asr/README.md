# qwen-asr: transcribe with Qwen3-ASR-1.7B (M11 first version)

A standalone, offline Python transcriber for mixed-language recordings. The app still uses
Whisper; this tool is for trying Qwen on your own recordings. Spec: `docs/specs/10-qwen-asr.md`.

```bash
scripts/qwen-asr/setup.sh                       # once: venv + model (~2.3 GB) in ~/.local/share/meetingcapture/qwen
cp ~/Documents/MeetingCapture/<base>_clean.m4a /tmp/copy.m4a
~/.local/share/meetingcapture/qwen/venv/bin/python -I scripts/qwen-asr/transcribe.py /tmp/copy.m4a -o /tmp/copy.txt
.build/debug/MeetingCaptureCLI --summarize-only /tmp/copy.txt    # optional: a report from it
```

- Work on a copy. The tool only reads the recording, but a copy keeps the original out of reach.
- `<base>_clean.m4a` has the echo removed from your mic; use it when it exists, else `<base>.m4a`.
- `--language de` forces one language. By default Qwen finds the language of each window.
- Lines are `[hh:mm:ss] You: …` (mic) and `[hh:mm:ss] Others: …` (call audio). A line's time is
  the start of its window, which can be up to 90 s long, so turns inside a window aren't in order.
- `QWEN_HOME` moves the install. `setup.sh --model-from <HF_HOME>` copies the model from a cache
  that has it instead of downloading; the weights' sha256 is checked either way.
- `bench.py <sets-dir> <out-dir>` runs test sets (`<name>_test.wav`) for scoring.
