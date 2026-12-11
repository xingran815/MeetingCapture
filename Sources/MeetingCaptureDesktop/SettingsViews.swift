import AVFoundation
import MeetingCaptureCore
import SwiftUI

/// Settings (⌘,). The terminal has every one of these, plus finer ones (spec 05's table).
struct SettingsView: View {
    @Environment(\.theme) private var theme
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Look", systemImage: "terminal") { LookSettings() }
            Tab("Recording", systemImage: "mic") { RecordingSettings() }
            Tab("Summaries", systemImage: "doc.text") { SummarySettings() }
            Tab("Terminal", systemImage: "apple.terminal") { TerminalSettings() }
        }
        .scrollContentBackground(.hidden)
        .background(theme.ground)
        .frame(width: 580, height: 440)
    }
}

/// M7: the theme and the menu bar extra. Desktop only, so they live in the app's
/// defaults, not the shared config the terminal reads.
private struct LookSettings: View {
    @Environment(\.theme) private var theme
    @AppStorage(ThemeChoice.storageKey) private var themeChoice = ThemeChoice.system.rawValue
    @AppStorage(MenuBarPreference.key) private var showsMenuBarExtra = true
    @AppStorage(MenuBarPreference.showsTextKey) private var showsMenuBarText = false

    var body: some View {
        Form {
            Picker("Theme", selection: $themeChoice) {
                ForEach(ThemeChoice.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.radioGroup)
            Text("Phosphor is green on black, Paper is ink on cream. Following the Mac picks one by its appearance.")
                .font(.mono(11.5)).foregroundStyle(theme.dim)
            Toggle("Show MeetingCapture in the menu bar", isOn: $showsMenuBarExtra)
            Text(
                "Its icon shows whether the app is recording, and it can start, pause and stop. Closing the window never stops a recording."
            )
            .font(.mono(11.5)).foregroundStyle(theme.dim)
            Toggle("Show the time beside the icon", isOn: $showsMenuBarText)
                .disabled(!showsMenuBarExtra)
            Text(
                "Off by default: on a Mac with a notch, a wider icon can be hidden by macOS while recording. The menu always shows the time."
            )
            .font(.mono(11.5)).foregroundStyle(theme.dim)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    private let retention = [7, 14, 30, 90, 365, 0]

    var body: some View {
        @Bindable var model = model
        Form {
            LabeledContent("Save recordings in") {
                HStack {
                    Text(model.settings.outputDirectory).lineLimit(1).truncationMode(.middle).foregroundStyle(
                        .secondary)
                    Button("Choose…") { chooseFolder() }
                }
            }
            Picker("Keep audio for", selection: $model.settings.audioRetentionDays) {
                ForEach(retentionChoices, id: \.self) { days in
                    Text(days == 0 ? "Forever" : "\(days) days").tag(days)
                }
            }
            Text("Transcripts and reports are always kept.").font(.mono(11.5)).foregroundStyle(.secondary)
            Picker("Speech model", selection: $model.settings.whisperModel) {
                ForEach(modelChoices, id: \.id) { m in
                    Text(
                        "\(m.title), about \(m.approxMB >= 1000 ? String(format: "%.1f GB", Double(m.approxMB) / 1000) : "\(m.approxMB) MB")"
                    ).tag(m.id)
                }
            }
            Picker("Speech language", selection: $model.settings.whisperLanguage) {
                Text("Detect it").tag(String?.none)
                ForEach(languageChoices(with: model.settings.whisperLanguage)) {
                    Text($0.title()).tag(String?.some($0.code))
                }
            }
            .disabled(!model.canChooseLanguage)
            .onChange(of: model.settings.whisperLanguage) { _, main in
                // The second picker doesn't offer the main language, so it can't keep it either.
                if main == model.settings.whisperSecondLanguage { model.settings.whisperSecondLanguage = nil }
            }
            if let main = model.settings.whisperLanguage {
                Picker("Also spoken", selection: $model.settings.whisperSecondLanguage) {
                    Text("Nothing else").tag(String?.none)
                    ForEach(languageChoices(with: model.settings.whisperSecondLanguage)) {
                        if $0.code != main { Text($0.title()).tag(String?.some($0.code)) }
                    }
                }
                .disabled(!model.canChooseLanguage)
            }
            Text(
                "Detecting can go wrong when a call mixes languages. Choose both and each phrase is written "
                    + "in the one it's in, which takes \(SpeechPin.twoLanguageTime)."
            )
            .font(.mono(11.5)).foregroundStyle(.secondary)
            if !ModelStore.hasWhisperModel(model.settings.whisperModel) {
                Text("This model isn't downloaded yet; it downloads before the next transcript.")
                    .font(.mono(11.5)).foregroundStyle(theme.amber)
            }
            if let error = model.settingsError { Text("! " + error).foregroundStyle(theme.rec) }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onChange(of: model.settings) { _, _ in model.saveSettings() }
    }

    /// The listed days, plus whatever the terminal saved if it's another value.
    private var retentionChoices: [Int] {
        retention.contains(model.settings.audioRetentionDays)
            ? retention : retention + [model.settings.audioRetentionDays]
    }

    private var modelChoices: [WhisperModelChoice] {
        let id = model.settings.whisperModel
        return WhisperModelCatalog.choice(for: id) == nil
            ? WhisperModelCatalog.models + [WhisperModelChoice(id: id, title: id, blurb: "custom", approxMB: 0)]
            : WhisperModelCatalog.models
    }

    /// The common ones, plus whatever the terminal saved if it's another.
    private func languageChoices(with saved: String?) -> [SpeechLanguageChoice] {
        let common = SpeechLanguageChoice.common
        guard let code = saved, !common.contains(where: { $0.code == code }) else {
            return common
        }
        return common + [SpeechLanguageChoice(code: code)]
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = model.settings.resolvedOutputDirectory
        if panel.runModal() == .OK, let url = panel.url {
            let home = NSHomeDirectory()
            model.settings.outputDirectory =
                url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
        }
    }
}

/// Transcribe again in one or two languages chosen for that run only (M10).
struct TranscribeInMenu: View {
    let run: (SpeechPin) -> Void

    var body: some View {
        Menu("Transcribe Again In") {
            ForEach(SpeechLanguageChoice.common) { main in
                Menu(main.title()) {
                    Button("Only \(main.title())") { run(SpeechPin(main.code)) }
                    Divider()
                    ForEach(SpeechLanguageChoice.common.filter { $0 != main }) { second in
                        Button("\(main.title()) and \(second.title())") {
                            run(SpeechPin(main.code, second: second.code))
                        }
                    }
                }
            }
        }
    }
}

private struct RecordingSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Audio source", selection: $model.settings.captureAllAudio) {
                Text("Meeting apps, detected automatically").tag(false)
                Text("All system audio").tag(true)
            }
            .pickerStyle(.radioGroup)
            Section("Meeting apps") {
                ForEach(MeetingAppChoice.all) { app in
                    Toggle(
                        app.label,
                        isOn: Binding(
                            get: { model.settings.enabledMeetingAppIDs.contains(app.id) },
                            set: { on in
                                if on {
                                    model.settings.enabledMeetingAppIDs.append(app.id)
                                } else {
                                    model.settings.enabledMeetingAppIDs.removeAll { $0 == app.id }
                                }
                            }))
                }
            }
            .disabled(model.settings.captureAllAudio)
            Toggle("Record my microphone", isOn: $model.settings.micEnabled)
            MeetingPromptSettings()
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onChange(of: model.settings) { _, _ in model.saveSettings() }
    }
}

private struct SummarySettings: View {
    @Environment(AppModel.self) private var model
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Write reports with", selection: $model.settings.primaryCLI) {
                ForEach(SummaryService.cliChoices, id: \.id) { Text($0.label).tag($0.id) }
            }
            .pickerStyle(.segmented)
            Text("Uses your subscription through its command-line tool. If it's full, the other one takes over.")
                .font(.mono(11.5)).foregroundStyle(.secondary)
            LabeledContent("Used today") {
                let usage = SummaryService.usageToday(cli: model.settings.primaryCLI)
                VStack(alignment: .trailing, spacing: 4) {
                    ProgressView(value: Double(min(usage.count, usage.cap)), total: Double(max(usage.cap, 1)))
                        .frame(width: 180)
                    Text("\(usage.count) of \(usage.cap) calls").font(.mono(11.5)).foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            LabeledContent("Connection") {
                HStack {
                    if testing { ProgressView().controlSize(.small) }
                    Text(testResult ?? "Not tested yet").foregroundStyle(.secondary).lineLimit(2)
                    Button("Test") { test() }.disabled(testing)
                }
            }
            Toggle("Hide names, emails and numbers before sending", isOn: $model.settings.redactionEnabled)
            Text("They're replaced with tokens like <EMAIL_1> and put back on this Mac.").font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onChange(of: model.settings) { _, _ in model.saveSettings() }
        .onChange(of: model.settings.primaryCLI) { _, _ in testResult = nil }
    }

    private func test() {
        testing = true
        let cli = model.settings.primaryCLI
        Task {
            let problem = await SummaryService.connectionProblem(cli: cli)
            testResult = problem ?? "Ready, on your subscription."
            testing = false
        }
    }
}

private struct TerminalSettings: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("More settings live in the terminal").font(.headline)
            Text("The terminal can do everything this app does, plus finer control. Run this, then choose Settings:")
                .foregroundStyle(.secondary)
            HStack {
                Text("meetingcapture").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("meetingcapture", forType: .string)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
            VStack(alignment: .leading, spacing: 4) {
                Text("• Models per step, and reasoning depth")
                Text("• API profiles (DeepSeek, OpenAI, Anthropic, Ollama, custom)")
                Text("• Force a report type, pin the language")
                Text("• Echo removal, recording part length, daily call cap")
            }
            .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(20)
    }
}

