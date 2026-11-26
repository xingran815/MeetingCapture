# M11: Qwen3-ASR, a Python first version

Branch `m11-qwen-asr` from `main`. Started 2026-11-26 at the user's word, after the model lab
(`dev/tmp/asr-lab`, git-ignored) found Qwen3-ASR-1.7B the best free local model for mixed-language
speech: 10.4% word errors on 15 held-out sets against the app's 12.2% (M10, Large v3 Turbo, told
the languages). The app's own Whisper path is not changed in this milestone.

## What it is
`scripts/qwen-asr/`: a standalone tool that turns a copy of a recording into a transcript in the
app's format (`[hh:mm:ss] You: text`), offline.

| Piece | What |
|---|---|
| `setup.sh` | Python 3.12 venv and the model in `~/.local/share/meetingcapture/qwen` (outside git): packages from a hashed lock, `mlx-community/Qwen3-ASR-1.7B-8bit` at one pinned revision with its sha256 checked |
| `transcribe.py` | ch1 → `You`, ch2 → `Others`; a quiet track is skipped; writes `<recording>.qwen.txt` unless `-o` |
| `qwenasr/guard.py` | the lab's guarded windows: 40–90 s windows split at pauses when a decode loops, comes out short or is less sure than its short pieces |
| `bench.py` | runs a folder of test sets, writes text, time, speed and memory |

Privacy: the model and audio stay on the Mac; after setup, loading sets `HF_HUB_OFFLINE=1`.
Unsure in v1: a line's time is its window's start (up to 90 s), so the order of turns between
`You` and `Others` inside a window is lost. Qwen's forced aligner has no Turkish.

## Targets (user, 2026-11-26)
- **Overall:** under 5% mean word errors on the 15 held-out sets (stretch; real conversations are at 13.8%).
- **Turkish:** 90% of Turkish words right (Qwen 82%, app 87%).
- Rules: tune on the tune halves only; score held-out halves once per round, per kind of audio
  and for Turkish; stop after two rounds that each gain under 0.3 points, and report where it ended.

Improvements in order: (a) tell Qwen the language pair when known, (b) combine Qwen with Whisper
per window or by word vote, (c) short pieces only where the guard is unsure, (d) text normalisation
applied equally to every model, (e) optional local text correction, off by default.

## Extra tests
Videos with human-made captions in the spoken languages, for testing only, never tuning; kept
in `dev/tmp/`, never committed. A Turkish–German conversation corpus (TuGeBiC) if its licence allows.

## Done when
1. v1 reproduces the lab's 10.4% on the 15 held-out sets, within 0.3 points.
2. A two-track recording becomes a correct transcript, and `--summarize-only` writes a report from it.
3. Speed and peak memory measured on a 30-minute recording; peak under 6 GB.
4. Each improvement is scored against the targets above.
5. 👤 The user reads the lesson's Qwen transcript beside the app's M10 one (both from a copy).
6. Tests written by a fresh Sonnet subagent (fake model, no download); `/security-review` (new
   dependencies and a model download); reviewer; verifier. `check.sh --full` only if Swift changes.
