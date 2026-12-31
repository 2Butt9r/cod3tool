import XCTest
@testable import Cod3ToolApp

/// Planner tests: keypress events become (new text, new cursor) results
/// without touching UIKit, so a keypress never triggers a full-file recompute.
final class KeyboardEditTests: XCTestCase {
    func testInsertAtCursor() {
        let result = KeyboardEditPlanner.insert(text: "helo", cursor: 2, characters: "l")
        XCTAssertEqual(result.text, "hello")
        XCTAssertEqual(result.cursor, 3)
    }

    func testInsertAtStart() {
        let result = KeyboardEditPlanner.insert(text: "ell", cursor: 0, characters: "h")
        XCTAssertEqual(result.text, "hell")
        XCTAssertEqual(result.cursor, 1)
    }

    func testInsertAtEnd() {
        let result = KeyboardEditPlanner.insert(text: "hel", cursor: 3, characters: "lo")
        XCTAssertEqual(result.text, "hello")
        XCTAssertEqual(result.cursor, 5)
    }

    func testInsertClampsOutOfRangeCursor() {
        let result = KeyboardEditPlanner.insert(text: "ab", cursor: 99, characters: "c")
        XCTAssertEqual(result.text, "abc")
        XCTAssertEqual(result.cursor, 3)
    }

    func testDeleteBackward() {
        let result = KeyboardEditPlanner.deleteBackward(text: "hello", cursor: 3)
        XCTAssertEqual(result.text, "helo")
        XCTAssertEqual(result.cursor, 2)
    }

    func testDeleteBackwardAtStartIsNoOp() {
        let result = KeyboardEditPlanner.deleteBackward(text: "hello", cursor: 0)
        XCTAssertEqual(result.text, "hello")
        XCTAssertEqual(result.cursor, 0)
    }

    func testDeleteBackwardClampsOutOfRangeCursor() {
        let result = KeyboardEditPlanner.deleteBackward(text: "ab", cursor: 99)
        XCTAssertEqual(result.text, "a")
        XCTAssertEqual(result.cursor, 1)
    }

    func testMoveCursorHorizontal() {
        XCTAssertEqual(KeyboardEditPlanner.moveCursor(text: "hello", cursor: 2, deltaX: 3, deltaY: 0), 5)
        XCTAssertEqual(KeyboardEditPlanner.moveCursor(text: "hello", cursor: 2, deltaX: -5, deltaY: 0), 0)
    }

    func testMoveCursorVertical() {
        let text = "ab\ncd" // 5 chars: a=0 b=1 \n=2 c=3 d=4
        // cursor at end of line 1 (pos 2) → down lands at end of line 2 (pos 5)
        XCTAssertEqual(KeyboardEditPlanner.moveCursor(text: text, cursor: 2, deltaX: 0, deltaY: 1), 5)
        // back up → end of line 1 again
        XCTAssertEqual(KeyboardEditPlanner.moveCursor(text: text, cursor: 5, deltaX: 0, deltaY: -1), 2)
        // mid-line: c (pos 3) → up → a (pos 0)
        XCTAssertEqual(KeyboardEditPlanner.moveCursor(text: text, cursor: 3, deltaX: 0, deltaY: -1), 0)
    }
}