/// First run: the two models, then the two permissions, each explained before macOS asks.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var step = 1
    @State private var whisper = 0.0
    @State private var speaker = 0.0
    @State private var downloading = false
    @State private var failure: String?
    @State private var task: Task<Void, Never>?
    @State private var asked = false

    private var modelsReady: Bool {
        ModelStore.hasWhisperModel(model.settings.whisperModel) && ModelStore.hasSpeakerModel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                BrandMark().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(step == 1 ? "Get the speech models" : "Let it hear the call").font(.mono(24, .heavy))
                    Text("step \(step)/2 · audio and transcripts stay on this Mac").font(.mono(12.5))
                        .foregroundStyle(.secondary)
                }
            }
            if step == 1 { models } else { permissions }
        }
        .padding(40)
        .frame(maxWidth: 640, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if modelsReady { step = 2 } }
    }

    private var choice: WhisperModelChoice? { WhisperModelCatalog.choice(for: model.settings.whisperModel) }

    @ViewBuilder private var models: some View {
        Text(
            "MeetingCapture turns speech into text on this Mac. It needs two models first. They're downloaded once, not bundled with the app."
        )
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                ModelRow(
                    title: "Speech model", subtitle: choice?.title ?? model.settings.whisperModel,
                    sizeMB: choice?.approxMB,
                    fraction: ModelStore.hasWhisperModel(model.settings.whisperModel) ? 1 : whisper)
                Divider()
                ModelRow(
                    title: "Speaker model", subtitle: "tells voices apart on the call's side",
                    sizeMB: ModelStore.speakerModelApproxMB, fraction: ModelStore.hasSpeakerModel ? 1 : speaker)
            }
            .padding(8)
        }
        if let failure { Text(failure).foregroundStyle(.red) }
        Text(
            downloading
                ? "If you quit, the download picks up where it stopped next time."
                : "Sizes are about; the download says how far it is as it goes."
        )
        .font(.mono(11.5)).foregroundStyle(.secondary)
        Spacer()
        HStack {
            if downloading {
                Button("Cancel") { task?.cancel() }
            }
            Spacer()
            if modelsReady {
                Button("Continue") { step = 2 }.buttonStyle(.terminal(.go)).keyboardShortcut(.defaultAction)
            } else {
                Button(downloading ? "Downloading…" : (whisper > 0 ? "Resume Download" : "Download")) { download() }
                    .buttonStyle(.terminal(.go)).keyboardShortcut(.defaultAction).disabled(downloading)
            }
        }
    }

    @ViewBuilder private var permissions: some View {
        Text("macOS asks you about two permissions. Here is why, before it asks.").foregroundStyle(.secondary)
        GroupBox {
            VStack(spacing: 12) {
                PermissionRow(
                    icon: "mic", title: "Microphone", detail: "To record your side of the call",
                    allowed: model.micStatus == .authorized,
                    action: model.micStatus == .notDetermined
                        ? ("Allow…", { model.requestMicrophone() })
                        : ("Open System Settings", { openPane("Privacy_Microphone") }))
                Divider()
                PermissionRow(
                    icon: "rectangle.on.rectangle", title: "Screen & System Audio Recording",
                    detail: "To hear the call's audio. Nothing on screen is recorded.",
                    allowed: model.screenAllowed,
                    action: (
                        asked ? "Check Again" : "Allow…",
                        {
                            if asked {
                                model.refreshPermissions()
                            } else {
                                asked = true
                                model.requestScreenRecording()
                            }
                        }
                    ))
            }
            .padding(8)
        }
        Text(
            asked && !model.screenAllowed
                ? "Turn on MeetingCapture in Privacy & Security › Screen & System Audio Recording, then press Check Again. macOS may ask you to reopen the app."
                : "You can change both later in System Settings › Privacy & Security."
        )
        .font(.mono(11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Spacer()
        HStack {
            Button("Back") { step = 1 }
            Spacer()
            Button("Later") { model.needsSetup = false }
            Button("Start Using MeetingCapture") { model.needsSetup = false }
                .buttonStyle(.terminal(.go)).keyboardShortcut(.defaultAction)
                .disabled(!(model.micStatus == .authorized && model.screenAllowed))
        }
    }

    private func openPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func download() {
        failure = nil
        downloading = true
        let id = model.settings.whisperModel
        task = Task {
            do {
                if !ModelStore.hasWhisperModel(id) {
                    try await ModelStore.downloadWhisper(id) { f in Task { @MainActor in whisper = f } }
                }
                if !ModelStore.hasSpeakerModel {
                    try await ModelStore.downloadSpeakerModel { f in Task { @MainActor in speaker = f } }
                }
                downloading = false
                if modelsReady { step = 2 }
            } catch is CancellationError {
                downloading = false
                failure = "Cancelled. What was downloaded is kept, so starting again is quick."
            } catch {
                downloading = false
                failure =
                    Task.isCancelled
                    ? "Cancelled. What was downloaded is kept, so starting again is quick."
                    : "The download stopped: \(error.localizedDescription)"
            }
        }
    }

    private struct ModelRow: View {
        let title: String
        let subtitle: String
        let sizeMB: Int?
        let fraction: Double

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).fontWeight(.semibold)
                    Text(subtitle).foregroundStyle(.secondary)
                    Spacer()
                    Text(status).foregroundStyle(.secondary).monospacedDigit()
                }
                ProgressView(value: fraction)
            }
        }

        private var status: String {
            if fraction >= 1 { return "Ready" }
            guard let sizeMB, sizeMB > 0 else { return "\(Int(fraction * 100))%" }
            return fraction > 0 ? "\(Int(fraction * 100))% of about \(sizeMB) MB" : "about \(sizeMB) MB"
        }
    }

    private struct PermissionRow: View {
        let icon: String
        let title: String
        let detail: String
        let allowed: Bool
        let action: (String, () -> Void)

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 28)
                VStack(alignment: .leading) {
                    Text(title).fontWeight(.semibold)
                    Text(detail).font(.mono(11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                if allowed {
                    Text("✓ allowed").fontWeight(.bold).foregroundStyle(.tint)
                } else {
                    Button(action.0, action: action.1)
                }
            }
        }
    }
}

