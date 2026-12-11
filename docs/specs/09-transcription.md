# M10: transcripts that can be trusted, and looked into when they can't

**Goal:** a call with two languages gives a usable transcript, a worse re-run never replaces a better one for good, and a log says what a run did. Branch `m10-transcription`, built on `m9-meeting-prompt` (PR 35) at the user's request; PR 35 merged on 2026-12-10, so it now sits on `main`.

## What went wrong (2026-11-23)
A short language lesson, taught in one language about another, was transcribed twice with different models. The second run replaced the first transcript and was much worse, though the recording was clear.

| Cause | How it was proven |
|---|---|
| The bigger model heard one track as English, 27% sure, and that was used for the whole track | Rerun with detection printed: log probability −1.30. Pinning the right language fixed that track |
| The repeat guard was off (`compressionRatioThreshold: nil`), so a stuck phrase filled windows | 16 repeated lines without it, 0 with it, on the small and medium models |
| Whisper takes one language for a track, and bends or translates the other | Seen with every model and either language pinned |
| The old transcript was overwritten, and nothing said which model or language made it | Code |

A re-run reads the raw M4A (never `_clean.m4a`), removes the echo again, and transcribes the two tracks separately.

## Design
| Part | Design |
|---|---|
| Repeat guard | `compressionRatioThreshold` 2.4, Whisper's default, for every model (D-110). The log-probability thresholds stay off (D-39) |
| Unsure language | Each track is heard in up to three loud 30 s windows, both tracks before either is transcribed. A track under 50% sure takes a sure language: its own from an earlier part, then the other track's; a track that sounds like noise lends none. Nobody sure: the likeliest, with a note (D-111) |
| Choosing | Settings › Speech language (app, shell `g`), `--language`, and Transcribe Again In for one run |
| Two languages | A second language beside the first. `SpeechPhrases` cuts each track at its pauses (judged as speech on stretches without 0.7 s of pause, then split at 0.3 s, at most 12 s). Whisper's own language step is read for just the two languages and gives each phrase a score; a low one means the phrase may hold both, so it's cut at its quietest places and asked again. `LanguageRuns` picks the likeliest language for every piece, where changing has a price, joins neighbours in one language (at most 12 s). A run with a clear score is decoded once in its language; an unclear one, or one that came back without words, in both, and the surer is kept Softer speech is looked for in the gaps. 4.4 to 6.5 times the time of one language on Large v3 Turbo, 1.2 to 2.1 on Small (D-115, D-117) |
| Models | Large v3 Turbo (626 MB) joins the list. The default stays Small |
| History | `<base>.txt` is copied to `<base>.previous-1.txt` … `-9` before it's replaced; a full set replaces 9. If the copy fails, or the new run found no words, the transcript isn't replaced. Fixed names, so Move to Trash takes them (D-44) |
| Record | The sidecar's `transcribedWith`: model, languages, when |
| Log | `RunLog`, `~/Library/Logs/MeetingCapture/meetingcapture.log`, JSON lines, 0600, 1 MB then one old file (D-113). Types allow numbers, flags and one plain token only, so no transcript words, titles, paths, notes or error messages can get in. Never sent anywhere |
| Repeats | A track with 4 or more lines repeated word for word gets a note |

## Models compared
One real recording (4 minutes, two languages), read against the audio's content by hand; counts and judgement only, because the recording is private. Grades in brackets are from t3code's published model catalog (word error on public sets, first language / second language), not measured here.

| Model | One language pinned | Both, phrase by phrase |
|---|---|---|
| Small (B− / C−) | loops without the guard; weak words | usable, some invented lines; 74 s |
| Medium (B+ / B−) | loops without the guard; translates the second language | not run |
| **Large v3 Turbo, 626 MB (A− / B)** | loops without the guard; with it, loses stretches or bends one language | **best: no loops, both languages kept; 163 s as built** |
| Large v3 Turbo, full 1.6 GB | no better than the 626 MB one | not run |
| Large v3, 947 MB (A− / B) | translates and invents | worse than Turbo, 214 s |
| Turbo or v3 with a prompt naming both languages | drops stretches, wrong times | rejected |
| Qwen3-ASR 1.7B (A− / B−) | much worse: the second language written as the first, an endless loop on one track | much worse: guesses other languages and can't be held to two. On the invented German-Turkish set with short pauses 40% of words wrong, where Turbo with both languages had 9% |

