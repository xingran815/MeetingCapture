import AppKit
import XCTest

@testable import MeetingCaptureCore
@testable import MeetingCaptureDesktop

/// A session with no capture. Its stop goes through a real `RecordingStopper`, like
/// `AudioCapture`'s, so an early stop is held until `goLive()`.
@MainActor
final class FakeSession: RecordingSession {
    let base = URL(fileURLWithPath: "/tmp/mc-fake/20261114_090000")
    var isLive = false
    var elapsedSeconds = 65.0
    var isPaused = false
    var levels: (mic: Float, system: Float) = (0, 0)
    var sourceLabel = "Fake call"
    private(set) var startCalls = 0
    private(set) var pauseCalls = 0
    private(set) var stopCalls = 0
    private(set) var abortCalls = 0
    private(set) var discardCalls: [[URL]] = []
    var discardError: Error?
    /// When set, start() throws this once ended (a capture that failed after an abort).
    var failStart: Error?
    private(set) var endedCount = 0
    private let stopper = RecordingStopper()
    private var continuation: CheckedContinuation<[URL], Error>?
    /// When true, stop() ignores the stopper (a session with no hold), for the plain command tests.
    var armImmediately = false

    func start() async throws -> [URL] {
        startCalls += 1
        if armImmediately { goLive() }
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func goLive() {
        isLive = true
        if stopper.arm() { end() }
    }

    func togglePause() -> Bool {
        pauseCalls += 1
        isPaused.toggle()
        return isPaused
    }

    func stop() {
        stopCalls += 1
        if stopper.claimStop() { end() }
    }

    func abort() {
        abortCalls += 1
        if stopper.claimStop() { end() }
    }

    func discard(parts: [URL]) throws -> [URL] {
        discardCalls.append(parts)
        if let discardError { throw discardError }
        return parts
    }

    private func end() {
        endedCount += 1
        if let failStart {
            continuation?.resume(throwing: failStart)
        } else {
            continuation?.resume(returning: [base.appendingPathExtension("wav")])
        }
        continuation = nil
    }
}

@MainActor
class AppModelTestCase: XCTestCase {
    private var temp: URL!
    private var saved: [String: String?] = [:]
    var model: AppModel!
    var session: FakeSession!
    var finished: [(parts: [URL], base: URL)] = []

    override func setUp() async throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("mc-desktop-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let keys = [
            "MEETINGCAPTURE_E2E", "MEETINGCAPTURE_HOME", "MEETINGCAPTURE_DEMO", "MEETINGCAPTURE_SNAPSHOT",
            "MEETINGCAPTURE_MENUBAR_SNAPSHOT", "MEETINGCAPTURE_THEME",
        ]
        for k in keys { saved[k] = getenv(k).map { String(cString: $0) } }
        setenv("MEETINGCAPTURE_E2E", "1", 1)
        setenv("MEETINGCAPTURE_HOME", temp.path, 1)
        for k in ["MEETINGCAPTURE_DEMO", "MEETINGCAPTURE_SNAPSHOT", "MEETINGCAPTURE_MENUBAR_SNAPSHOT"] {
            unsetenv(k)
        }
        model = AppModel()
        model.needsSetup = false
        session = FakeSession()
        model.makeSession = { [unowned self] in self.session }
        model.afterRecording = { [unowned self] parts, base in self.finished.append((parts, base)) }
    }

    override func tearDown() async throws {
        model.stopRecording()
        for (k, v) in saved { if let v { setenv(k, v, 1) } else { unsetenv(k) } }
        try? FileManager.default.removeItem(at: temp)
        model = nil
    }

    /// Runs the main run loop until the condition holds (the model's meter timer and Task need it).
    func wait(_ what: String, timeout: TimeInterval = 3, until condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    func settle(_ seconds: TimeInterval = 0.3) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    func menuAction(_ command: RecordingCommand) -> MenuBarItem? {
        MenuBarItem.items(for: model).first { $0.action == .command(command) }
    }

    func demoJob(running: Int) -> AppModel.Job {
        let stages: [ProcessingStage] = [.removingEcho, .transcribing, .labellingSpeakers, .writingReport]
        var steps = stages.map { AppModel.StepState(stage: $0) }
        for i in 0..<running { steps[i].status = .done }
        steps[running].status = .running
        return AppModel.Job(
            kind: .newRecording, base: URL(fileURLWithPath: "/tmp/mc-fake/job"), title: "Invented", steps: steps)
    }
}

final class AppModelCommandTests: AppModelTestCase {
    func testCanPerformWhenIdle() {
        XCTAssertTrue(model.canPerform(.start))
        XCTAssertFalse(model.canPerform(.pauseResume))
        XCTAssertFalse(model.canPerform(.stop))
        model.needsSetup = true
        XCTAssertFalse(model.canPerform(.start), "setup first")
    }

