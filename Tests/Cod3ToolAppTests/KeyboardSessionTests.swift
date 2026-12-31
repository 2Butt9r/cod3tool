// KeyboardSessionTests.swift
// Unit tests for the custom keyboard state machine (todo: 單元測試：按鍵輸出、
// 工具列動作、Shift / 符號切換). Covers key output, toolbar action routing,
// and Shift / symbol-layer switching in `KeyboardSession`.

import XCTest
@testable import Cod3ToolApp

/// Minimal `KeyboardTextEditing` double that records what the keyboard sends.
private final class MockEditor: KeyboardTextEditing {
    var text: String
    var cursorLocation: Int
    private(set) var inserted: [String] = []
    private(set) var deleted = 0
    private(set) var cursorMoves: [(Int, Int)] = []

    init(text: String = "", cursor: Int = 0) {
        self.text = text
        self.cursorLocation = cursor
    }

    func insertText(_ string: String) {
        inserted.append(string)
    }

    func deleteBackward() {
        deleted += 1
    }

    func moveCursor(deltaX: Int, deltaY: Int) {
        cursorMoves.append((deltaX, deltaY))
    }
}

final class KeyboardSessionTests: XCTestCase {
    private var session: KeyboardSession!
    private var editor: MockEditor!

    override func setUp() {
        super.setUp()
        session = KeyboardSession()
        editor = MockEditor()
        session.textEditor = editor
    }

    override func tearDown() {
        session.textEditor = nil
        session = nil
        editor = nil
        super.tearDown()
    }

    // MARK: 按鍵輸出（key output）

    func testLetterOutputIsLowercaseByDefault() {
        for ch in "QWERTYUIOPASDFGHJKLZXCVBNM" {
            XCTAssertEqual(session.output(forLetter: ch), String(ch).lowercased(), "\(ch)")
        }
    }

    func testLetterOutputUppercasedAfterShift() {
        session.toggleShift()
        XCTAssertEqual(session.output(forLetter: "a"), "A")
        XCTAssertEqual(session.output(forLetter: "z"), "Z")
    }

    func testInsertSendsCharacterToEditor() {
        session.insert("a")
        XCTAssertEqual(editor.inserted, ["a"])
    }

    func testInsertResetsOneShotShift() {
        session.toggleShift()
        session.insert("A")
        XCTAssertFalse(session.isShift)
        // Next letter goes back to lowercase.
        XCTAssertEqual(session.output(forLetter: "b"), "b")
    }

    func testDeleteBackwardForwardsToEditor() {
        session.deleteBackward()
        XCTAssertEqual(editor.deleted, 1)
    }

    func testMoveCursorForwardsToEditorWhenSet() {
        session.moveCursor(deltaX: 2, deltaY: -1)
        XCTAssertEqual(editor.cursorMoves.map { [$0.0, $0.1] }, [[2, -1]])
    }

    func testMoveCursorFallsBackToCallbackWithoutEditor() {
        session.textEditor = nil
        var moves: [(Int, Int)] = []
        session.onCursorMove = { moves.append(($0, $1)) }
        session.moveCursor(deltaX: -3, deltaY: 1)
        XCTAssertEqual(moves.map { [$0.0, $0.1] }, [[-3, 1]])
    }

    // MARK: Shift 切換（tap → shift → caps lock → off）

    func testShiftToggleCycle() {
        // Tap 1: one-shot shift.
        session.toggleShift()
        XCTAssertTrue(session.isShift)
        XCTAssertFalse(session.isCapsLock)

        // Tap 2: caps lock.
        session.toggleShift()
        XCTAssertFalse(session.isShift)
        XCTAssertTrue(session.isCapsLock)

        // Tap 3: off.
        session.toggleShift()
        XCTAssertFalse(session.isShift)
        XCTAssertFalse(session.isCapsLock)
    }

    func testCapsLockKeepsUppercaseAcrossInserts() {
        session.toggleShift()
        session.toggleShift()
        XCTAssertTrue(session.isCapsLock)
        session.insert("A")
        session.insert("B")
        XCTAssertTrue(session.isCapsLock, "caps lock must survive inserts")
        XCTAssertEqual(session.output(forLetter: "c"), "C")
    }

