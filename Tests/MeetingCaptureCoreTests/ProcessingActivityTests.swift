import XCTest

@testable import MeetingCaptureCore

/// M12: `ProcessingActivity.during` holds an activity for exactly as long as the body runs.
final class ProcessingActivityTests: XCTestCase {

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [String] = []
        private var _tokens: [NSObject] = []
        var events: [String] { lock.withLock { _events } }
        var tokens: [NSObject] { lock.withLock { _tokens } }
        func log(_ e: String) { lock.withLock { _events.append(e) } }

        var activity: ProcessingActivity {
            ProcessingActivity(
                begin: { reason in
                    let t = NSObject()
                    self.lock.withLock {
                        self._events.append("begin:\(reason)")
                        self._tokens.append(t)
                    }
                    return t
                },
                end: { token in
                    self.lock.withLock {
                        self._events.append("end")
                        self._tokens.append(token as! NSObject)
                    }
                })
        }
    }

    struct Boom: Error, Equatable {}

    func testBeginsOnceBeforeTheBodyAndEndsOnceAfterItReturnsItsValue() async throws {
        let r = Recorder()
        let value = await r.activity.during("job") { () async -> Int in
            r.log("body")
            return 42
        }
        XCTAssertEqual(value, 42)
        XCTAssertEqual(r.events, ["begin:job", "body", "end"])
    }

    func testEndGetsTheSameTokenBeginReturned() async throws {
        let r = Recorder()
        await r.activity.during("job") {}
        XCTAssertEqual(r.tokens.count, 2)
        XCTAssertTrue(r.tokens[0] === r.tokens[1])
    }

    func testEndsOnceAndRethrowsWhenTheBodyThrows() async throws {
        let r = Recorder()
        do {
            _ = try await r.activity.during("job") { () async throws -> Int in
                r.log("body")
                throw Boom()
            }
            XCTFail("should have thrown")
        } catch {
            XCTAssertEqual(error as? Boom, Boom())
        }
        XCTAssertEqual(r.events, ["begin:job", "body", "end"])
    }

    func testEndsOnceWhenTheTaskIsCancelledWhileTheBodyIsSuspended() async throws {
        let r = Recorder()
        let started = expectation(description: "body started")
        let task = Task {
            try await r.activity.during("job") {
                started.fulfill()
                try await Task.sleep(for: .seconds(60))
            }
        }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(r.events, ["begin:job"], "held while the body is suspended")
        task.cancel()
        do {
            try await task.value
            XCTFail("sleep should have been cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(r.events, ["begin:job", "end"])
    }

    func testEndsOnceWhenCancelledBodyIgnoresCancellationAndReturns() async throws {
        let r = Recorder()
        let started = expectation(description: "body started")
        let task = Task {
            await r.activity.during("job") { () async -> String in
                started.fulfill()
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                return "done"
            }
        }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        let value = await task.value
        XCTAssertEqual(value, "done")
        XCTAssertEqual(r.events, ["begin:job", "end"])
    }
}