    func testCommandsDriveTheSession() {
        session.armImmediately = true
        let start = menuAction(.start)
        XCTAssertEqual(start?.action, .command(.start))
        XCTAssertEqual(start?.enabled, true)
        model.perform(.start)
        XCTAssertEqual(model.phase, .starting)
        XCTAssertFalse(model.canPerform(.start))
        XCTAssertFalse(model.canPerform(.pauseResume), "no pause before capture is live")
        XCTAssertTrue(model.canPerform(.stop))
        wait("recording phase") { self.model.phase == .recording }
        XCTAssertEqual(session.startCalls, 1)
        XCTAssertTrue(model.canPerform(.pauseResume))

        let pause = menuAction(.pauseResume)
        XCTAssertEqual(pause?.title, "Pause")
        model.perform(.pauseResume)
        XCTAssertEqual(session.pauseCalls, 1)
        XCTAssertTrue(model.paused)
        XCTAssertEqual(menuAction(.pauseResume)?.title, "Resume")
        if case .paused = model.activity {} else { XCTFail("activity \(model.activity)") }

        model.perform(.pauseResume)
        XCTAssertFalse(model.paused)

        XCTAssertEqual(menuAction(.stop)?.enabled, true)
        model.perform(.stop)
        wait("idle after stop") { self.model.phase == .idle }
        XCTAssertEqual(session.stopCalls, 1)
        XCTAssertEqual(finished.count, 1)
        XCTAssertEqual(menuAction(.start)?.enabled, true)
    }

    func testActivityDerivation() {
        XCTAssertEqual(model.activity, .idle)
        model.showDemoJob(demoJob(running: 1))
        XCTAssertEqual(model.activity, .processing(step: 2, of: 4, name: ProcessingStage.transcribing.title))
        var done = demoJob(running: 1)
        done.finished = true
        model.showDemoJob(done)
        XCTAssertEqual(model.activity, .idle)
    }

    func testRecordingWinsOverRunningJob() {
        session.armImmediately = true
        model.showDemoJob(demoJob(running: 0))
        if case .processing = model.activity {} else { XCTFail("expected processing") }
        model.perform(.start)
        XCTAssertEqual(model.activity, .starting)
        wait("recording") { self.model.phase == .recording }
        if case .recording = model.activity {} else { XCTFail("recording must win, got \(model.activity)") }
        model.perform(.stop)
        wait("idle") { self.model.phase == .idle }
        if case .processing = model.activity {} else { XCTFail("job goes on underneath") }
    }

    func testSecondStartIsIgnored() {
        session.armImmediately = true
        model.perform(.start)
        model.perform(.start)
        wait("recording") { self.model.phase == .recording }
        XCTAssertEqual(session.startCalls, 1)
    }

    func testQuitWarningWhileRecording() {
        XCTAssertNil(model.quitWarning)
        session.armImmediately = true
        model.perform(.start)
        XCTAssertNotNil(model.quitWarning)
        wait("recording") { self.model.phase == .recording }
        XCTAssertNotNil(model.quitWarning)
        model.showDemoJob(demoJob(running: 0))
        XCTAssertNotNil(model.quitWarning)
    }

    func testLastReportRowFollowsLibrary() {
        XCTAssertNil(model.lastReport)
        XCTAssertFalse(MenuBarItem.items(for: model).contains { $0.action == .openLastReport })
    }
}

/// The spec's Done-when: an early Stop from the menu waits for capture to be live.
final class MenuStopHeldUntilLiveTests: AppModelTestCase {
    func testEarlyStopFromMenuIsHeldUntilCaptureIsLive() {
        model.perform(menuAction(.start).map { _ in .start }!)
        XCTAssertEqual(model.phase, .starting)
        wait("start() to be called") { self.session.startCalls == 1 }

        // The Stop item is offered while starting and reaches the session.
        let stop = menuAction(.stop)
        XCTAssertEqual(stop?.enabled, true)
        model.perform(.stop)
        XCTAssertEqual(session.stopCalls, 1)
        settle(0.4)  // past several meter ticks
        XCTAssertEqual(session.endedCount, 0, "stop must wait for the capture to be live")
        XCTAssertTrue(finished.isEmpty)
        XCTAssertEqual(model.phase, .starting)

        // A second early stop must not end it either.
        model.perform(.stop)
        settle(0.2)
        XCTAssertEqual(session.endedCount, 0)

        session.goLive()
        wait("recording to end") { self.model.phase == .idle }
        XCTAssertEqual(session.endedCount, 1)
        XCTAssertEqual(finished.count, 1)
        XCTAssertEqual(finished.first?.base, session.base)

        // Stops after the end do nothing more.
        model.perform(.stop)
        settle(0.2)
        XCTAssertEqual(session.endedCount, 1)
        XCTAssertEqual(finished.count, 1)
    }

