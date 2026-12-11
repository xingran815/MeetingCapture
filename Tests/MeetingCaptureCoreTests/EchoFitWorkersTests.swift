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

    /// nil workers is the default count.
    func run(mic: [Double], system: [Double], workers: Int?) throws -> Run? {
        let micURL = url("mic.wav")
        let systemURL = url("system.wav")
        let out = url("out-\(workers.map(String.init) ?? "default").wav")
        try EchoLab.writeMono(mic, to: micURL)
        try EchoLab.writeMono(system, to: systemURL)
        guard
            let result = try EchoRemover.clean(
                mic: micURL, system: systemURL, to: out, fitWorkers: workers ?? EchoRemover.fitWorkers)
        else { return nil }
        return Run(bytes: try Data(contentsOf: out), result: result)
    }

    /// One worker against each of `workers`, on the same tracks.
    func assertWorkersMatch(
        mic: [Double], system: [Double], workers: [Int?], _ what: String, file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let one = try XCTUnwrap(try run(mic: mic, system: system, workers: 1), file: file, line: line)
        for count in workers {
            let other = try XCTUnwrap(try run(mic: mic, system: system, workers: count), file: file, line: line)
            assertSame(
                one, other, "\(what), 1 vs \(count.map(String.init) ?? "default") workers", file: file, line: line)
        }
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
        try assertWorkersMatch(mic: scene.micEchoOnly, system: scene.far, workers: [2, 3, 8, 20], "standard")
    }

    func testZeroAndNegativeWorkerCountsActAsOne() throws {
        let scene = EchoScene.standard
        try assertWorkersMatch(mic: scene.micEchoOnly, system: scene.far, workers: [0, -3], "standard")
    }

    func testDefaultWorkerCountGivesTheSameBytesAsOneWorker() throws {
        let scene = EchoScene.standard
        try assertWorkersMatch(mic: scene.micEchoOnly, system: scene.far, workers: [nil], "standard")
        XCTAssertGreaterThanOrEqual(EchoRemover.fitWorkers, 1)
        XCTAssertLessThanOrEqual(EchoRemover.fitWorkers, 8)
    }

    /// The far side talks for 0–6 s and 16–24 s and is silent between, so windows in the
    /// middle have no fit and the batch has to skip over them. The user speaks in the gap.
    func testWindowsWithNoFitAreSkippedTheSameWayForEveryWorkerCount() throws {
        let (mic, far) = Self.gapScene(seconds: 24, farOff: 6...16, voice: 8...14)
        try assertWorkersMatch(mic: mic, system: far, workers: [2, 3, 8, 20], "silent-far gap")
    }

    /// Far side everywhere except `farOff`, the user's voice in `voice`, echo and a little noise.
    static func gapScene(seconds: Double, farOff: ClosedRange<Double>, voice: ClosedRange<Double>)
        -> (mic: [Double], far: [Double])
    {
        let speech = EchoLab.speech(seconds: seconds, seed: 11, rms: 0.1)
        let far = EchoLab.sum(
            EchoLab.only(speech, seconds: 0...farOff.lowerBound),
            EchoLab.only(speech, seconds: farOff.upperBound...seconds))
        let user = EchoLab.only(EchoLab.speech(seconds: seconds, seed: 77, rms: 0.1), seconds: voice)
        let mic = EchoLab.sum(EchoLab.sum(EchoLab.echo(of: far), user), EchoLab.noise(far.count, seed: 5, rms: 0.0003))
        return (mic, far)
    }
}

/// The fast core of the same claim, on short scenes: 3 workers split an 8 s scene (4 windows)
/// into two batches, and a 14 s scene with a silent stretch into three.
final class EchoFitWorkersTests: EchoFitWorkersTestCase {

    func testShortSceneIsByteIdenticalForOneAndThreeWorkers() throws {
        let far = EchoLab.speech(seconds: 8, seed: 11, rms: 0.1)
        let mic = EchoLab.sum(EchoLab.echo(of: far), EchoLab.noise(far.count, seed: 5, rms: 0.0003))
        try assertWorkersMatch(mic: mic, system: far, workers: [3], "short")
    }

    func testShortSceneWithASilentFarSideInTheMiddleIsByteIdentical() throws {
        let (mic, far) = EchoFitWorkersSlowTests.gapScene(seconds: 14, farOff: 4...10, voice: 5...9)
        try assertWorkersMatch(mic: mic, system: far, workers: [3], "silent-far gap")
    }
}
