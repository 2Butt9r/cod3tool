// UI smoke tests (Phase 9): launch -> home -> pairing entry -> settings.
// Full pair -> connect -> open file -> save -> push needs a live computer
// and stays on the user's final device checklist; this covers everything
// reachable without a paired host so CI catches launch/navigation crashes.

import XCTest

final class AppSmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testLaunchShowsHome() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["我的電腦"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["新增電腦"].exists)
        XCTAssertTrue(app.buttons["設定"].exists)
    }

    func testPairingEntryOpensAndReturns() {
        let app = XCUIApplication()
        app.launch()
        let add = app.buttons["新增電腦"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(app.navigationBars["新增電腦"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["掃描電腦端顯示的 QR 碼，或手動輸入 6 位配對碼。"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["我的電腦"].waitForExistence(timeout: 10))
    }

    func testSettingsOpens() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["設定"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["外觀"].waitForExistence(timeout: 10))
    }
}
