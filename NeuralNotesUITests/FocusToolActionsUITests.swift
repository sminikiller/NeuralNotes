import XCTest

final class FocusToolActionsUITests: XCTestCase {
    @MainActor private func openEditor() -> XCUIApplication {
        continueAfterFailure = false; XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--reset-ui-storage", "--ui-dark"]; app.launch()
        let create = app.buttons["newNotebookButton"]; XCTAssertTrue(create.waitForExistence(timeout: 10)); create.tap()
        let name = app.textFields["notebookNameField"]; XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap(); name.typeText("Solo foglio")
        app.buttons["saveNotebookButton"].tap()
        let book = app.buttons.matching(NSPredicate(format: "label == %@", "Solo foglio")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 8)); book.tap()
        let open = app.buttons["openEditorButton"]; XCTAssertTrue(open.waitForExistence(timeout: 5)); open.tap()
        let focus = app.buttons["editorFocus"]
        if focus.waitForExistence(timeout: 10), !app.buttons["editorAddText"].exists { focus.tap() }
        return app
    }

    @MainActor func testFocusClipboardRestoresSelectedShapeOnAnEmptyPageWithoutThumbnailTargets() {
        let app = openEditor()
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        tapReady(app.buttons["editorInsertMenu"]); tapReady(app.buttons["Rettangolo"])
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.35, dy: 0.35)).press(forDuration: 0.05,
            thenDragTo: canvas.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.5)))
        tapReady(app.buttons["tool-Oggetti"]); tapReady(app.buttons["Seleziona tutto"])
        tapReady(app.buttons["editorFocus"]); tapReady(app.buttons["editorMiniToolbar"])
        let actions = app.buttons["focusSelectionActions"]
        let handle = app.buttons["shapeHandle-rotation"]
        func checkSelection(_ active: Bool) {
            let value = active ? "Selezione attiva" : "Nessuna selezione"
            let selection = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: actions)
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == %@", NSNumber(value: active)), object: handle)
            wait(for: [selection, visible], timeout: 10)
        }
        checkSelection(true)
        tapReady(actions)
        XCTAssertTrue(app.buttons["selectionTransfer"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["selectionPageDrag"].exists)
        XCTAssertFalse(app.buttons["Trascina sulle miniature"].exists)
        let menu = XCTAttachment(screenshot: app.screenshot())
        menu.name = "focus-clipboard-menu"; menu.lifetime = .keepAlways; add(menu)
        tapReady(app.buttons["selectionQuickCut"])
        checkSelection(false)
        tapReady(actions)
        tapReady(app.buttons["selectionQuickPaste"])
        checkSelection(true)
        let pasted = handle.frame
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "focus-empty-page-paste-selected-rectangle"; shot.lifetime = .keepAlways; add(shot)

        // The second paste must use the newly copied rectangle. Reusing the
        // original cut payload would put both rectangles at the same position.
        tapReady(actions); tapReady(app.buttons["selectionQuickCopy"])
        checkSelection(true)
        tapReady(actions); tapReady(app.buttons["selectionQuickPaste"])
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            handle.exists && handle.frame.midX > pasted.midX && handle.frame.midY > pasted.midY
        }, object: handle)
        wait(for: [moved], timeout: 10)
        checkSelection(true)
        tapReady(app.buttons["quickUndo"])
        checkSelection(false)
        tapReady(actions); tapReady(app.buttons["Seleziona tutto"])
        checkSelection(true)
        XCTAssertEqual(handle.frame.midX, pasted.midX, accuracy: 2)
        XCTAssertEqual(handle.frame.midY, pasted.midY, accuracy: 2)
        XCTAssertTrue(app.buttons["quickRedo"].isEnabled)
        XCTAssertTrue(app.buttons["editorMiniToolbar"].exists)
    }

    @MainActor func testFocusToolbarKeepsToolOptionsAndSelectionTransfersAvailableWithoutShrinkingThePage() {
        let app = openEditor()
        let focus = app.buttons["editorFocus"]
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        tapReady(app.buttons["editorAddPage"])
        let counter = app.buttons["editorPageCounter"]
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Pagina 2 di 2"), object: counter)], timeout: 30)
        tapReady(app.buttons["editorPreviousPage"])
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Pagina 1 di 2"), object: counter)], timeout: 30)
        app.buttons["editorInsertMenu"].tap(); app.buttons["Rettangolo"].tap()
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.35, dy: 0.35)).press(forDuration: 0.05,
            thenDragTo: canvas.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.5)))
        app.buttons["tool-Oggetti"].tap(); app.buttons["Seleziona tutto"].tap()
        tapReady(focus)
        tapReady(app.buttons["editorMiniToolbar"])
        let eraser = app.buttons["focusTool-eraser"]; XCTAssertTrue(eraser.waitForExistence(timeout: 5)); eraser.press(forDuration: 0.6)
        let options = app.descendants(matching: .any)["toolOptions-eraser"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["eraserTarget"].exists)
        XCTAssertGreaterThanOrEqual(options.frame.minX, app.frame.minX); XCTAssertLessThanOrEqual(options.frame.maxX, app.frame.maxX)
        app.coordinate(withNormalizedOffset: .init(dx: 0.08, dy: 0.8)).tap()
        app.buttons["focusToolsSettings"].tap(); app.buttons["Oggetti"].firstMatch.tap()
        let objects = app.buttons["focusTool-objects"]; XCTAssertTrue(objects.waitForExistence(timeout: 5)); objects.tap()
        let frame = canvas.frame
        tapReady(app.buttons["focusSelectionActions"]); tapReady(app.buttons["selectionPageDrag"])
        XCTAssertTrue(app.buttons["selectionPageDrop-2"].waitForExistence(timeout: 5)); XCTAssertEqual(canvas.frame, frame)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "focus-selection-and-tools"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["Chiudi miniature di destinazione"].tap(); XCTAssertFalse(app.buttons["selectionPageDrop-2"].exists)
        XCTAssertTrue(app.buttons["editorMiniToolbar"].exists)
    }
    @MainActor private func tapReady(_ button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND isHittable == true"), object: button)], timeout: 30)
        button.tap()
    }
}