/// M9 (D-108): "Transcribe this meeting?". Desktop-only, so in the app's defaults.
private struct MeetingPromptSettings: View {
    @Environment(\.theme) private var theme
    @AppStorage(MeetingPromptPreference.askKey) private var asks = true
    @AppStorage(MeetingPromptPreference.skippedAppsKey) private var skipped = ""
    @AppStorage(MeetingPromptPreference.timeoutKey) private var timeout = 20
    @AppStorage(MeetingPromptPreference.stopAtCallEndKey) private var stopsAtEnd = true

    var body: some View {
        Section("When a meeting starts") {
            Toggle("Ask whether to record", isOn: $asks)
            ForEach(MeetingAppChoice.all) { app in
                Toggle(
                    "Ask for " + app.label,
                    isOn: Binding(
                        get: { !skippedSet.contains(app.id) },
                        set: { on in
                            var s = skippedSet
                            if on { s.remove(app.id) } else { s.insert(app.id) }
                            skipped = s.sorted().joined(separator: ",")
                        })
                )
                .disabled(!asks)
            }
            Picker("Close the question after", selection: $timeout) {
                ForEach(MeetingPromptPreference.timeouts, id: \.self) { Text("\($0) s").tag($0) }
            }
            .disabled(!asks)
            Toggle("When the call ends, ask, then stop after 30 s", isOn: $stopsAtEnd)
            Text(
                "Nothing is recorded until you press Record (or ⌃⌥R while the question shows). For Chrome and Safari, macOS asks once whether MeetingCapture may read the tabs' addresses: only the site's name is compared, and nothing is kept. Without it, the question says only that the browser is using the microphone."
            )
            .font(.mono(11.5)).foregroundStyle(theme.dim)
        }
    }

    private var skippedSet: Set<String> { Set(skipped.split(separator: ",").map(String.init)) }
}