Models in that catalog without both languages (Parakeet, Canary, Voxtral, Cohere, Granite) were left out. One recording is not a benchmark, so the next section is one.

## Measured on public speech
`scripts/language-bench/`: real German-English and Turkish-English conversations (MUSCAT) and German-Turkish joined from read sentences (FLEURS), both CC BY 4.0, about 4 minutes each. Settings were chosen on one half of each set; these are the other half, with no sentence in common. Share of words wrong, lower is better; Large v3 Turbo unless said.

| Held-out set | Detected | One language | Both, M10's first method | **Both, as built** | Small, first method | Small, as built |
|---|---|---|---|---|---|---|
| German-English talk | 52% | 52% | 9.7% | **6.4%** | 13.0% | 14.7% |
| Turkish-English talk | 84% | 27% | 22.8% | **13.5%** | 26.4% | 16.5% |
| German-Turkish, slow | 54% | 50% | 6.8% | **6.8%** | 17.2% | 16.4% |
| German-Turkish, quick | 51% | 38% | 25.6% | **8.8%** | 42.5% | 18.4% |

- Small with both got better on three sets and slightly worse on one. Turbo is the one to choose for two languages.
- The first method decoded every phrase in both languages and kept the surer. It loses to asking first mostly because a wrong-language decode is a fluent translation, and because phrases ended only at 0.7 s pauses.
- The settings barely matter around their values. Joining up to 20 s with no second decode was a little better on these held-out sets (7.4, 12.8, 6.0, 8.1), but worse on the tuning halves' real talk and on the real lesson, so the choice made on the tuning halves stands.
- The real lesson, which mixes single words into sentences, came out about the same as with the first method: some lines better, some worse. No method here gets a word of the other language inside a sentence reliably (0% of the Turkish words in the invented set made of such sentences).
- About 1 joined run in 23 has its last line end over 2 s before the speech does, on this clean speech. A noisy call may differ. The Turkish-English set still loses the most (35 of 587 words missing).
- Time for 4 minutes, one track: one language 23 s, both about 100 s on Turbo; 13 s and 26 s on Small. The Mac wasn't idle.

## Does each feature earn its place? (2026-12-10, issue 37)
Every feature was run on and off through the built release binary (`--transcribe-only`, `--no-aec`), twice each, on speech none of M10's settings were tuned on: the 15 two-language test halves in `dev/tmp/asr-lab/data/sets` (MUSCAT, FLEURS, ASCEND, CoSE, CS-FLEURS) and four one-language English meetings from AMI. Off switches were uncommitted edits, removed afterwards. Share of words wrong over all words, lower is better; "a / b" is run 1 / run 2. Large v3 Turbo unless said.

| Feature | Measured gain on held-out speech | Time cost | Kept or removed |
|---|---|---|---|
| Repeat guard (`compressionRatioThreshold` 2.4) | One language set on two-language talk, its proven failure: **27.9 / 26.1% with it, 30.3% without; 3 looped lines against 14**. AMI English: Small 25.3 / 25.3 against 25.6 (3 looped against 5), Turbo 24.3 / 24.2 against 24.3. Two languages by phrase: 9.2 either way | none on English (433 against 432 s); about 7% where it retries loops | **kept** |
| Language check: three loud windows, borrowing under 50% sure | Against `main`'s one window: detected language on 15 sets **27.2 / 27.3% against 32.4 / 32.4**; ASCEND alone 23.8 against 84.6, because one window heard English 95% sure and three heard Chinese. AMI on Small **25.3 / 25.3 against 27.6 / 27.6**: the other side of TS3003a was heard as Dutch, 56% sure in one window; three windows made it 39%, so it borrowed the mic's English: that meeting went from 30.2 / 30.7% to 18.3 / 17.5%. Turbo on AMI: same, every track heard as English over 95% sure | within run-to-run noise here; 5–9 s per 30-minute part in the app's log | **kept** |
| Two languages by phrase | All 15 sets: **13.2% against 27.9 / 26.1 one language, 27.2 detected**. Talk that switches between sentences (7 sets): **12.7 against 55.2**. Switching inside sentences (8 sets: ASCEND, CoSE, CS-FLEURS): 13.6 against 12.3, **1.3 worse**. Small: 19.7 against 62.6 between, 26.9 against 22.2 within | 4.4× one language between sentences, 6.5× within (Turbo); 1.2× and 2.1× on Small | **kept**, for calls that switch between sentences |
| Large v3 Turbo against Small | AMI English: **24.3 / 24.2% against 25.3 / 25.3**; equal on two meetings, 2–3 points better on two. Two languages by phrase: **13.2 against 24.3**. One language: 27.9 / 26.1 against 36.9 / 37.2 | 1.9× on English (465 against 243 s for 86 minutes of two-track calls), 4.2× with two languages | **kept in the list**; Small stays the default |
| Transcript history, run log | Not quality methods: a worse re-run can't replace a transcript for good, and the log says what a run did. No harm found | none measured | **kept** |

