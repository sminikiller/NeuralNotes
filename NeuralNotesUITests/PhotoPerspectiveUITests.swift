import XCTest

final class PhotoPerspectiveUITests: XCTestCase {
    @MainActor func testCornersRotationEnhancementAndReopeningKeepAdjustments() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--reset-ui-storage", "--ui-photo-panel"]; app.launch()
        let corner = app.descendants(matching: .any)["photoCorner-0"].firstMatch
        XCTAssertTrue(corner.waitForExistence(timeout: 10))
        let confirm = app.buttons["photoCropConfirm"]
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: confirm)], timeout: 10)
        let start = corner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 45, dy: 35)))
        app.buttons["Ruota di 90 gradi a destra"].tap()
        app.buttons["photoEnhance"].tap()
        let moveToCrop = app.buttons["photoCropAfterStraighten"]
        XCTAssertTrue(moveToCrop.waitForExistence(timeout: 5))
        let enhance = app.buttons["photoEnhance"]
        XCTAssertEqual(moveToCrop.frame.midY, enhance.frame.midY, accuracy: 3)
        moveToCrop.tap()
        let square = app.buttons["photoCropSquare"]
        XCTAssertTrue(square.waitForExistence(timeout: 5))
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: square)], timeout: 10)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: confirm)
        wait(for: [ready], timeout: 10)
        square.tap()
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = "photo-perspective-preview"; attachment.lifetime = .keepAlways; add(attachment)
        confirm.tap()
        let result = app.staticTexts["photoTestResult"]; XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, "Rotazione 1 · migliora sì · bordi sì")
        XCTAssertEqual(result.value as? String, "Ritaglio applicato")
        app.buttons["Riapri foto"].tap(); XCTAssertTrue(corner.waitForExistence(timeout: 5))
        app.buttons["Annulla"].tap(); XCTAssertEqual(result.label, "Rotazione 1 · migliora sì · bordi sì")
    }
}
