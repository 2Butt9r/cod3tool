// Cod3ToolAppUITests.swift
// Minimal UI smoke test: the app launches and the home screen shows the
// "新增電腦" (Add Computer) entry that opens the pairing screen
// (todo: iPhone 配對流程 2/3).

import XCTest

final class Cod3ToolAppUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        app = XCUIApplication()
        app.launch()
    }

    override func tearDown() {
        app = nil
        super.tearDown()
    }

    func testLaunchShowsAddComputerEntry() {
        XCTAssertTrue(app.isRunning)
        // The toolbar button that opens the pairing screen.
        XCTAssertTrue(app.buttons["新增電腦"].waitForExistence(timeout: 5))
    }
}