    func testPhaseBecomesRecordingOnlyOnceLive() {
        model.perform(.start)
        wait("start() to be called") { self.session.startCalls == 1 }
        settle(0.35)
        XCTAssertEqual(model.phase, .starting, "not live yet")
        XCTAssertFalse(model.canPerform(.pauseResume))
        session.goLive()
        wait("recording phase") { self.model.phase == .recording }
        XCTAssertEqual(model.elapsed, 65, accuracy: 0.01)
        XCTAssertEqual(model.sourceLabel, "Fake call")
        model.perform(.stop)
        wait("idle") { self.model.phase == .idle }
        XCTAssertEqual(session.endedCount, 1)
    }

    func testStopAfterLiveEndsOnceEvenWhenPressedTwice() {
        model.perform(.start)
        wait("start() to be called") { self.session.startCalls == 1 }
        session.goLive()
        wait("recording phase") { self.model.phase == .recording }
        model.perform(.stop)
        model.perform(.stop)
        wait("idle") { self.model.phase == .idle }
        XCTAssertEqual(session.endedCount, 1)
        XCTAssertEqual(finished.count, 1)
    }
}

final class WindowAndDemoTests: XCTestCase {
    @MainActor
    func testClosingTheLastWindowDoesNotQuit() {
        XCTAssertFalse(AppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    @MainActor
    func testDemoStateDoesNothingWithoutE2E() {
        let keys = ["MEETINGCAPTURE_E2E", "MEETINGCAPTURE_DEMO"]
        let saved = keys.map { k in getenv(k).map { String(cString: $0) } }
        defer { for (k, v) in zip(keys, saved) { if let v { setenv(k, v, 1) } else { unsetenv(k) } } }
        unsetenv("MEETINGCAPTURE_E2E")
        setenv("MEETINGCAPTURE_DEMO", "recording", 1)
        XCTAssertNil(DemoState.requested)
        setenv("MEETINGCAPTURE_E2E", "1", 1)
        XCTAssertEqual(DemoState.requested, "recording")
        unsetenv("MEETINGCAPTURE_DEMO")
        XCTAssertNil(DemoState.requested)
    }
}

/// Abort (x+Enter, Abort… in the menus): confirm, stop, move to the Trash, no report.
final class AbortTests: AppModelTestCase {
    private func startLive() {
        session.armImmediately = true
        model.perform(.start)
        wait("recording") { self.model.phase == .recording }
    }

    func testCanAbortOnlyWhileARecordingIsOn() {
        XCTAssertFalse(model.canPerform(.abort))
        startLive()
        XCTAssertTrue(model.canPerform(.abort))
        model.confirmAbort = { true }
        model.perform(.abort)
        XCTAssertFalse(model.canPerform(.abort), "already aborting")
        wait("idle") { self.model.phase == .idle }
        XCTAssertFalse(model.canPerform(.abort))
    }

    func testDeclinedConfirmationDoesNothing() {
        startLive()
        var asked = 0
        model.confirmAbort = {
            asked += 1
            return false
        }
        model.perform(.abort)
        settle(0.2)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(session.abortCalls, 0)
        XCTAssertEqual(model.phase, .recording)
        XCTAssertTrue(model.canPerform(.abort))
        model.perform(.stop)
        wait("idle") { self.model.phase == .idle }
    }

    func testConfirmedAbortDiscardsPartsAndSkipsProcessing() {
        startLive()
        model.confirmAbort = { true }
        model.perform(.abort)
        wait("idle after abort") { self.model.phase == .idle }
        XCTAssertEqual(session.abortCalls, 1)
        XCTAssertEqual(session.discardCalls, [[session.base.appendingPathExtension("wav")]])
        XCTAssertTrue(finished.isEmpty, "an aborted recording is never processed")
        XCTAssertNil(model.currentSession)
        XCTAssertNil(model.recordError)
        XCTAssertFalse(model.paused)
        XCTAssertTrue(model.canPerform(.start))
    }

    func testAbortBeforeLiveIsHeldThenDiscarded() {
        model.confirmAbort = { true }
        model.perform(.start)
        wait("start called") { self.session.startCalls == 1 }
        model.perform(.abort)
        settle(0.3)
        XCTAssertEqual(session.abortCalls, 1)
        XCTAssertEqual(session.endedCount, 0)
        session.goLive()
        wait("idle") { self.model.phase == .idle }
        XCTAssertEqual(session.discardCalls.count, 1)
        XCTAssertTrue(finished.isEmpty)
    }

    func testStartThrowingAfterAbortDiscardsNothingListed() {
        startLive()
        session.failStart = NSError(domain: "capture", code: 7)
        model.confirmAbort = { true }
        model.perform(.abort)
        wait("idle") { self.model.phase == .idle }
        XCTAssertEqual(session.discardCalls, [[]])
        XCTAssertTrue(finished.isEmpty)
        XCTAssertNil(model.recordError, "the user asked for this; no capture error is shown")
    }

    func testFailingDiscardSetsRecordError() {
        startLive()
        session.discardError = NSError(domain: "trash", code: 1)
        model.confirmAbort = { true }
        model.perform(.abort)
        wait("idle") { self.model.phase == .idle }
        XCTAssertNotNil(model.recordError)
        XCTAssertTrue(model.recordError?.contains("Trash") == true)
        XCTAssertTrue(finished.isEmpty)
    }

    func testMenuBarOffersAbortAfterStopOnlyWhileRecording() {
        XCTAssertNil(menuAction(.abort))
        startLive()
        let titles = MenuBarItem.items(for: model).compactMap { item -> String? in
            if case .command = item.action { return item.title } else { return nil }
        }
        XCTAssertEqual(titles, ["Pause", "Stop", "Abort…"])
        XCTAssertEqual(menuAction(.abort)?.keys, "⌥⌘.")
        XCTAssertEqual(menuAction(.abort)?.enabled, true)
        model.perform(.stop)
        wait("idle") { self.model.phase == .idle }
    }
}

/// The recording page stays reachable while the user reads a report.
final class RecordingPageTests: AppModelTestCase {
    func testShowsRecordingFollowsSelectionAndJob() {
        XCTAssertFalse(model.showsRecording, "idle")
        session.armImmediately = true
        model.perform(.start)
        wait("recording") { self.model.phase == .recording }
        XCTAssertTrue(model.showsRecording)

        model.selection = "/tmp/mc-fake/some-report"
        XCTAssertFalse(model.showsRecording)
        settle(0.1)
        XCTAssertEqual(model.phase, .recording)
        XCTAssertEqual(session.stopCalls, 0, "reading a report must not stop the recording")
        XCTAssertEqual(session.endedCount, 0)

        model.showRecordingPage()
        XCTAssertNil(model.selection)
        XCTAssertTrue(model.showsRecording)

        model.showsJob = true
        XCTAssertFalse(model.showsRecording)
        model.showRecordingPage()
        XCTAssertFalse(model.showsJob)
        XCTAssertTrue(model.showsRecording)

        model.perform(.stop)
        wait("idle") { self.model.phase == .idle }
        XCTAssertFalse(model.showsRecording)
    }
}

/// Findings from the M7 reviews and deep review.
final class DesktopReviewFindingTests: AppModelTestCase {
    private func startLive() {
        session.armImmediately = true
        model.perform(.start)
        wait("recording") { self.model.phase == .recording }
    }

    private func entry(_ name: String) -> LibraryEntry {
        LibraryEntry(
            base: URL(fileURLWithPath: "/tmp/mc-fake/\(name)"), createdAt: Date(), topic: nil, scenarioTitle: nil,
            durationSeconds: nil, hasTranscript: false, hasReport: false, isUnfinished: false, audioFiles: [])
    }

    func testReviewPerformIsGuardedByCanPerform() {
        // Idle: stop and pause reach nothing.
        model.perform(.stop)
        model.perform(.pauseResume)
        model.perform(.abort)
        XCTAssertEqual(session.stopCalls + session.pauseCalls + session.abortCalls, 0)
        // Setup first: start is refused.
        model.needsSetup = true
        model.perform(.start)
        XCTAssertEqual(session.startCalls, 0)
        XCTAssertEqual(model.phase, .idle)
        model.needsSetup = false
        // Before capture is live pause is refused.
        model.perform(.start)
        wait("start called") { self.session.startCalls == 1 }
        model.perform(.pauseResume)
        XCTAssertEqual(session.pauseCalls, 0)
        session.goLive()
        wait("recording") { self.model.phase == .recording }
        // Already aborting: a second abort does nothing.
        model.confirmAbort = { true }
        model.perform(.abort)
        model.perform(.abort)
        XCTAssertEqual(session.abortCalls, 1)
        wait("idle") { self.model.phase == .idle }
    }

    func testDeepReviewAbortConfirmedAfterRecordingAlreadyEndedSaysSo() {
        startLive()
        var asked = 0
        model.confirmAbort = { [unowned self] in
            asked += 1
            self.session.stop()  // the recording ends while the question is open
            self.wait("idle while the question is open") { self.model.phase == .idle }
            return true
        }
        model.perform(.abort)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(session.abortCalls, 0, "nothing left to abort")
        XCTAssertTrue(session.discardCalls.isEmpty, "never moved to the Trash")
        XCTAssertEqual(finished.count, 1, "it was handed on to processing")
        XCTAssertTrue(
            model.recordError?.contains("already stopped and been processed") == true,
            "\(String(describing: model.recordError))")
        XCTAssertTrue(model.canPerform(.start))
    }

    func testDeepReviewAbortConfirmedAfterEndCancelsItsRunningWork() {
        // The hook stands in for the job that processing began: unfinished, on this base.
        // (A real queued job would run the transcriber; this drives the same cancel path.)
        model.afterRecording = { [unowned self] parts, base in
            self.finished.append((parts, base))
            var job = self.demoJob(running: 0)
            job.base = base
            self.model.showDemoJob(job)
        }
        startLive()
        model.confirmAbort = { [unowned self] in
            self.session.stop()
            self.wait("idle while the question is open") { self.model.phase == .idle }
            return true
        }
        model.perform(.abort)
        XCTAssertEqual(session.abortCalls, 0)
        XCTAssertTrue(session.discardCalls.isEmpty)
        XCTAssertTrue(
            model.recordError?.contains("processing is cancelled") == true, "\(String(describing: model.recordError))")
    }

    func testDeepReviewQuitWarningWhileAbortingMentionsTheTrash() {
        model.confirmAbort = { true }
        model.perform(.start)
        wait("start called") { self.session.startCalls == 1 }
        model.perform(.abort)  // held: capture isn't live, so the session stays un-ended
        settle(0.2)
        XCTAssertEqual(session.abortCalls, 1)
        XCTAssertEqual(session.endedCount, 0)
        let warning = model.quitWarning
        XCTAssertTrue(warning?.contains("Trash") == true, "\(String(describing: warning))")
        XCTAssertFalse(warning?.contains("kept") == true)
        session.goLive()
        wait("idle") { self.model.phase == .idle }
        XCTAssertNil(model.quitWarning)
    }

    func testReviewAJobNeverTakesTheWindowOffALiveRecording() {
        startLive()
        XCTAssertTrue(model.showsRecording)
        // A missing transcript fails at once and runs nothing real.
        model.writeReportAgain(entry("20260101_000000"))
        XCTAssertFalse(model.showsJob, "a job started during a recording must not take the window")
        XCTAssertNil(model.selection)
        XCTAssertTrue(model.showsRecording)
        wait("job to finish") { self.model.job?.finished == true }
        XCTAssertEqual(model.job?.failure != nil, true)
        settle(0.1)
        XCTAssertNil(model.selection, "a finished job never selects a report during a recording")
        XCTAssertTrue(model.showsRecording)
        XCTAssertEqual(session.stopCalls, 0)
        model.perform(.stop)
        wait("idle") { self.model.phase == .idle }
    }

    func testReviewAJobStartedWhileIdleStillShowsItself() {
        model.writeReportAgain(entry("20260101_000001"))
        XCTAssertTrue(model.showsJob)
        XCTAssertNil(model.selection)
        wait("job to finish") { self.model.job?.finished == true }
    }

    func testReviewAbortThenQuitDiscardsOnceThenCallsDone() {
        model.confirmAbort = { true }
        model.perform(.start)
        wait("start called") { self.session.startCalls == 1 }
        model.perform(.abort)
        var order: [String] = []
        model.stopEverythingForQuit { [unowned self] in order.append("done:\(self.session.discardCalls.count)") }
        XCTAssertTrue(order.isEmpty, "quit waits for the discard")
        session.goLive()
        wait("done called") { !order.isEmpty }
        settle(0.2)
        XCTAssertEqual(order, ["done:1"], "discard ran once, before done")
        XCTAssertEqual(session.discardCalls.count, 1)
        XCTAssertTrue(finished.isEmpty)
    }
}

/// M12: the app holds a user-initiated activity for each job, and lets go however it ends.
@MainActor
final class AppModelJobHoldTests: AppModelTestCase {

    final class Hold {
        private(set) var begun = 0
        private(set) var ended = 0
        private(set) var maxOpen = 0
        private(set) var tokens: [NSObject] = []
        private(set) var endedTokens: [NSObject] = []
        var open: Int { begun - ended }
        var activity: ProcessingActivity {
            ProcessingActivity(
                begin: { _ in
                    let t = NSObject()
                    self.tokens.append(t)
                    self.begun += 1
                    self.maxOpen = max(self.maxOpen, self.open)
                    return t
                },
                end: { token in
                    self.endedTokens.append(token as! NSObject)
                    self.ended += 1
                })
        }
    }

    /// A run that waits until the test lets it finish (or is cancelled).
    final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private(set) var entered = 0
        func wait() async {
            entered += 1
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation = $0 }
            } onCancel: {
                Task { @MainActor in self.open() }
            }
        }
        func open() {
            continuation?.resume()
            continuation = nil
        }
    }

