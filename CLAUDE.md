# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

**MeetingCapture** — a local-first macOS meeting helper with a terminal shell (`meetingcapture`) and a SwiftUI desktop app (`MeetingCapture.app`). It records a call and the user's mic on two tracks, removes speaker echo after the call, transcribes locally with WhisperKit, labels speakers, and writes a report (one self-contained HTML page plus `.md` and `.report.json`). Reports run through the user's own `claude`/`codex` subscription CLIs by default; API configurations are optional. Audio and transcription never leave the machine; only redacted transcript text (plus opted-in notes and a group's earlier reports) goes to the model.

State after the refactor (M1–M6): capture, echo removal, transcription, speaker labels, scenario reports, the desktop app, the notebook (rename, notes, edits, delete to the Trash) and groups (shared report context with the "From an earlier report" mark) all work. Since then: the Terminal Native UI, menu bar extra and logo (M7), echo removal measured on the AEC-Challenge data with a neural mask (M8), the "Transcribe this meeting?" prompt (M9), a run log, two-language transcription, the repeat guard and transcript history (M10), and echo fits on several cores with no background slowdown (M12). User docs: `README.md`, `docs/llm-usage.md`, `SECURITY.md`, `docs/parity.md`. Specs for each milestone: `docs/specs/`.

## Build & run

Swift Package Manager, macOS 26 only (D-92). Dependencies: WhisperKit (with SpeakerKit). Targets: `MeetingCaptureCore` (all logic), `MeetingCaptureCLI` (one-line `main.swift`), `MeetingCaptureDesktop` (SwiftUI, no core logic).

```bash
swift build
.build/debug/MeetingCaptureCLI                 # interactive shell (primary UX)
.build/debug/MeetingCaptureCLI --help          # flag mode, for scripts
.build/debug/MeetingCaptureCLI --summarize-only /tmp/m.txt   # writes the report beside the .txt
scripts/build-app.sh [--install]               # .build/MeetingCapture.app, optionally to ~/Applications
./install.sh                                   # release CLI to ~/.local/bin/meetingcapture, hooks, TCC prompts
```

Swift 6.4 defaults to the swiftbuild build system, whose test layout `check.sh` doesn't read, so `check.sh` passes `--build-system native`; do the same for a hand-run `swift test`.

Run the compiled binary, never `swift run`: TCC (Screen Recording) is keyed to the binary path. The app has its own TCC identity (`com.meetingcapture.desktop`); signed ad-hoc it loses its grants on every rebuild (D-92).

Automated tests: `scripts/check.sh` (see the devkit block). Capture changes also get a check by hand: record, inspect with `afinfo`, read the `.txt`, `.md` and HTML outputs. App screenshots: `scripts/app-snapshots.sh` (the app draws itself under `MEETINGCAPTURE_E2E=1` with `scripts/app-demo-home.sh`'s invented library and `MEETINGCAPTURE_DEMO=recording|paused|processing|library`).

## Permissions

- **Screen & System Audio Recording** — add `.build/debug/MeetingCaptureCLI` or `~/.local/bin/meetingcapture`. Missing grant: capture "succeeds" with a <0.5 s silent file; the code prints a hint.
- **Microphone** — prompted on first use; no prompt usually means silent denial.

## File-by-file

```
Sources/MeetingCaptureCLI/main.swift   calls MeetingCaptureApp.main; everything else is in MeetingCaptureCore

MeetingCaptureCore/
App.swift            flag parsing · --help · test-only flags behind MEETINGCAPTURE_E2E=1 · shell bootstrap · flag-mode pipeline · setbuf
AppHome.swift        the folder holding .config/MeetingCapture; MEETINGCAPTURE_HOME replaces it only with MEETINGCAPTURE_E2E=1
DesktopAPI.swift     facade the app and shell share: AppSettings, Recorder, MeetingProcessor (stage events), Library/LibraryEntry, ModelStore, SummaryService, LaunchEnvironment (PATH for Finder launches), ReportNavigation, ProcessingActivity (the app's hold for a job, D-120)
Shell.swift          interactive menus: main (1 record … 6 library, 7 groups), settings, API configurations · orchestrates the pipeline
Menu.swift           termios cbreak list picker: Menu.pick (one-shot) + Menu.run (stays open, redraws in place)
MeetingApps.swift    catalog of conferencing apps for SCStream audio auto-detection (Zoom, Teams, Webex, VSee, Chrome, Safari)
CallWatcher.swift    which meeting app holds the mic (CoreAudio process objects) · pure call start/end state · meeting-site hosts; reports only, never starts capture (D-108)
Config.swift         persisted settings (JSON) · llmRoute, primaryCLI, tier models, daily cap, redaction, retention · llmProfiles + active profile · legacy-path and legacy-schema migration
LLMProvider.swift    API presets (deepseek/openai/ollama/anthropic/custom) · LLMAPIStyle (OpenAI chat vs Anthropic Messages) · ReasoningStyle/ReasoningEffort · LLMProfile
APIKeyStore.swift    per-profile API keys (~/.config/MeetingCapture/llm_api_keys.json, mode 0600)
AudioCapture.swift   SCShareableContent → SCContentFilter → SCStream
MicCapture.swift     AVAudioEngine input tap · format conversion to 48 kHz mono
MicStartGate.swift   holds the mic until system audio starts
TrackWriter.swift    two tracks (ch1 mic, ch2 system), int16 WAV; 30-min chunk rotation; pause/resume
CMSampleBuffer+PCM.swift  CMSampleBuffer → AVAudioPCMBuffer (handles non-interleaved ABL)
RecordingStopper.swift  lets exactly one stop through; arm() holds early stops until capture is live
RecordingDiscard.swift  Abort: an unwanted recording's own parts and sidecar to the Trash, never by name matching beyond its base, sidecar last
RecordingFiles.swift  how a recording's parts relate (meeting.wav, meeting_part2.wav, …; WAV or M4A)
EchoRemover.swift    after-the-call echo removal: lag and clock drift → sliding least squares, fitted on up to 8 cores (D-119) → EchoSuppressor · EchoEvidence, the delay-and-level check on each mic line
EchoSuppressor.swift  residual echo: classical per-bin gain × a full-band GRU mask (Accelerate, weights in the generated EchoSuppressorWeights.swift) + comfort noise · LinearStageFile, the int16 temp file between passes (D-106, D-107)
Transcribe.swift     WhisperKit wrapper · language heard in up to three loud 30 s windows · repeat guard · two languages: asks which per phrase, decodes a clear run once and an unclear one in both · timestamped segments
SpeechLanguage.swift which language each track is transcribed in, when detection is unsure · SpeechPin, the one or two the user chose
SpeechPhrases.swift  cuts a track at its pauses for the two-language mode
LanguageRuns.swift   which of two languages each piece is in (Viterbi over Whisper's own language scores) and which neighbours are decoded together (D-115)
TranscriptHistory.swift  keeps the transcript a re-run replaces as `<base>.previous-1.txt` … `-9`
RunLog.swift         JSON-lines log of what a run did; its types can't hold free text
SpeakerLabels.swift  mic track is `You`; speaker turns on the system track become `Speaker 1`, `Speaker 2`, …
RecordingPipeline.swift  recorded files → labelled transcript → M4A, verified → WAV deleted
AudioArchive.swift   WAV → M4A, WAV deleted only once the M4A is proven good
AudioRetention.swift `<base>.mcmeta.json` sidecar · retention · unfinished recordings
AudioCleanup.swift   `--audio-cleanup`: lists old recordings, deletes only on an explicit answer
Redactor.swift       regex redaction to `<EMAIL_1>`-style tokens before any LLM call, restored locally after · safePrefix: no cut inside a value a rule matches
LLMRouter.swift      which subscription CLI runs a call; tiers never mix across CLIs; switch only when usage is full
ModelCLI.swift       pure description of a CLI call (args, tier, parsing); CLIRunner.swift starts it (no shell, allow-listed env, empty temp cwd)
UsageLedger.swift    daily call count per CLI and last reported limits, file-locked
Summarize.swift      the API route: OpenAI-compatible /chat/completions or Anthropic /messages · per-provider reasoning · ping()
SummaryPipeline.swift  transcript → report: redactTogether (transcript, notes, group context in one token space), classify (cheap), sections (normal), concept search on names only (normal, tools on), review (frontier, transcript plus group context), restore · SummaryRoute picks CLI or API
Scenario.swift       scenario templates as JSON data: six built in, more from ~/.config/MeetingCapture/scenarios/*.json (D-82)
Report.swift         the Report model every report renders from · item `source: "earlier"` · TranscriptParser for `[hh:mm:ss] Speaker: text` lines
ReportRenderer.swift  JSON → self-contained HTML (all text escaped, http/https links only, CSP blocks outside requests), markdown, terminal text · ReportFiles writes .md, .report.json and `<yyyyMMdd_HHmmss>_<topic>.html`
Notebook.swift       the user's layer (`<base>.edits.json`, `<base>.notes.md`) merged at render · stale edits · delete to the Trash by the sidecar's lists only, sidecar last (D-93, D-95)
Groups.swift         `groups.json` (manual groups by base name, flock'd) · GroupContextBuilder: allow-listed, capped context from a group's earlier reports, never a transcript · ReportInputs gathers notes, context and a pinned scenario for every route (D-94, D-96, D-97)
Diagnostics.swift    live checks that spend usage; only `check.sh --live` and `scripts/quality-compare.sh` run them

MeetingCaptureDesktop/   SwiftUI app on DesktopAPI: AppModel (one command path: perform/canPerform, activity), ContentView (top bar, library tree, status line), RecordViews, ReportViews (WKWebView, non-persistent store, theme laid over the page in the app only), NotebookViews, GroupViews, SettingsViews, Theme (Phosphor and Paper tokens, the shared terminal shapes), MeetingPrompt (the call-start panel, browser tab check, ⌃⌥R), MenuBar (the extra: glyphs drawn from packaging/brand coordinates, items), DemoState (E2E-only demo states and snapshots)

scripts/             check.sh, ci.sh, sweeps (sweep.sh, identity.sh), e2e, build-app.sh, live and quality scripts
scripts/language-bench/  M10's two-language scoring on public speech (MUSCAT, FLEURS); no audio in git
scripts/echo-lab/    M3.2's measuring tools: metrics, candidate methods, word scoring. Real calls only through real_counts.py, which prints counts
Tests/               MeetingCaptureCoreTests, MeetingCaptureDesktopTests (@testable import of the app target), FakeBin (fake claude/codex), Fixtures (invented only)
install.sh           build (release) → install to ~/.local/bin → hooks → trigger TCC prompts
```

## Defaults

All overridable in Settings (shell or app) or by flags.

| Setting | Default |
|---|---|
| Whisper | `openai_whisper-small`, VAD chunking off (D-39), repeat guard 2.4 (D-110), language auto; one or two can be chosen (D-112) |
| Report route | `config.llmRoute = .subscription`, primary CLI `claude`, the other only when usage is full |
| Tiers | cheap `haiku` / `gpt-6-luna`, normal `sonnet` / `gpt-6.1-sol`, frontier `opus` / `gpt-6-astra` (config, because names change) |
| Daily cap | 200 calls per CLI per local day (D-18), `~/.config/MeetingCapture/usage.json` |
| CLI API billing | refused (`allowCLIAPIBilling` false); `MEETINGCAPTURE_CLI_ONLY=1` refuses every API route (D-90) |
| Redaction | on; a group's switch can only turn its context redaction off |
| Scenario | classified per transcript (`meeting`, `therapy`, `interview`, `one_on_one`, `lecture`, `general`); low confidence → `general`, said so; `--scenario` forces one; a group can pin one |
| Echo removal | on (`--no-aec` off) |
| Output dir | `~/Documents/MeetingCapture` |
| Audio retention | 30 days after `transcribedAt`; 0 keeps forever |
| Safety cap | 480 min; Enter stops, Space+Enter pauses, x+Enter aborts to the Trash (shell only; flag mode stops); 30-min chunks |
| Audio source | meeting-app auto-detect, all six apps (an app added later starts enabled); `captureAllAudio` / `--all-audio` bypasses it |
| Group context cap | 24,000 characters, 4,000 of notes per report, earlier reports only, newest first |

**API configurations** (`config.llmProfiles`, one active via `selectedLLMProfileID`) are self-contained: provider, model, base URL, reasoning effort and format override, and their own key. `anthropic` speaks the Messages API (`x-api-key`, `anthropic-version`, required `max_tokens`, top-level `system`); everything else speaks `/chat/completions`. `apiStyle` and the reasoning format are host-aware (`api.anthropic.com` → Messages even on `custom`), with `reasoningStyleOverride` for unrecognized endpoints. On an API profile every step uses its one model, the schema is in the prompt, and there is no concept search (D-86). Key resolution per profile: `--llm-api-key` → `$LLM_API_KEY` → `APIKeyStore`. A saved Qianfan or Kimi profile is dropped on load; a pre-multi-profile config migrates to one profile with id `migrated-legacy`.

**Reports:** the model fills JSON only; `ReportRenderer` writes all HTML (spec 04). A failed review ships the draft with a "Not reviewed" banner; a malformed reply gets one retry, then a clear failure that keeps the transcript. Concept sources come only from the search call, reattached by name (D-84).

Settings JSON: `~/.config/MeetingCapture/config.json` (an old `~/Library/Application Support/` path migrates forward once). Corrupt file → defaults + warning + a `config.json.corrupt` copy, and retention becomes keep-forever (D-52, D-54).

## Architecture gotchas

These are load-bearing and not obvious from reading a single file:

- **SCStream always needs video.** Audio-only isn't a thing in ScreenCaptureKit. `AudioCapture` sets a 2×2 / 1 fps dummy video stream so the video path costs nothing.
- **WAV can't store non-interleaved PCM**, and AVAudioFile silently rewrites the file header to interleaved — which then mismatches a non-interleaved write buffer and crashes. `CMSampleBuffer+PCM.swift` interleaves on the fly; `TrackWriter` opens AVAudioFile as interleaved mono int16. Do not try to "simplify" back to non-interleaved. Internal mixing is float32; the float→int16 clamp + scale happens at the write boundary in `pushSystem()`.
- **Pause drops frames; it does not splice silence.** `TrackWriter.togglePause()` early-returns from `pushSystem`/`pushMic` while paused, and clears the mic FIFO on pause-entry to avoid a splice on resume. Audio time stays contiguous in the WAV — wall-clock pause gap simply doesn't exist in the file. Transcript timestamps reflect audio time.
- **System audio drives the mix clock.** `TrackWriter.pushSystem()` consumes a matching number of mic frames from a FIFO per call. Mic FIFO is capped at 1 s to prevent unbounded growth if the mic is disconnected mid-recording.
- **Long recordings are chunked.** `TrackWriter` rotates to a new WAV file every 30 minutes (`meeting.wav`, `meeting_part2.wav`, ...). This provides fault tolerance — if a crash occurs at minute 45, the first chunk is preserved. `Transcribe.transcribe(wavPaths:)` concatenates chunks with adjusted timestamps.
- **VAD chunking is off for every model (D-39).** On `.en` it lost speech after silence, and a separated track is mostly silence. An earlier 22 s dropout at a 30 s window boundary was why it was on; that isn't proven gone, so watch for it. `scripts/e2e.sh` proves speech after silence survives.
- **Whisper takes one language per track, so a wrong guess costs the whole track (D-111).** Both tracks are heard before either is transcribed, and an unsure one borrows. `langProbs` in WhisperKit are log probabilities. WhisperKit skips the last `windowClipTime` (1 s) of what it's given, so a short phrase decodes to nothing unless it's set (`Transcriber.clipTime`). In two-language mode a decode in the wrong language is often a fluent translation, so its own sureness isn't enough: ask which language first (D-115).
- **The log takes types, not text (D-113).** Add a field as a number, flag or token; never widen `RunLog.Value` to a free string, because the repo is public and users paste logs.
- **Delete to the Trash goes through `Notebook.trashPlan` (M5.1).** It moves only names the sidecar lists plus the fixed `<base>.*` names, regular files only, skipping names another sidecar lists, and the sidecar last. Nothing of the user's (title, edits, notes) goes in `report.json`, which every run rewrites.
- **Only a recording's own listed files may be deleted (D-44).** Retention goes by the sidecar's `audioFiles`, never by name matching, and only after `transcribedAt` is set, which a kept WAV or a track that sounds like only noise prevents (D-52, D-54, D-56). It covers the configured output folder only (D-45). Anything that deletes audio needs a test where a similarly named file survives.
- **Keys work before capture is live, so stops are held until `RecordingStopper.arm()`.** Without that, an early Enter hung the recording forever.
- **`--two-track-*` and `--finish-recording` need `MEETINGCAPTURE_E2E=1`,** because they overwrite and delete by path. Without it they stop with an error, rather than falling through to a real capture.
- **Mid-recording stop/pause uses stdin readability, not readLine.** `Shell.recordFlow()` installs `FileHandle.standardInput.readabilityHandler` before awaiting `capture.run()`, and removes it after. The handler dispatches on input: bare `" "` (after stripping CR/LF) → `pauseToggle()`, anything else → `manualStop()`. A blocking `readLine()` in a detached Task would leak the thread because Swift can't cancel blocking syscalls. Handler approach is clean. **Caveat:** the handler only fires on a real TTY — when stdin is piped (testing), libc fully buffers stdin and the FileHandle dispatch source never sees subsequent bytes. Pause/stop are not reachable from piped tests; verify via interactive tty.
- **`setbuf(stdout, nil)`** at the start of `MeetingCaptureApp.main` (`App.swift`) makes prompts and progress flush correctly and kept an early crash visible. Do not remove.
- **Sendable warnings exist** on `AudioCapture`'s Task/DispatchQueue captures. They're left as warnings deliberately; making the class an actor is a bigger refactor than we've invested in.
- **The mic is recorded raw, and the raw audio is the permanent record (D-65).** Echo comes off after the call in `EchoRemover`. `<base>.m4a` is always the raw recording; `<base>_clean.m4a` is an extra for listening: the same two channels with only the mic's echo removed (ch1 cleaned mic, ch2 system untouched, in sync; D-76), listed in the sidecar so retention removes both. A failed clean falls back to raw and loses nothing. Never prove or archive audio from the cleaned file alone.
- **The two clocks differ by about 8 ppm, so the lag moves during a call (D-66).** On `main-3` it climbs from 144 to 148 ms. A fixed or slowly adapting filter can't follow that: batch least squares got 8.7 dB without correcting the drift, 18.6 dB with it. `EchoRemover` measures the lag across the file, warps the reference, and fits again every 2 s.
- **A fit needs far more reference than taps.** Under 2 s of far side in the window, it reproduces the user's voice and subtracts it, so that window reuses the last good filter. The shift has to be the lag at the warp's pivot, not the median, or a fast mic clock puts the echo out of reach. One shift can't follow a lag step mid-part: that's only noted.
- **Echo fits run in parallel, and the output must not depend on how many (D-119).** `fitBatch` reads windows in order (`MonoReader` and `WarpedReference` keep state and aren't shared), solves them with `concurrentPerform`, and the filters are applied in window order. A change that lets one fit see another's result, or reads a file from a worker, breaks the byte-identical test.
- **A loop that reads through `FileHandle` or `Data` off the main thread needs its own `autoreleasepool` (D-121).** Nothing drains one there, so `EchoSuppressor`'s passes once held 1.6 GB for a 30-minute part.
- **App jobs hold a user-initiated activity (D-120).** Without it a hidden app was napped to half speed (106 s against 52 s on the same echo work). Any new kind of job goes through `AppModel.startJob`, which holds it.
- **Echo maths needs doubles.** Float32 in the Toeplitz solve loses about 10 dB. The lag search also has a false peak at exactly 0 in some windows, so it ignores under 2 ms and takes a median.
- **The neural mask must see the features it was trained on (D-107).** The lab trains on int16 WAV dumps of the linear stage, so `LinearStageFile` rounds to int16. Feeding float put far-silent frames under the floor the network learned, and the app took 20 dB off the user's voice while Python predicted nothing wrong. Score a new network through the built binary (`scripts/aec-bench`), never only in Python.
- **No echo peak means leave the mic alone.** With headphones `clean` returns nil, and the raw mic is transcribed. An echo that leads the reference is left alone too.
- **A repeat isn't an echo, so labels go by delay and level, never by text (D-67).** A mic line is left out only if cleaning took at least 10 dB off the mic's loudest fifth and the cleaned loudest fifth is under a ceiling: 15 dB above the room, or 10 dB under this recording's own voice if that's lower. Talk-over also shows a big drop, so only level protects a soft speaker. The note and the sidecar give the times of left-out lines, never their words. Level is a mean of power, so one real word in a long line counts.
- **A broadband echo figure can flatter (D-68).** Room noise is mostly low, so the broadband ceiling on `main-3` is 28 dB, but in the speech band it's 38 dB and the result is 29 dB. Output also falls below the room on some frames, so part of a figure can be room noise removed. Read `part1_speech_band` and the voice figures with any reduction figure. DTLN's 42 dB came with 10 dB off a voice.
- **`words.py`'s repeat score can't see a lost repeat.** With no user voice at all it still scores over 95%, because an echo has the same words as its repeat. `masked_repeats.py` is the real test.
- **Group context is redacted together with the transcript, in one token space (`SummaryPipeline.redactTogether`).** Redacting it separately would reuse `<EMAIL_1>` for two values, and restore would put back the wrong one. `GroupContextBuilder.render` strips every token shape from earlier reports first, and only allow-listed fields go in: never `transcript`, `quote`, `reviewChanges` or notices. Cuts go through `Redactor.safePrefix`, so a cap never splits a value a rule would match into two halves neither rule sees (D-94, D-96).
- **The earlier mark is allowed only when context was sent.** The schema permits `source: "earlier"` only then, and `cleaned()` turns a stray one into a `transcript` item marked unsure, with a reason. A carried-forward fact keeps its mark in the next report's context (D-97, D-98).
- **Do not enable Apple's Voice-Processing I/O on the mic input.** `AVAudioEngine.inputNode.setVoiceProcessingEnabled(true)` was tried (commit `a30025f`) to cancel the speaker→mic echo. It works as an AEC, but the API also switches the system audio HAL into "voice chat" mode — that ducks output (overriding user volume) and puts the mic into an exclusive voice-processing path. Any concurrent VoIP app (Zoom, Meet, Teams) that's also using VPIO is then unable to capture the mic, and its playback gets duck-attenuated. Recording becomes unusable in real meetings. **The fix is implemented:** `EchoRemover` works after the call on our own files, so it never claims the HAL session. Disable with `--no-aec` or Settings → Echo removal.

## Extending the tool

The refactor's milestones are done; new work starts from `dev/PLAN.md` and `dev/NOW.md`. Keep `docs/parity.md` current when either UI changes (`ParityTests` checks the terminal side), and keep the README's commands runnable.

When working on the LLM side, follow `docs/specs/02-llm-providers.md`: the subscription CLIs are the default, and Qianfan and Kimi are gone.

When working on the shell, keep the "one keystroke to record" UX principle. If a feature needs a multi-prompt wizard, put it in the Settings menu.

Settings and the audio-source picker use `Menu.run`, not `Menu.pick`: it stays open and redraws the menu **in place** (clears its block, runs the per-selection handler, re-renders) so changing a setting never prints a fresh stacked copy. Consequence: pure toggles must NOT print confirmations (the `[bracketed]` value already updates on redraw); rely on the menu's own redraw for feedback. In-place redraw only happens on a real TTY — piped stdin falls back to a reprinted numbered list.

The Settings menu is grouped with dimmed `MenuItem.separator(...)` header rows (Capture & transcription / LLM / Audio). Because separators shift row indices, the `Menu.run` handler dispatches on `buildItems()[i].key` (the item's shortcut char), **not** the positional index — so you can reorder rows or add/remove separators without renumbering the `switch`. `Menu.run` only ever calls the handler with the index of an *enabled* row, so separators are never dispatched. Shortcut keys must avoid `j`/`k`/`q`/`b` (reserved by the picker for navigation/back/quit): on a TTY they never reach the handler, though piped tests still pass. Settings' Test CLI connection was `k` and unreachable until M6 moved it to `p`.

<!-- devkit:start -->
## Dev system (devkit) — read this first in every new session

- **Plan:** dev/PLAN.md · **Now:** dev/NOW.md · **Decisions:** dev/DECISIONS.md · **Specs:** docs/specs/ · **Evidence:** dev/evidence/
- **Mode:** 🏢 light production: quick and efficient, with real gates only where listed here. Start with `/next` or "continue"; end with `/next save`.
- **Check command:** `scripts/check.sh` (`--unit`, `--production` by default, `--full`, `--live`); CI runs `scripts/ci.sh <job>`. Done means `--full` passed on the last code change and each Done-when check was seen working.
- **Talk:** short chunks, key point in bold, tables over paragraphs, one-line status updates, at most 4 numbered questions with a recommended answer, reply in the language the user wrote in.

### Rules, because a new session will pick this up cold

| Rule | Because |
|---|---|
| **Build in the main session.** No builder subagents, no worktrees. M3.2 alone uses researcher, developer and reviewer subagents (D-59). | User's rule; keeps the context and the diff in one place. |
| **A fresh Sonnet subagent writes all tests, every time.** The one exception to building in the main session. It reports product bugs and doesn't fix them. | User's rule, D-49. |
| **All E2E tests run locally; CI runs only the short one.** | User's rule, D-49; keeps CI quick. |
| **One branch and one PR per milestone** (`m<n>-<slug>`), closing that milestone's issues. | One PR per milestone is easy to follow. |
| **Hooks gate every commit and push.** Pre-commit: format, lint and secret sweep of the staged text. It doesn't build, so a commit may not compile. Pre-push: identity and leak sweeps of outgoing commits only; unit tests left it at about 400 s (D-76), and CI runs a core subset on the pushed commit while `check.sh` runs them all locally. Never use `--no-verify`. | A failed sweep means a leak was about to happen. |
| **Pick the test level by risk.** `check.sh --production` when capture, the pipeline or file deletion changes; `--full` before a milestone's final push. `--full` saves its commit and result in `dev/tmp/check-full.txt`. | Routine checks take seconds, and the slow ones still run where they count. |
| **Sonnet verifier (`verifier` agent) after every milestone**, before merge. It reads the `--full` record instead of rerunning it, checks the commit matches the last code change with a clean tree, and checks each Done-when. | Independent proof that Done-when checks are true. |
| **Deep review (`deep-reviewer`, Opus) at M3, M4 and M6 at minimum,** and at any milestone with code that can lose recordings, delete files, or has tricky concurrency. A **normal reviewer** (`reviewer`) at any milestone end without one. | Deep review is expensive, so it goes by risk. |
| **Security review (`/security-review`) for changes to credentials, data leaving the machine, subprocesses, workflows or dependencies.** | These are where a mistake leaks or runs something. |
| **Reviews that are needed run before the push,** never after CI. Which ones are needed still goes by the rules above (risk, milestone, what changed); this rule only sets when: on the local commits once `check.sh` has passed, with their findings fixed before the push. The M3 and M6 specs run the security and deep reviews in parallel with each other (D-89). | `check.sh` already proves the code builds and passes; waiting on CI only delays the reviews. User, 2026-11-07. |
| **Fix findings in the same PR. Never open a new PR for them.** Lows don't block. After a fix, re-check only the changed lines. There are two rounds to fix; if the same function fails twice, stop and ask. | Keeps one PR per milestone and stops review loops. |
| **Turn each finding into a test where possible**, and name the finding in the test. | The same bug can't come back. |
| **To merge:** `gh pr checks` is green on the exact commit being merged, and required agents cover all code changes. `main` requires CI, for the admin too, and accepts the PR's 7 results on that same commit. The push to `main` then runs its own clean build, unit tests, and leak and identity checks, and saves the build as the cache. | A clean machine proves what hooks on this Mac can't. |
| **Merge locally:** `git switch main && git merge --ff-only <branch> && git push origin main`. Never use GitHub's merge button or `gh pr merge`. | GitHub can stamp the account email on server-made commits. The push closes the PR as merged. |
| **After a merge, comment on each issue** (what landed, evidence, PR link), close it, update dev/NOW.md. | State lives in files and issues. |
| **Merging and pushing task branches and `main` is pre-approved** after the checks pass. | User: "feel free to commit and merge". |
| **Force-push approval is used up.** The one approved rewrite ran on 2026-11-06; never force-push again without a new yes. Ruleset `protect-main` also blocks it, so an approved force-push needs the ruleset changed first. | User's explicit decision, D-05, D-33. |
| **Never push or merge `feature/coding-interview`.** Push only named refs, never `--all` or `--mirror`. | User's rule; the pre-push hook also blocks it, including a renamed copy (D-62). |
| **Commits use the repo-local noreply author.** No `Co-Authored-By` lines for Claude or any AI. | Email must not leak; user's rule. |
| **Never put email, keys, tokens or real transcripts in code, fixtures, issues, PRs, logs or prompts.** Fixtures are invented; read secrets from the environment and mask output. | Public repo, sensitive sessions. |
| **Mark a test by its class name (D-77).** A new test over about 3 s goes in a `…SlowTests` class, which CI skips and `check.sh` runs; keep a fast core test of the same behaviour in a normal class. A test that can't share the machine goes in `…SerialTests`. A test runs in parallel safely only with its own temp folder, no fixed path and no real config. | CI stays light, the local suite runs on 4 workers, and no list goes stale. |
| **Tests never use a real model, network or 30-minute audio by default.** Fake CLIs on `PATH`, injected clocks and chunk lengths, and 5–30 second `say` fixtures. `--live` is opt-in. | Fast tests that don't spend subscription usage. |
| **In scripts, capture output before matching it.** `cmd \| grep -q x` under `pipefail` can read a match as no match: `grep` exits at the first hit and `cmd` gets SIGPIPE. | It made a self-test fail, and another flaky without showing (M3.1). |
| **Say when unsure,** in code comments, reports and LLM prompts alike. | User's rule for the product and for us. |
| **After each compaction, re-read the files before anything else:** this file, `dev/NOW.md`, `dev/PLAN.md`, the end of `dev/DECISIONS.md`, the current spec and latest report, `git status` and `git log`. Where a summary disagrees, the files and git win. | User's rule; a summary is a recollection, the files are the facts. |
| **Close every milestone with a report and rules on disk, then start the next one, in a new session, without waiting.** Steps below. | User's rule; only what's in files survives a session. |

### Closing a milestone, then starting the next
Order: M1 → M2 → M2.1 → M3 → M3.1 → M3.2 → M4 → M5 → M5.1 → M5.2 → M6 → M7 → M8 → M9 → M10 → M12.

1. **Save, on the milestone branch, once the verifier (and deep review, where required) has passed:**
   - `dev/evidence/<date>-m<n>-report.md`: what landed, each Done-when with its evidence, every verifier and review finding with the test it became, surprises, what's still unsure, and what the next milestone needs to know.
   - New rules go in this file, decisions in `dev/DECISIONS.md`, status in `dev/PLAN.md`, and the next milestone's exact first step in `dev/NOW.md`. Use the `lesson` skill where something hurt.
   - Reports are public: invented data only, and the sweeps apply.
2. **Commit, merge and close the issues,** using the rules above.
3. **Check nothing lives only in the conversation:** `git status` is clean, `main` matches `origin/main`, and `dev/NOW.md` names the next step.
4. **Start the next milestone in a new session (user, 2026-11-07, from M4 on).** Hand it off with `dev/NOW.md` naming the first step, so the new session starts cold from the files. Don't try to compact on purpose; the app may still compact on its own when context runs long, which is why step 1 comes first.

**Starting automatically never skips a gate.** Stop and ask at a 👤 check, a decision only the user can make, or a failure you can't fix. A milestone with an open 👤 check isn't closed, and the next one doesn't start. Only one session builds at a time.

Long commands run in the background with a time limit and a log in `dev/tmp/`; macOS has no `timeout`, so use the Bash tool's timeout or `perl -e 'alarm shift; exec @ARGV'`.
<!-- devkit:end -->
