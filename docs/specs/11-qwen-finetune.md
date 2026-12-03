# M12: fine-tune Qwen3-ASR on the H200

Started 2026-11-27 at the user's word: "do the optimization again on the more powerful vm,
improve the overall correctness to 95%, improve the correctness of Turkish to 90%", with leave to
gather data online and read papers. Builds on M11 (`docs/specs/10-qwen-asr.md`, D-116): Qwen3-ASR-1.7B
8-bit with guarded windows, 10.4% mean word errors on the 15 held-out halves, Turkish 82%.

## Targets
- Mean word errors 5% (95% correct) on the 15 held-out halves; Turkish 90% of words right.
- Honest prior (research notes, `dev/tmp/m12/research.md`): the best published systems reach
  ASCEND 9.4% and MUSCAT 12–24% with in-domain training, so 5% overall is unlikely; 7–8% is a
  stretch. Turkish 90% is plausible on read and stitched speech after fine-tuning.
- The result must still run on the Mac: the same guard, MLX, 8-bit, peak under 6 GB.

## Plan
1. **H200 setup:** start the H200 (its ID is in `dev/tmp/h200.md`, not committed), a venv with torch and the official
   `qwen-asr` fine-tuning code; try MLX's CUDA backend so the M11 guard runs unchanged there.
2. **Baseline on the H200:** the M11 pipeline (bf16 and 8-bit) on the tune halves; measure the
   cost of 8-bit.
3. **Training data, never from a scoring source:**
   - Turkish: ISSAI Turkish Speech Corpus, MediaSpeech tr, FLEURS tr **train split only**,
     Common Voice tr where it can be downloaded within its terms.
   - Replay so other languages don't get worse: FLEURS train (de, en, fr, es, zh, vi), ASCEND **train**.
   - Mixed windows: 40–90 s stitched from those utterances, de–tr and X–en, tagged with the
     window's main language, matching how the guard decodes.
   - Never: MUSCAT (its halves are both used), FLEURS dev/test, CS-FLEURS, CoSE-E, ASCEND
     validation/test.
4. **Full SFT** of Qwen3-ASR-1.7B (official recipe: lr 2e-5, effective batch 128, 1–2 epochs),
   tuned on the tune halves; the held-out halves scored once per round.
5. **Cheap extras:** a context prompt (the pair, the topic), tried on the tune halves.
6. **Back to the Mac:** convert the winner to MLX 8-bit (`mlx_audio.convert`), pin and hash it
   like v1, score the held-out halves and the lesson there.
7. **Extra tests from online data** (testing only): videos with human captions, kept in `dev/tmp/`.

## Rules
- Tune halves for choices; held-out halves once per round; stop after two rounds that each gain
  under 0.3 points (run-to-run variation is about 0.25).
- Datasets' licences are recorded; weights trained on them stay out of git until checked.
- The VM is stopped when idle and at the end.

## Done when
1. The H200 baseline reproduces M11 on the tune halves within run-to-run variation.
2. Each round is scored against the targets, per kind of audio and for Turkish.
3. The winner runs on the Mac in MLX 8-bit: held-out score, speed, peak memory.
4. 👤 The user reads the lesson transcript from the winner.
5. Tests by a fresh Sonnet subagent for any new tool code; `/security-review` (downloads, a
   remote VM, new dependencies); reviewer; verifier.