    private func start(_ gate: Gate, name: String, result: MeetingProcessor.Result = .init()) {
        let base = URL(fileURLWithPath: "/tmp/mc-fake/\(name)")
        model.startJob(kind: .transcript, base: base, title: name, stages: [.transcribing]) { _ in
            await gate.wait()
            return result
        }
    }

    func testHoldIsTakenWhileAJobRunsAndReleasedOnceWhenItFinishes() {
        let hold = Hold()
        model.jobHold = hold.activity
        let gate = Gate()
        start(gate, name: "one")
        wait("the job's run starts") { gate.entered == 1 }
        XCTAssertEqual(hold.begun, 1)
        XCTAssertEqual(hold.ended, 0, "held while the job runs")
        gate.open()
        wait("job finishes") { self.model.job?.finished == true }
        XCTAssertEqual(hold.begun, 1)
        XCTAssertEqual(hold.ended, 1)
        XCTAssertTrue(hold.tokens[0] === hold.endedTokens[0])
    }

    func testHoldIsReleasedOnceWhenTheJobFinishesWithAFailure() {
        let hold = Hold()
        model.jobHold = hold.activity
        let gate = Gate()
        var failed = MeetingProcessor.Result()
        failed.failure = "invented failure"
        failed.failedStage = .transcribing
        start(gate, name: "bad", result: failed)
        wait("the job's run starts") { gate.entered == 1 }
        gate.open()
        wait("job finishes") { self.model.job?.finished == true }
        XCTAssertEqual(model.job?.failure, "invented failure")
        XCTAssertEqual(hold.begun, 1)
        XCTAssertEqual(hold.ended, 1)
    }

