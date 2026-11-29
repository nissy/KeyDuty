import CoreGraphics
import XCTest
@testable import KeyDuty

final class MonitorSuspensionStateTests: XCTestCase {
    func testOverlappingReasonsRemainSuspendedUntilAllReasonsAreRemoved() {
        var state = MonitorSuspensionState()

        state.set(.screenLock, active: true)
        state.set(.systemSleep, active: true)
        state.set(.systemSleep, active: false)

        XCTAssertTrue(state.isSuspended)
        XCTAssertEqual(state.activeReasons, [.screenLock])

        state.set(.screenLock, active: false)

        XCTAssertFalse(state.isSuspended)
    }

    func testSecureInputIsTrackedIndependently() {
        var state = MonitorSuspensionState()

        XCTAssertTrue(state.set(.secureInput, active: true))
        XCTAssertFalse(state.set(.secureInput, active: true))
        XCTAssertTrue(state.isSuspended)

        XCTAssertTrue(state.set(.secureInput, active: false))
        XCTAssertFalse(state.isSuspended)
    }

    func testSettingSameReasonTwiceDoesNotReportChange() {
        var state = MonitorSuspensionState()

        XCTAssertTrue(state.set(.screenLock, active: true))
        XCTAssertFalse(state.set(.screenLock, active: true))
        XCTAssertTrue(state.isSuspended)

        XCTAssertTrue(state.set(.screenLock, active: false))
        XCTAssertFalse(state.set(.screenLock, active: false))
        XCTAssertFalse(state.isSuspended)
    }
}

final class KeyInputTimingTests: XCTestCase {
    func testSummaryTracksBothMaximumsAndClearsAfterLogging() {
        var timing = KeyInputTiming()
        timing.record(.init(eventTimestamp: 10_000, startedAt: 13_000), finishedAt: 14_000)
        timing.record(.init(eventTimestamp: 20_000, startedAt: 21_000), finishedAt: 26_000)

        XCTAssertEqual(timing.sampleCount, 2)
        XCTAssertEqual(timing.maxEventToStartNanoseconds, 3_000)
        XCTAssertEqual(timing.maxProcessingNanoseconds, 5_000)

        timing.logSummary()

        XCTAssertEqual(timing.sampleCount, 0)
        XCTAssertNil(timing.maxEventToStartNanoseconds)
        XCTAssertEqual(timing.maxProcessingNanoseconds, 0)
    }

    func testInvalidEventTimestampsStillCountTowardsProcessingTime() {
        var timing = KeyInputTiming()
        timing.record(.init(eventTimestamp: 0, startedAt: 13_000), finishedAt: 14_000)
        timing.record(.init(eventTimestamp: 23_000, startedAt: 21_000), finishedAt: 26_000)

        XCTAssertEqual(timing.sampleCount, 2)
        XCTAssertNil(timing.maxEventToStartNanoseconds)
        XCTAssertEqual(timing.maxProcessingNanoseconds, 5_000)
    }

    func testKeyboardEventsUseTheirTimestampAndMouseEventsAreNotMeasured() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        event.timestamp = 250_000

        for type in [CGEventType.keyDown, .keyUp, .flagsChanged, SystemKeyInput.eventType] {
            XCTAssertEqual(KeyInputTiming.start(type: type, event: event)?.eventTimestamp, 250_000)
        }
        XCTAssertNil(KeyInputTiming.start(type: .leftMouseDown, event: event))
        XCTAssertNil(KeyInputTiming.start(type: .scrollWheel, event: event))
    }
}
