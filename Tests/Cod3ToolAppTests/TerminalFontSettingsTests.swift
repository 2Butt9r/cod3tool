// TerminalFontSettingsTests.swift
// 字體大小 todo：驗證 % 顯示、加減調整、clamp、字級換算、持久化。

import XCTest
@testable import Cod3ToolApp

final class TerminalFontSettingsTests: XCTestCase {

    private let key = "terminal.fontScalePercent"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: key)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: key)
        super.tearDown()
    }

    func testDefaultPercentIs100() {
        XCTAssertEqual(TerminalFontSettings.loadPercent(), 100)
        XCTAssertEqual(TerminalFontSettings.defaultPercent, 100)
    }

    func testIncreaseDecreaseStepBy10() {
        XCTAssertEqual(TerminalFontSettings.increase(100), 110)
        XCTAssertEqual(TerminalFontSettings.decrease(100), 90)
    }

    func testClampAtBounds() {
        XCTAssertEqual(TerminalFontSettings.increase(TerminalFontSettings.maxPercent),
                       TerminalFontSettings.maxPercent)
        XCTAssertEqual(TerminalFontSettings.decrease(TerminalFontSettings.minPercent),
                       TerminalFontSettings.minPercent)
        // Out-of-range values are clamped on load/save.
        TerminalFontSettings.savePercent(10)
        XCTAssertEqual(TerminalFontSettings.loadPercent(), TerminalFontSettings.minPercent)
        TerminalFontSettings.savePercent(9999)
        XCTAssertEqual(TerminalFontSettings.loadPercent(), TerminalFontSettings.maxPercent)
    }

    func testFontSizeConversion() {
        XCTAssertEqual(TerminalFontSettings.fontSize(forPercent: 100),
                       TerminalFontSettings.baseFontSize, accuracy: 0.001)
        // Below-range percent clamps to the 70% minimum (100% = 14 pt).
        XCTAssertEqual(TerminalFontSettings.fontSize(forPercent: 50),
                       TerminalFontSettings.fontSize(forPercent: TerminalFontSettings.minPercent),
                       accuracy: 0.001)
        XCTAssertEqual(TerminalFontSettings.fontSize(forPercent: 200),
                       TerminalFontSettings.baseFontSize * 2, accuracy: 0.001)
    }

    func testSaveLoadRoundTrip() {
        TerminalFontSettings.savePercent(130)
        XCTAssertEqual(TerminalFontSettings.loadPercent(), 130)
        TerminalFontSettings.savePercent(5) // out of range → clamped
        XCTAssertEqual(TerminalFontSettings.loadPercent(), TerminalFontSettings.minPercent)
    }
}