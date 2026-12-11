# M12: faster processing, quality unchanged

**Goal:** a recorded call is processed faster, and the cleaned audio and transcript come out exactly as before. Issue 38, branch `m12-faster-echo` from `main` at `91cbe47`. Numbers 10 and 11 are taken by the unmerged `m11-qwen-asr` branch.

## Why
On an M4 with 16 GB, a 49-minute call with echo in both parts took 22.8 minutes, 12 of them in echo removal (issue 38, from the run log). Echo removal fits each 2 s window three times (`voiceRefits = 2`, M8) on one core; about 69% of its time is the Levinson solve. The app took 417 s on a part the CLI cleaned in 156 s.

## Design
| Part | Design |
|---|---|
| Fits on several cores | `EchoRemover.fitAndSubtract` reads a batch of windows one after another (the readers keep a position, so they aren't shared), until the batch holds `fitWorkers` windows with enough far side. `DispatchQueue.concurrentPerform` solves them; the filters are then used in the windows' order, as before. A fit reads only its own window, so the filters, and the cleaned file, are the same byte for byte. The FFT setup is shared: vDSP.h says setups are read-only and several executions may run on one at once |
| Worker cap | `min(cores, 8)` (D-119) |
| Suppressor memory | `EchoSuppressor`'s four passes over the stage file read through `FileHandle`, whose buffers are autoreleased; nothing drained them, so a 30-minute part peaked at 1.6 GB whatever the worker count. Each read now drains its own pool (D-121) |
| Job activity | `ProcessingActivity.during` holds `ProcessInfo.beginActivity(.userInitiated)` around each app job's work and ends it however the work ends: returned, thrown or cancelled. User-initiated also keeps the Mac from idle sleep until the job is done (D-120) |
| Decode once | Dropped (D-122): about 1–2 s of a 10–23-minute job, for a cache shared by the language check, the transcriber and the speaker model that would hold up to 230 MB |

## Measured (2026-12-11)
One 30-minute two-track part of a real call with echo, copied to a scratch folder; timings and byte comparisons only. M4, 4 performance and 6 efficiency cores, 16 GB, release build, `--clean-echo` (E2E lab path, which also splits the tracks). "Peak" is `time -l`'s peak memory footprint.

| Build | Workers | Wall | CPU | Peak | Cleaned file |
|---|---|---|---|---|---|
| `main` (before) | 1 | **163 s** | 157 s | 1.65 GB | reference |
| this branch, before the suppressor fix | 1 | 153 s | 150 s | 1.58 GB | identical |
| | 4 | 66 s | 169 s | 1.70 GB | identical |
| | 6 | 57 s | 193 s | 1.70 GB | identical |
| | 8 | 54 s | 218 s | 1.61 GB | identical |
| | 10 | 51 s | 237 s | 1.71 GB | identical |
| this branch | 1 | 152 s | 149 s | 260 MB | identical |
| | 4 | 63 s | 164 s | 354 MB | identical |
| | **8 (default here)** | **54 s** | 218 s | **395 MB** | identical |
| | 10 | 51 s | 238 s | 413 MB | identical |
| this branch, final code, re-timed | 8 | **52 s** | 224 s | 405 MB | identical |

**3.1× faster** at the default (163 s → 52 s), byte-identical for every worker count. Each worker adds about 17 MB at peak.

**The 4-against-8 peak from the prototype** (1.0 GB against 0.6 GB) wasn't the fits: sampled every 0.25 s, the fit stage held 99 MB on one worker and about 280 MB on eight, and the peak always came in the last seconds, in the suppressor, at anything from 1.0 to 1.7 GB resident in runs that differed only in timing. With its reads drained, the peak is 260 MB on one worker.

### Background slowdown
| Run | Wall | Cleaned file |
|---|---|---|
| CLI, `main`, background policy (`taskpolicy -b`, efficiency cores only) | 788 s | identical |
| CLI, this branch, background policy | 276 s | identical |
| AppKit probe (the real echo code, started from a main-actor `Task` as the app does), window shown, no hold | 52.3 s | reference |
| probe, app hidden, no hold | **106.0 s** | identical |
| probe, app hidden, holding the activity | **57.6 s** | identical |

So a hidden app is napped to about half speed, and the hold brings it back to within 10% of a shown window. One run each, on this branch's eight workers; the probe is a scratch app built from `EchoRemover.swift`, `EchoSuppressor.swift` and the weights, not kept in the repo. The app itself couldn't be driven here (no access to click in it), so the check by hand stays in the Done-when list.

### Echo figures
`scripts/aec-bench/eval.py` on all 16 clips (each synthetic one as single and double talk) with the release binary from `main` and from this branch: all 22 cleaned outputs are byte-identical and the results file is identical. Test split, both builds: real single talk AECMOS echo 4.29, ERLE 8.3 dB; real double talk echo 4.09, degradation 3.99; synthetic single talk echo 4.10, ERLE 32.3 dB; synthetic double talk echo 4.14, degradation 3.74, PESQ 2.16.

## Done when
- [x] Cleaning a 30-minute two-track part with echo is at least 2× faster than before on the same machine, timed with the built release binary. **163 s → 52 s (3.1×).**
- [x] One worker and several workers give byte-identical cleaned audio. A test proves it on a short invented fixture. **`EchoFitWorkersTests` (fast) and `EchoFitWorkersSlowTests`: 0, 1, 2, 3, 8, 20 and the default, with and without a silent far side.**
- [x] Peak memory during echo removal is measured for 1, 4 and 8 workers and the cap is chosen from it. **Table above; cap 8 (D-119).**
- [ ] 👤 A job started in the app and left in the background takes about as long as the same job in the foreground. Seen by hand; the hold is released when the job ends, fails or is cancelled (test).
- [x] The echo figures on `scripts/aec-bench` don't change. **22 of 22 outputs byte-identical.**
- [ ] `scripts/check.sh --full` passes; verifier and deep review (concurrent code) before the push.

## Not in this milestone
- Changing the model or any transcription setting.
- Running echo removal while the other track is transcribed.

## Unsure
- The cap is chosen on one machine. A Mac with fewer performance cores gains less from each worker, and one with more cores is held at 8.
- The worker count doesn't follow memory pressure; 8 workers add about 140 MB over one.