**Run-to-run variation.** With the guard on, a retried window is decoded a little warmer, which is random: one set moved 7 points between runs (FLEURS German-Turkish, quick, detected) and a 15-set total at most 1.8 points (one language). With the guard off, and in two-language mode on Turbo, both runs were identical. Every gain kept above is larger than the variation of the setting it was compared with.

**What the numbers don't show.**
- AMI's headsets also hear each other, so each was turned down 40 dB outside its own speaker's annotated speech: clean, separate tracks with no echo, which is easier than a real call. Fillers (um, uh, hmm) were left out on both sides. Its references write numbers as words and Whisper writes digits, which counts against every setting alike.
- The guard cost 0.5 points with the language detected (27.2 against 26.7), from retries landing differently on two sets where detection chose the wrong language. Its gain where it was built for (a language set by hand on mixed talk) is larger, and it is Whisper's own default.
- Borrowing was seen helping once (TS3003a on Small). No held-out case was found where it hurt, but calls where the two sides really speak different languages aren't in these sets: there an unsure track would take the other side's language.
- CoSE and part of CS-FLEURS use synthetic voices. The two-language sets are 4 minutes and have made pauses; the AMI meetings are 14 to 30 minutes.
- Two-language mode can't write a word of the other language inside a sentence any better than one language can, and is slower there; the 1.3-point loss is on such talk.
- `score.py` counts a line repeated by a different speaker as looped, and reads ASCEND's `[UNK]` as a word no setting can get right (about 0.5 points on that set). Both apply to every setting alike, so no comparison above changes (deep review, low).

Rerun: `scripts/language-bench/README.md` (AMI section). The on/off runs used one-line edits: the guard set to nil, and detection with one window and every guess treated as sure, which is what `main` did.

## Done when
1. A two-language recording transcribed with both chosen has no loops and keeps both languages (checked on a copy of the real one).
2. An unsure track never sets its own language when another track is sure. Test with the failure's own numbers.
3. A re-run keeps the old transcript, and can't replace it if keeping fails.
4. The log of a run shows model, languages, sureness, echo and times, and a test proves a planted sentence, path and error message never reach it.
5. Language and log are reachable in both front ends (`docs/parity.md`).
6. Single-language results don't get worse from the guard: checked on short spoken Chinese, Japanese, Turkish, Korean, Thai and Hindi (synthetic voices): identical with and without the guard, or a loop gone; the Chinese, Thai and Hindi texts were read against their scripts and were whole, with an invented line in the trailing silence for Thai (both models) and Hindi (Small).
7. Each feature's quality gain is measured on held-out speech, on and off, and a feature without one is removed (issue 37): table above, none removed.

## Unsure
- The phrase levels were tuned on one call and on invented noise. Small changes move the cuts, and on that call some lines got better and others worse. `unsureUnder` and the 12 s cap come from the tuning halves and that call.
- Soft speech under 0.6 s beside loud speech, or closer than about 0.5 s to it, can be missed in two-language mode.
- If every retry of a window still looks like a loop, WhisperKit keeps the last, warmest one, which can be odd.
- A very short noise can still come back as "Okay" or "Ja" in two-language mode.
- A sentence with both languages inside it still comes out in one, unless there's a dip between them.
- The settings were picked on public German-English, Turkish-English and (joined, read) German-Turkish speech. Other pairs, accents and phone lines aren't measured.
- A phrase cut at its quietest place can be cut inside a word when it has no dip. It matters only if the halves get different languages.
- A language Whisper knows poorly may win a phrase by chance; only the two chosen ones are tried.