    // MARK: 符號層切換（123 / ABC / #+=）

    func testSwitchLayerLettersToNumbersAndBack() {
        XCTAssertEqual(session.layer, .letters)
        session.switchLayer()
        XCTAssertEqual(session.layer, .numbers)
        session.switchLayer()
        XCTAssertEqual(session.layer, .letters)
    }

    func testSwitchLayerResetsSymbolLayer2() {
        session.switchLayer() // → numbers
        session.toggleSymbolLayer2()
        XCTAssertTrue(session.isSymbolLayer2)
        session.switchLayer() // → letters
        XCTAssertFalse(session.isSymbolLayer2, "123/ABC must always land on the first symbol layer")
        session.switchLayer() // → numbers again
        XCTAssertFalse(session.isSymbolLayer2)
    }

    func testToggleSymbolLayer2AndVisibleLayer() {
        session.switchLayer() // → numbers
        XCTAssertEqual(session.visibleSymbolLayer, .primary)
        session.toggleSymbolLayer2()
        XCTAssertEqual(session.visibleSymbolLayer, .secondary)
        session.toggleSymbolLayer2()
        XCTAssertEqual(session.visibleSymbolLayer, .primary)
    }


    // MARK: 長按變音字（variant popup）

    func testShowVariantsPopsUpForAccentedLetters() {
        XCTAssertTrue(session.showVariants(for: "a"))
        XCTAssertTrue(session.showVariantPopup)
        XCTAssertEqual(session.variantChars, ["á", "à", "â", "ä", "å"])
    }

    func testShowVariantsIsCaseInsensitive() {
        XCTAssertTrue(session.showVariants(for: "A"))
        XCTAssertEqual(session.variantChars, ["á", "à", "â", "ä", "å"])
    }

    func testShowVariantsNoOpForKeysWithoutVariants() {
        XCTAssertFalse(session.showVariants(for: "q"))
        XCTAssertFalse(session.showVariantPopup)
        XCTAssertTrue(session.variantChars.isEmpty)
    }

    func testInsertClosesVariantPopup() {
        _ = session.showVariants(for: "a")
        session.insert("a")
        XCTAssertFalse(session.showVariantPopup)
        XCTAssertTrue(session.variantChars.isEmpty)
    }

    // MARK: 工具列動作（toolbar routing）

    func testToolbarActionIsDelivered() {
        var received: [KeyboardToolbar.ToolbarAction] = []
        session.onToolbarAction = { received.append($0) }

        XCTAssertTrue(session.handleToolbar(.copy))
        XCTAssertTrue(session.handleToolbar(.tab))
        XCTAssertTrue(session.handleToolbar(.arrowUp))
        XCTAssertTrue(session.handleToolbar(.ctrlC))
        XCTAssertTrue(session.handleToolbar(.dismiss))
        XCTAssertEqual(received, [.copy, .tab, .arrowUp, .ctrlC, .dismiss])
    }

    func testMoreTogglesMenuAndNeverReachesCallback() {
        var received: [KeyboardToolbar.ToolbarAction] = []
        session.onToolbarAction = { received.append($0) }

        XCTAssertFalse(session.handleToolbar(.more))
        XCTAssertTrue(received.isEmpty, ".more only toggles the \"…\" menu")
    }

    func testToolbarActionClosesVariantPopup() {
        _ = session.showVariants(for: "e")
        XCTAssertTrue(session.showVariantPopup)
        _ = session.handleToolbar(.undo)
        XCTAssertFalse(session.showVariantPopup)
    }

    func testToolbarWorksWithoutCallbackSet() {
        // No crash when the host did not provide a callback.
        XCTAssertTrue(session.handleToolbar(.paste))
        XCTAssertFalse(session.handleToolbar(.more))
    }

    func testKnownMoreMenuContents() {
        XCTAssertEqual(KeyboardSession.terminalMoreMenu, [.ctrlD, .ctrl])
        XCTAssertEqual(KeyboardSession.editorMoreMenu, [.cut, .selectAll, .indent, .outdent])
    }
}
