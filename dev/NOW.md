# Now
Updated: 2026-12-11 · **M12 (faster echo removal, issue 38) is built and in PR 40, waiting on its 👤 check before the merge.** Spec: `docs/specs/12-faster-processing.md`. Decisions D-119 to D-122.

**What M12 did:** echo fits run on up to 8 cores, byte-identical (a 30-minute part 163 s → 52 s); the suppressor's read buffers are drained (peak 1.65 GB → 0.4 GB); each app job holds a user-initiated activity (a hidden AppKit probe: 106 s without, 58 s with, 52 s shown). Decode-once dropped (D-122). `check.sh --full` passed on `99aee82`; verifier no failures; deep review approve.

**Next step: the user's 👤 check, then merge.** Install the build (`scripts/build-app.sh --install`, the user's call: it re-signs the app), start Transcribe Again on a recording with echo, hide the app, and compare `echo_seconds` in the run log with a run in front. About the same: tick the spec's 👤 line, merge locally (`git switch main && git merge --ff-only m12-faster-echo && git push origin main`) once `gh pr checks 40` is green on the exact commit, comment on and close issue 38, write `dev/evidence/<date>-m12-report.md`, set PLAN's M12 row to done. Slower: fix on the same branch.

**M12 follow-ups (from diff reduction and deep review, none blocking):** pipeline the fit batches so the apply loop overlaps the next batch's fits, or one reader per worker; reuse `x`'s spectrum across refits; hold the activity around model downloads too; eight workers during a new recording is unmeasured (deep review low 3); a cancellation check in the fits must rethrow `CancellationError` past the "echo removal failed" fallback (low 6).

## Before M12
M10 status, 2026-12-11 · **M10 (transcripts: log, languages, repeat guard, history, two languages) is merged into `main` before its 👤 check, at the user's word (D-118).** Spec: `docs/specs/09-transcription.md`. Decisions D-110 to D-118. Report: `dev/evidence/2026-11-24-m10-report.md`. Issue 37 is closed.

**What issue 37 found:** every M10 feature was measured on and off on held-out speech (15 two-language sets, four AMI English meetings) and each gained more than its run-to-run variation, so none was removed (D-117, table in spec 09). The slowness the user saw is echo removal and the model, not M10.

**Next step: M12, faster echo removal (issue 38), on a new branch from `main`.** Read issue 38, then measure where a 30-minute call's processing time goes before changing anything. Two cheap speed wins left by M10's diff reduction belong there: each track's audio is decoded two or three times per part (language check, transcription, speaker turns), about 1–2 s and 115 MB each on a 30-minute track; and two languages on Turbo takes 4.4–6.5× one language's time.

**M10's 👤 check, still open:** the user reads a re-transcript of the lesson recording in the installed app (`scripts/build-app.sh --install`; Settings: Large v3 Turbo, both languages). Passing it: tick it in the spec, set PLAN's M10 row to done. A problem: fix it on a new branch from `main`.

**M9, still open:** merged without its 👤 check: the "Transcribe this meeting?" prompt (issue 28, PR 35).** The user chose to merge first and try it on a real call later (D-109). Issue 28 stays open until then. Report: `dev/evidence/2026-11-21-m9-report.md`. Decisions D-108, D-109.

