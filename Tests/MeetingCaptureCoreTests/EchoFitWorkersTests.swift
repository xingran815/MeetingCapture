import XCTest

@testable import MeetingCaptureCore

/// M12: the echo fits run on several cores, and the cleaned file must be the same for any
/// worker count. The slow scenes are 24 s long, so 12 two-second windows: a batch of 2, 3 or 8
/// splits them into several batches, and 20 is more workers than windows.
class EchoFitWorkersTestCase: EchoRemoverTestCase {

    struct Run {
        let bytes: Data
        let result: EchoRemover.Result
    }

    func run(mic: [Double], system: [Double], workers: Int) throws -> Run? {
        let micURL = url("mic.wav")
        let systemURL = url("system.wav")
        let out = url("out-\(workers).wav")
        try EchoLab.writeMono(mic, to: micURL)
        try EchoLab.writeMono(system, to: systemURL)
        guard let result = try EchoRemover.clean(mic: micURL, system: systemURL, to: out, fitWorkers: workers)
        else { return nil }
        return Run(bytes: try Data(contentsOf: out), result: result)
    }

    func assertSame(_ a: Run, _ b: Run, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(a.bytes.isEmpty, file: file, line: line)
        XCTAssertEqual(a.bytes, b.bytes, "cleaned file bytes differ: \(what)", file: file, line: line)
        XCTAssertEqual(a.result.lagSeconds, b.result.lagSeconds, "lag: \(what)", file: file, line: line)
        XCTAssertEqual(a.result.driftPPM, b.result.driftPPM, "drift: \(what)", file: file, line: line)
        XCTAssertEqual(a.result.lagMoved, b.result.lagMoved, "lagMoved: \(what)", file: file, line: line)
        XCTAssertEqual(a.result.evidence.micDB, b.result.evidence.micDB, "micDB: \(what)", file: file, line: line)
        XCTAssertEqual(a.result.evidence.cleanDB, b.result.evidence.cleanDB, "cleanDB: \(what)", file: file, line: line)
        XCTAssertEqual(a.result.evidence.roomDB, b.result.evidence.roomDB, "roomDB: \(what)", file: file, line: line)
        XCTAssertEqual(a.result.evidence.voiceDB, b.result.evidence.voiceDB, "voiceDB: \(what)", file: file, line: line)
    }

}

final class EchoFitWorkersSlowTests: EchoFitWorkersTestCase {

    func testCleanedFileIsByteIdenticalForOneTwoThreeEightAndMoreWorkersThanWindows() throws {
        let scene = EchoScene.standard
        let one = try XCTUnwrap(try run(mic: scene.micEchoOnly, system: scene.far, workers: 1))
        for workers in [2, 3, 8, 20] {
            let other = try XCTUnwrap(try run(mic: scene.micEchoOnly, system: scene.far, workers: workers))
            assertSame(one, other, "1 vs \(workers) workers")
        }
    }

    func testZeroAndNegativeWorkerCountsActAsOne() throws {
        let scene = EchoScene.standard
        let one = try XCTUnwrap(try run(mic: scene.micEchoOnly, system: scene.far, workers: 1))
        for workers in [0, -3] {
            let other = try XCTUnwrap(try run(mic: scene.micEchoOnly, system: scene.far, workers: workers))
            assertSame(one, other, "1 vs \(workers) workers")
        }
    }

    func testDefaultWorkerCountGivesTheSameBytesAsOneWorker() throws {
        let scene = EchoScene.standard
        let one = try XCTUnwrap(try run(mic: scene.micEchoOnly, system: scene.far, workers: 1))
        try EchoLab.writeMono(scene.micEchoOnly, to: url("mic.wav"))
        let result = try XCTUnwrap(
            try EchoRemover.clean(mic: url("mic.wav"), system: url("system.wav"), to: url("out-default.wav")))
        assertSame(one, Run(bytes: try Data(contentsOf: url("out-default.wav")), result: result), "default workers")
        XCTAssertGreaterThanOrEqual(EchoRemover.fitWorkers, 1)
        XCTAssertLessThanOrEqual(EchoRemover.fitWorkers, 8)
    }

    /// The far side talks for 0–6 s and 16–24 s and is silent between, so windows in the
    /// middle have no fit and the batch has to skip over them. The user speaks in the gap.
    func testWindowsWithNoFitAreSkippedTheSameWayForEveryWorkerCount() throws {
        let speech = EchoLab.speech(seconds: 24, seed: 11, rms: 0.1)
        let far = EchoLab.sum(EchoLab.only(speech, seconds: 0...6), EchoLab.only(speech, seconds: 16...24))
        let voice = EchoLab.only(EchoLab.speech(seconds: 24, seed: 77, rms: 0.1), seconds: 8...14)
        let mic = EchoLab.sum(
            EchoLab.sum(EchoLab.echo(of: far), voice), EchoLab.noise(far.count, seed: 5, rms: 0.0003))
        let one = try XCTUnwrap(try run(mic: mic, system: far, workers: 1))
        for workers in [2, 3, 8, 20] {
            let other = try XCTUnwrap(try run(mic: mic, system: far, workers: workers))
            assertSame(one, other, "silent-far gap, 1 vs \(workers) workers")
        }
    }
}

/// The fast core of the same claim: a 10 s scene has X/// workers split it into several batches and 20 is more workers than windows.
final class EchoFitWorkersTests: EchoFitWorkersTestCase {

    func testShortSceneIsByteIdenticalForOneAndThreeWorkers() throws {
        let far = EchoLab.speech(seconds: 8, seed: 11, rms: 0.1)
        let mic = EchoLab.sum(EchoLab.echo(of: far), EchoLab.noise(far.count, seed: 5, rms: 0.0003))
        let one = try XCTUnwrap(try run(mic: mic, system: far, workers: 1))
        for workers in [3] {
            let other = try XCTUnwrap(try run(mic: mic, system: far, workers: workers))
            assertSame(one, other, "1 vs \(workers) workers")
        }
    }

    func testShortSceneWithASilentFarSideInTheMiddleIsByteIdentical() throws {
        let speech = EchoLab.speech(seconds: 14, seed: 11, rms: 0.1)
        let far = EchoLab.sum(EchoLab.only(speech, seconds: 0...4), EchoLab.only(speech, seconds: 10...14))
        let voice = EchoLab.only(EchoLab.speech(seconds: 14, seed: 77, rms: 0.1), seconds: 5...9)
        let mic = EchoLab.sum(
            EchoLab.sum(EchoLab.echo(of: far), voice), EchoLab.noise(far.count, seed: 5, rms: 0.0003))
        let one = try XCTUnwrap(try run(mic: mic, system: far, workers: 1))
        for workers in [3] {
            let other = try XCTUnwrap(try run(mic: mic, system: far, workers: workers))
            assertSame(one, other, "silent-far gap, 1 vs \(workers) workers")
        }
    }
}