    func testHoldIsReleasedOnceWhenTheJobIsCancelledWhileItsRunWaits() {
        let hold = Hold()
        model.jobHold = hold.activity
        let gate = Gate()
        start(gate, name: "cancelled")
        wait("the job's run starts") { gate.entered == 1 }
        XCTAssertEqual(hold.open, 1)
        model.cancelJob()
        wait("hold released") { hold.ended == 1 }
        settle()
        XCTAssertEqual(hold.begun, 1)
        XCTAssertEqual(hold.ended, 1)
        gate.open()
    }

    func testASecondJobWaitsForTheFirstSoTwoHoldsAreNeverOpenAndBothEnd() {
        let hold = Hold()
        model.jobHold = hold.activity
        let first = Gate()
        let second = Gate()
        start(first, name: "first")
        wait("first starts") { first.entered == 1 }
        start(second, name: "second")
        XCTAssertEqual(model.waitingCount, 1)
        settle()
        XCTAssertEqual(second.entered, 0, "the second job hasn't started")
        XCTAssertEqual(hold.begun, 1)
        first.open()
        wait("second starts") { second.entered == 1 }
        XCTAssertEqual(hold.begun, 2)
        XCTAssertEqual(hold.ended, 1, "the first hold ended before the second began")
        XCTAssertEqual(hold.open, 1)
        second.open()
        wait("both done") { hold.ended == 2 }
        XCTAssertEqual(hold.maxOpen, 1)
        XCTAssertEqual(hold.begun, 2)
    }
}