**M9's check:** the user's real call. Install with `scripts/build-app.sh --install`, then: (1) start a call in a listed app; the panel shows after about 3 s (10 s in a browser, after macOS's Automation question); (2) Record, then hang up: "Call ended. Stop?" stops after 30 s; (3) start another call, Not This One: the menu bar shows `?` with Record This Call until the call ends. Passing it: tick the spec's 👤 line, set PLAN's M9 row to done, close issue 28. A problem: fix it on a new branch from `main`. The user chose to go on with M10 and M12 before it (2026-12-10).

Open loops:
- **M9 unsure until a real call:** Zoom or Teams may stop the mic on mute (over 10 s would count as the call ending), Safari's shared WebKit process, the panel over a full-screen call. M9 low left: the mic is polled on the main thread and the timer pauses while a menu is open. A recording started by hand never gets "Call ended. Stop?".
- **Swift 6.4 (installed 2026-11-21) defaults to the swiftbuild build system.** `check.sh` pins `--build-system native` (deprecated, to be removed in a future SwiftPM); `ci.sh`, `build-app.sh`, `install.sh` don't, and the two systems re-point `.build/debug`. Moving the unit runner to per-target bundles is the lasting fix: issue 33. The user chose to keep Swift 6.4 (Xcode 27.2, updated 2026-11-15) with the native pin until then.
- **M8 lows left:** the unshifted fit (no delay found) can treat a far track carrying the user's own voice at 0-1 ms (loopback or monitoring with `captureAllAudio`) as echo, so those lines show under a Speaker label; untested on a real setup. Each refit recomputes the same correlations three times (speed only). A periodic far side (hold music) could set the first-arrival lag a period early. Echo removal now takes about 19 s for a short CLI case in debug builds. Issue-31 goals not met: double-talk echo (real 4.09, synthetic 4.14 against 4.3), synthetic double-talk degradation, and the full-band ERLE, echo and degradation goals (report).
- **AEC lab machines:** the rented H200 is stopped (the user has its start and stop commands); the 2-core VM may still hold an old training queue.
- **M7 lows left:** a CLI call already under way isn't stopped when its job is cancelled (subprocess change, needs a security review); the shell's x+Enter doesn't ask; untested: cancelling a late-aborted job still queued, and a successful job finishing during a recording.
- **M10 lows left:** the scorer counts a line repeated by another speaker as looped and reads ASCEND's `[UNK]` as a word (spec 09); the simplify pass skipped behaviour-neutral restructurings (a `Track` enum, one pin rule in `Choice`, one `TranscriptHistory.write`, a `logged` job wrapper, injecting `RunLog` instead of detecting XCTest) as wider than a diff reduction. `scripts/qwen-asr/` is untracked here and belongs to `m11-qwen-asr` (D-116 is on that branch), so `check.sh` records the tree as dirty while it's there.
- **ShellCheck 0.12** (SC2337) flagged `grep -q` fed by a pipe; `check-workflows.sh` was fixed in M10. Other scripts passed.
- **Checks:** pre-push is sweeps only. CI skips `…SlowTests` classes. `check.sh` runs unit tests on 4 workers (D-77, D-79); don't run other heavy jobs alongside. `MicCaptureRestartTests` uses the real audio engine and can fail if another job uses the mic.
- **Reviews run before the push** on local commits that passed `check.sh` (D-89), all needed ones in parallel; fix after all have finished.
- **Reports are built to skim** by the user's rules (D-87, D-88).
- **M6 lows left (D-100):** `withoutAnyTokenShape` can split a value holding a capital TYPE name and digits so neither half is redacted; an imported recording without a sidecar or name stamp can take newer group reports as earlier. `e2e-full.sh` stops falsely in a clone under `/private/tmp` (path standardization).
- **M5.2 lows left:** the app doesn't say before Write the Report Again that group context will be used; an insight item is forced to "ai"; an earlier deadline can show as an owner-less to-do marked earlier.
- **M5.1 lows left:** the review step never sees notes; flag-mode `--summarize-only` doesn't cap notes at 100k; a failed write after Drop Edits loses the edits; a page added after a delete was confirmed is left unlisted.
- **App, left from M5:** VoiceOver reads the Re-run menu as "Refresh"; a progress event from a finished job can briefly reach the next queued one; the waveform shows the last 6 seconds, not the whole call.
- **App signing:** with no Apple Development identity the app is signed ad-hoc and loses its permissions on each rebuild (D-92).
- **App screenshots in tests:** launch with `MEETINGCAPTURE_E2E=1 MEETINGCAPTURE_HOME=<temp home>` and invented files; a hand-written sidecar needs `speakerNames`.
- `--live-check` ignores `MEETINGCAPTURE_CLI_ONLY` (D-90, low).
- `testACLIThatExitedIsNotWaitedOnForItsBackgroundChild` has a tight 1.2 s limit; it failed once under load.
- **Mic device changes mid-call** are untested on real hardware.
- Local `feature/coding-interview` and `feat/multi-provider-reasoning` stay unpushed (D-62).
- `NetworkRefusal` only covers `URLSession.shared`.

Needs you:
- The M9 real-call check (above).
- Whether to turn on GitHub's private vulnerability reporting (`SECURITY.md` asks for a detail-free issue until then).
