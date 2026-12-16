// ReconnectScheduleTests.swift
// Tests for the reconnect backoff schedule (todo: 斷線重連).

import XCTest
@testable import Cod3ToolCore

final class ReconnectScheduleTests: XCTestCase {
    func testBackoffSequence() {
        XCTAssertEqual(ReconnectSchedule.delay(forAttempt: 0), 2)
        XCTAssertEqual(ReconnectSchedule.delay(forAttempt: 1), 5)
        XCTAssertEqual(ReconnectSchedule.delay(forAttempt: 2), 10)
        XCTAssertEqual(ReconnectSchedule.delay(forAttempt: 3), 30)
    }

    func testCapsAtMaximum() {
        XCTAssertEqual(ReconnectSchedule.delay(forAttempt: 4), 30)
        XCTAssertEqual(ReconnectSchedule.delay(forAttempt: 5), 30)
        XCTAssertEqual(ReconnectSchedule.delay(forAttempt: 100), 30)
    }

    func testNegativeAttemptReturnsMaximum() {
        XCTAssertEqual(ReconnectSchedule.delay(forAttempt: -1), 30)
    }

    func testHintAfterIsThirtySeconds() {
        XCTAssertEqual(ReconnectSchedule.hintAfter, 30)
    }
}