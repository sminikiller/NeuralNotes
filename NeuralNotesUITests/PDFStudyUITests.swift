import XCTest
import UIKit

final class PDFStudyUITests: XCTestCase {
    @MainActor private func openEditor() -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-ui-storage", "--ui-pdf-fixture", "--ui-light"]
        app.launch()
        let book = app.buttons.matching(NSPredicate(format: "label == %@", "PDF performance test")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 15)); book.tap(); app.buttons["openEditorButton"].tap()
        XCTAssertTrue(app.buttons["editorSidePDF"].waitForExistence(timeout: 10))
        return app
    }
    @MainActor func testSideReaderJumpsAndResumesWithoutMovingTheNotebook() {
        let app = openEditor()
        let notebook = app.buttons["editorPageCounter"]
        XCTAssertTrue(notebook.waitForExistence(timeout: 10))
        let original = notebook.value as? String
        XCTAssertNotNil(original)
        let side = app.buttons["editorSidePDF"]
        side.tap()
        let counter = app.buttons["studyPageCounter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 10))
        XCTAssertEqual(counter.label, "Vai alla pagina del PDF")
        XCTAssertNotEqual(counter.label, notebook.label)
        counter.tap()
        let input = app.textFields["studyPageNumber"], jump = app.buttons["studyPageJump"]
        let previous = app.buttons["studyPagePrevious"], next = app.buttons["studyPageNext"]
        @MainActor func expectStep(_ page: Int) {
            let atPage = NSPredicate(format: "identifier == %@ AND label == %@", "studyPagePosition", "Pagina \(page) di 6")
            XCTAssertTrue(app.staticTexts.matching(atPage).firstMatch.waitForExistence(timeout: 10))
            XCTAssertEqual(previous.isEnabled, page > 1)
            XCTAssertEqual(next.isEnabled, page < 6)
            XCTAssertFalse(jump.isEnabled, "An old number must not survive a relative step")
        }
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.label, "Numero di pagina del PDF")
        XCTAssertEqual(previous.label, "Pagina precedente del PDF")
        XCTAssertEqual(next.label, "Pagina successiva del PDF")
        expectStep(1)
        input.tap(); input.typeText("5")
        XCTAssertTrue(jump.isEnabled)
        next.tap(); expectStep(2)
        XCTAssertNotEqual(input.value as? String, "5")
        let controls = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        controls.name = "study-reader-cleared-draft"; controls.lifetime = .keepAlways; add(controls)
        input.tap(); input.typeText("6")
        XCTAssertTrue(jump.isEnabled)
        previous.tap(); expectStep(1)
        XCTAssertNotEqual(input.value as? String, "6")
        input.tap(); input.typeText("4")
        XCTAssertTrue(jump.isEnabled); jump.tap()
        let atFour = NSPredicate(format: "exists == true AND value == %@", "4 di 6")
        wait(for: [XCTNSPredicateExpectation(predicate: atFour, object: counter)], timeout: 10)
        app.buttons["closeStudyInspector"].tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: counter)], timeout: 10)
        side.tap()
        wait(for: [XCTNSPredicateExpectation(predicate: atFour, object: counter)], timeout: 10)
        XCTAssertEqual(notebook.value as? String, original)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "study-reader-page-four-notebook-independent"; shot.lifetime = .keepAlways; add(shot)
    }

    @MainActor func testCompactSidebarLeavesRoomForPDFAndImportsAnImageWithUndo() {
        let app = openEditor(); app.buttons["editorSidePDF"].tap()
        let pdf = app.descendants(matching: .any)["studyPDFView"].firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 10))
        let panel = app.descendants(matching: .any)["pdfStudyPanel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(pdf.frame.height, panel.frame.height * 0.75, "The PDF must occupy most of the sidebar, not stacked toolbars")
        XCTAssertTrue(app.buttons["studyPDFClip"].isHittable)
        let readingFrame = pdf.frame
        app.buttons["studyPDFClip"].tap()
        let crop = app.descendants(matching: .any)["studyPDFCropOverlay"].firstMatch
        XCTAssertTrue(crop.waitForExistence(timeout: 5))
        XCTAssertEqual(pdf.frame.height, readingFrame.height, accuracy: 2)
        XCTAssertEqual(pdf.frame.minY, readingFrame.minY, accuracy: 2)
        crop.coordinate(withNormalizedOffset: .init(dx: 0.15, dy: 0.18)).press(forDuration: 0.1,
            thenDragTo: crop.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.45)))
        let undo = app.buttons["quickUndo"]
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: undo)], timeout: 15)
        XCTAssertFalse(crop.isHittable, "The clipping tool must return to PDF navigation after one selection")
        let more = app.buttons["selectionMoreActions"]
        let transfer = app.buttons["selectionTransfer"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        @MainActor func checkImageCommands() {
            let boundary = panel.frame.minX
            var previous: CGRect?
            for name in ["selectionQuickCopy", "selectionQuickCut", "selectionQuickPaste", "selectionQuickCrop", "selectionQuickDelete", "selectionMoreActions"] {
                let button = app.buttons[name]
                XCTAssertTrue(button.isHittable, "Missing quick action \(name)")
                let rect = button.frame
                XCTAssertGreaterThanOrEqual(rect.width, 44, name)
                XCTAssertGreaterThanOrEqual(rect.height, 44, name)
                XCTAssertGreaterThanOrEqual(rect.minX, 0)
                XCTAssertLessThanOrEqual(rect.maxX, boundary, "A control overlaps the document")
                if let previous {
                    XCTAssertGreaterThanOrEqual(rect.minX, previous.maxX)
                    XCTAssertEqual(rect.midY, previous.midY, accuracy: 1)
                }
                previous = rect
            }
        }
        checkImageCommands()
        XCTAssertTrue(transfer.isHittable)
        XCTAssertTrue(app.buttons["selectionPageDrag"].isHittable)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "compact-sidebar-PDF-image-in-notebook"; shot.lifetime = .keepAlways; add(shot)

        // Reduce the editor's width with the reader still open. Opening the
        // destination through the compact menu must keep the selection alive.
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .landscapeLeft }
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width < app.frame.height && more.isHittable
        }, object: app)], timeout: 15)
        checkImageCommands()
        let narrow = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        narrow.name = "portrait-sidebar-selection-shortcuts"; narrow.lifetime = .keepAlways; add(narrow)
        if !transfer.exists { more.tap() }
        XCTAssertTrue(transfer.waitForExistence(timeout: 10))
        XCTAssertTrue(transfer.isHittable)
        transfer.tap()
        let destination = app.buttons["selectionNewPageAfter"]
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
        app.buttons["selectionTransferCancel"].tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: destination)], timeout: 10)
        XCTAssertTrue(app.buttons["selectionQuickCrop"].isHittable)
        app.buttons["closeStudyInspector"].tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: panel)], timeout: 10)
        XCTAssertTrue(app.buttons["selectionTransfer"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["selectionTransfer"].isEnabled)
        undo.tap()
        let redo = app.buttons["quickRedo"]
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: redo)], timeout: 8)
        redo.tap()
        let restored = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); restored.name = "PDF-snippet-restored-after-undo"; restored.lifetime = .keepAlways; add(restored)
    }
    @MainActor func testSidebarPDFSearchStartsAtFirstResultAndClearsSelection() {
        let app = openEditor()
        app.buttons["editorSidePDF"].tap()
        let search = app.buttons["studyPDFSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        let query = app.textFields["studyPDFQuery"]
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        let previous = app.buttons["studyPDFPrevious"], next = app.buttons["studyPDFNext"]
        let insert = app.buttons["studyPDFInsertText"]
        @MainActor func expectCounter(_ value: String) {
            // Match both properties in one accessibility snapshot. Resolving
            // existence and then reading the value separately can stall while
            // the software keyboard is opening on a loaded simulator.
            let displayed = NSPredicate(format: "identifier == %@ AND value == %@", "studyPDFResults", value)
            let counter = app.descendants(matching: .any).matching(displayed).firstMatch
            XCTAssertTrue(counter.waitForExistence(timeout: 25), "Missing exact sidebar result count: \(value)")
        }

        @MainActor func expectPage(_ page: Int) {
            let displayed = NSPredicate(format: "identifier == %@ AND value == %@", "studyPageCounter", "\(page) di 6")
            XCTAssertTrue(app.buttons.matching(displayed).firstMatch.waitForExistence(timeout: 25),
                          "The reading position should follow the selected result on page \(page)")
        }

        // The fixture has one occurrence on each of six pages. Counting matches
        // alone must not select one or make the first tap skip page one.
        query.tap()
        query.typeText("energia")
        expectCounter("6")
        XCTAssertFalse(insert.exists)
        for button in [previous, next] {
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        next.tap()
        expectCounter("1/6")
        expectPage(1)
        XCTAssertTrue(insert.waitForExistence(timeout: 5), "PDFKit must select the actual text")
        next.tap()
        expectCounter("2/6")
        expectPage(2)
        previous.tap()
        expectCounter("1/6")
        expectPage(1)
        previous.tap()
        expectCounter("6/6")
        expectPage(6)

        query.tap()
        query.typeText("zzzz")
        expectCounter("0")
        XCTAssertFalse(next.isEnabled)
        XCTAssertFalse(previous.isEnabled)
        let cleared = NSPredicate(format: "exists == false")
        wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: insert)], timeout: 5)

        // Start a fresh search with Return, independently of the arrow buttons.
        search.tap()
        wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: query)], timeout: 5)
        search.tap()
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.tap()
        query.typeText("conservata")
        expectCounter("6")
        query.typeText("\n")
        expectCounter("1/6")
        expectPage(1)
        XCTAssertTrue(insert.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "sidebar-PDF-search-first-of-six"
        shot.lifetime = .keepAlways
        add(shot)

        app.buttons["closeStudyInspector"].tap()
        let counter = app.buttons["studyPageCounter"]
        wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: counter)], timeout: 10)
        app.buttons["editorSidePDF"].tap()
        expectPage(1)
        XCTAssertFalse(insert.exists)
    }

    @MainActor func testPageScrubberStillNavigatesOnReleaseWithCompactFooter() {
        let app = openEditor()
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10)); let original = canvas.frame
        let bar = app.descendants(matching: .any)["editorPageScrubber"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let counter = app.buttons["editorPageCounter"]
        bar.coordinate(withNormalizedOffset: .init(dx: 0.05, dy: 0.5)).press(forDuration: 0.2,
            thenDragTo: bar.coordinate(withNormalizedOffset: .init(dx: 0.99, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 1)
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Pagina 6 di 6"), object: counter)], timeout: 12)
        XCTAssertEqual(canvas.frame.height, original.height, accuracy: 2)
        XCTAssertEqual(canvas.frame.width, original.width, accuracy: 2)
        // This is the actual 44-point control used by the gesture above. SwiftUI
        // flattens its HStack wrapper and extends the material into the safe area.
        XCTAssertLessThanOrEqual(bar.frame.height, 56)
        XCTAssertGreaterThanOrEqual(bar.frame.height, 44)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "page-preview-scrubber-after-release"; shot.lifetime = .keepAlways; add(shot)
    }
}
