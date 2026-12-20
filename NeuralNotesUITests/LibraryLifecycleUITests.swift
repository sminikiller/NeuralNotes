import XCTest
import UIKit

final class LibraryLifecycleUITests: XCTestCase {
    @MainActor
    func testNestedFolderPathIsVisibleWhenChoosingAndReopeningANotebook() {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let orientation = device.orientation
        device.orientation = .landscapeLeft
        defer { device.orientation = orientation }
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-ui-storage"]
        app.launch()
        let create = app.buttons["newNotebookButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))

        func chooseDestination(_ path: String) {
            let picker = app.descendants(matching: .any).matching(identifier: "libraryDestinationPicker").firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            picker.tap()
            let option = app.buttons.matching(NSPredicate(format: "label == %@", path)).firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
        }

        for title in ["Corso", "Esami"] {
            let addFolder = app.buttons["newFolderButton"].firstMatch
            if !addFolder.waitForExistence(timeout: 3) || !addFolder.isHittable {
                let showSidebar = app.buttons.matching(NSPredicate(
                    format: "identifier == %@ OR label == %@", "ToggleSidebar", "Mostra barra laterale")).firstMatch
                XCTAssertTrue(showSidebar.waitForExistence(timeout: 5))
                showSidebar.tap()
            }
            XCTAssertTrue(addFolder.waitForExistence(timeout: 5))
            addFolder.tap()
            let name = app.textFields["folderNameField"]
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            if title == "Esami" { chooseDestination("Corso") }
            name.tap()
            name.typeText(title)
            app.buttons["saveFolderButton"].tap()
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: name)], timeout: 6)
        }

        create.tap()
        let name = app.textFields["notebookNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        chooseDestination("Corso › Esami")
        name.tap()
        name.typeText("Calcolo")
        let form = XCTAttachment(screenshot: app.screenshot())
        form.name = "library-folder-destination"
        form.lifetime = .keepAlways
        add(form)
        app.buttons["saveNotebookButton"].tap()
        let book = app.buttons.matching(NSPredicate(format: "label == %@", "Calcolo")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["libraryCollectionTitle"].label, "Esami")
        let originalID = book.identifier
        XCTAssertTrue(originalID.hasPrefix("notebook-"))
        let status = "Cartella Corso › Esami, Solo sull’iPad"
        XCTAssertEqual(book.value as? String, status)
        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let reloaded = app.buttons[originalID]
        XCTAssertTrue(reloaded.waitForExistence(timeout: 10))
        XCTAssertEqual(reloaded.value as? String, status)
        XCTAssertEqual(app.staticTexts["libraryCollectionTitle"].label, "La tua libreria")
        let toggle = app.buttons["toggleLibraryLayoutButton"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let initialLabel = toggle.label
        XCTAssertTrue(["Vista elenco", "Vista griglia"].contains(initialLabel))
        var gridHeight: CGFloat = 0, listHeight: CGFloat = 0
        for _ in 0..<2 {
            let inGrid = toggle.label == "Vista elenco"
            XCTAssertTrue(reloaded.waitForExistence(timeout: 8))
            XCTAssertEqual(reloaded.label, "Calcolo")
            XCTAssertEqual(reloaded.value as? String, status)
            XCTAssertTrue(reloaded.isHittable)
            if inGrid { gridHeight = reloaded.frame.height } else { listHeight = reloaded.frame.height }
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = inGrid ? "library-folder-reopened" : "library-folder-list"
            shot.lifetime = .keepAlways
            add(shot)
            toggle.tap()
            let nextLabel = inGrid ? "Vista griglia" : "Vista elenco"
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", nextLabel), object: toggle)
            wait(for: [changed], timeout: 8)
        }
        XCTAssertGreaterThan(listHeight, 0)
        XCTAssertGreaterThan(gridHeight, listHeight)
        XCTAssertEqual(toggle.label, initialLabel)
        XCTAssertEqual(reloaded.value as? String, status)
        reloaded.tap()
        XCTAssertTrue(app.staticTexts["openedNotebookTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["openedNotebookTitle"].label, "Calcolo")
    }

    @MainActor
    func testTrashRestoreDismissesUndoAndKeepsTheOriginalNotebook() {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let orientation = device.orientation
        device.orientation = .landscapeLeft
        defer { device.orientation = orientation }
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-ui-storage"]
        app.launch()

        let create = app.buttons["newNotebookButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let name = app.textFields["notebookNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Biologia")
        app.buttons["saveNotebookButton"].tap()
        let book = app.buttons.matching(NSPredicate(format: "label == %@", "Biologia")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 8))
        let originalID = book.identifier
        XCTAssertTrue(originalID.hasPrefix("notebook-"))
        book.press(forDuration: 1)
        let delete = app.buttons["Elimina"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let confirm = app.buttons["Elimina quaderno"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let undo = app.buttons["undoNotebookDeletion"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertEqual(undo.label, "Annulla eliminazione")
        XCTAssertFalse(book.exists)

        // SwiftUI exposes both the decorative icon and the full-width text
        // with this identifier. Only the row should be used for navigation.
        let trash = app.staticTexts["libraryTrash"].firstMatch
        if !trash.waitForExistence(timeout: 3) {
            let showSidebar = app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label == %@", "ToggleSidebar", "Mostra barra laterale")).firstMatch
            XCTAssertTrue(showSidebar.waitForExistence(timeout: 5))
            showSidebar.tap()
        }
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        XCTAssertEqual(trash.label, "Cestino")
        trash.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let restore = app.buttons["restoreNotebook-" + String(originalID.dropFirst("notebook-".count))]
        XCTAssertTrue(restore.waitForExistence(timeout: 8))
        XCTAssertEqual(restore.label, "Ripristina Biologia")
        XCTAssertTrue(undo.exists)
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "library-trash-restore"
        before.lifetime = .keepAlways
        add(before)
        restore.tap()
        let empty = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ OR label CONTAINS %@", "emptyLibraryTrash", "Cestino vuoto")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: undo)
        wait(for: [dismissed], timeout: 5)
        XCTAssertFalse(restore.exists)
        XCTAssertFalse(app.buttons["Crea un quaderno"].exists)
        XCTAssertFalse(app.alerts["Operazione non riuscita"].exists)
        let after = XCTAttachment(screenshot: app.screenshot())
        after.name = "library-trash-empty"
        after.lifetime = .keepAlways
        add(after)

        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(app.buttons[originalID].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons[originalID].label, "Biologia")
        XCTAssertFalse(undo.exists)
    }

    @MainActor
    func testCaptureAppStoreScreenshotsWithSampleNotebooks() {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let orientation = device.orientation
        device.orientation = .portrait
        defer { device.orientation = orientation }

        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-ui-storage", "--ui-light"]
        app.launch()
        let create = app.buttons["newNotebookButton"]
        let name = app.textFields["notebookNameField"]
        for title in ["Fisica", "Storia", "Matematica", "Letteratura"] {
            XCTAssertTrue(create.waitForExistence(timeout: 10))
            create.tap()
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            name.tap()
            name.typeText(title)
            app.buttons["saveNotebookButton"].tap()
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5))
        }

        func capture(_ name: String) {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = name
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }

        capture("store-01-libreria")
        app.buttons["Fisica"].tap()
        let open = app.buttons["openEditorButton"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()

        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let text = app.buttons["tool-Testo con Pencil"]
        XCTAssertTrue(text.isHittable)
        text.tap()
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.26, dy: 0.31)).tap()
        let input = app.textViews["pageTextInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Energia e movimento\n\nEnergia cinetica\nAumenta con la massa e con il quadrato della velocita.\n\nEnergia potenziale\nDipende dalla posizione del corpo.")
        app.buttons["pageTextDone"].tap()
        let pen = app.buttons["tool-Penna"]
        XCTAssertTrue(pen.waitForExistence(timeout: 5))
        pen.tap()
        capture("store-02-appunti")

        let insert = app.buttons["editorInsertMenu"]
        XCTAssertTrue(insert.waitForExistence(timeout: 5))
        insert.tap()
        let study = app.buttons["openStudyKit"]
        XCTAssertTrue(study.waitForExistence(timeout: 5))
        study.tap()
        let map = app.buttons["insertStudyDiagram"]
        XCTAssertTrue(map.waitForExistence(timeout: 5))
        map.tap()
        XCTAssertTrue(insert.waitForExistence(timeout: 5))
        capture("store-03-mappe")
    }

    @MainActor
    func testTagOverflowIsVisibleAndPinningKeepsInboxAndTagsAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-ui-storage"]
        app.launch()
        let create = app.buttons["newNotebookButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let name = app.textFields["notebookNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Meccanica")
        app.buttons["saveNotebookButton"].tap()
        let book = app.buttons.matching(NSPredicate(format: "label == %@", "Meccanica")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 8))
        let identifier = book.identifier
        XCTAssertTrue(identifier.hasPrefix("notebook-"))
        book.press(forDuration: 1)
        let organize = app.buttons["Tag e organizzazione"].firstMatch
        XCTAssertTrue(organize.waitForExistence(timeout: 5))
        organize.tap()

        let inbox = app.switches["organizationInbox"].firstMatch
        XCTAssertTrue(inbox.waitForExistence(timeout: 8))
        inbox.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let tags = app.descendants(matching: .any).matching(identifier: "organizationTags").firstMatch
        XCTAssertTrue(tags.waitForExistence(timeout: 5))
        tags.tap()
        tags.typeText("a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,t,u")
        let warning = app.descendants(matching: .any).matching(identifier: "organizationTagLimit").firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        let save = app.buttons["saveOrganizationButton"]
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled)
        let invalid = XCTAttachment(screenshot: app.screenshot())
        invalid.name = "library-tag-limit"
        invalid.lifetime = .keepAlways
        add(invalid)
        tags.typeText(XCUIKeyboardKey.delete.rawValue)
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)], timeout: 5)
        XCTAssertFalse(warning.exists)
        save.tap()

        func expectStatus(_ status: String) {
            let item = app.buttons[identifier]
            XCTAssertTrue(item.waitForExistence(timeout: 10))
            let expected = NSPredicate(format: "value == %@", status)
            wait(for: [XCTNSPredicateExpectation(predicate: expected, object: item)], timeout: 8)
        }
        let status = "Inbox, a, b, c, Altri 17 tag, Solo sull’iPad"
        expectStatus(status)
        book.press(forDuration: 1)
        let pin = app.buttons["Metti in primo piano"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.tap()
        expectStatus("In primo piano, " + status)
        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        expectStatus("In primo piano, " + status)
        let saved = XCTAttachment(screenshot: app.screenshot())
        saved.name = "library-tags-pinned-after-relaunch"
        saved.lifetime = .keepAlways
        add(saved)
        app.buttons[identifier].press(forDuration: 1)
        let unpin = app.buttons["Rimuovi da primo piano"].firstMatch
        XCTAssertTrue(unpin.waitForExistence(timeout: 5))
        unpin.tap()
        expectStatus(status)
    }

    @MainActor
    func testLastEditedPageCoverChoicePersistsThroughProcessRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-ui-storage"]; app.launch()
        let create = app.buttons["newNotebookButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 10)); create.tap()
        let name = app.textFields["notebookNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap(); name.typeText("Anteprima")
        app.buttons["saveNotebookButton"].tap()
        let notebook = app.buttons.matching(NSPredicate(format: "label == %@", "Anteprima")).firstMatch
        XCTAssertTrue(notebook.waitForExistence(timeout: 5)); notebook.press(forDuration: 1)
        let cover = app.buttons["Copertina e fogli"]
        XCTAssertTrue(cover.waitForExistence(timeout: 5)); cover.tap()
        let toggle = app.switches["coverLastEditedPage"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: toggle)
        wait(for: [ready], timeout: 5)
        XCTAssertEqual(toggle.value as? String, "0")
        // A SwiftUI Form switch's AX frame includes its full label row. Tap the
        // native thumb on the trailing edge, not the empty middle of the row.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: toggle)
        wait(for: [enabled], timeout: 5)
        app.segmentedControls.buttons["Fogli"].tap()
        let margin = app.switches["Margine sinistro"]
        XCTAssertTrue(margin.waitForExistence(timeout: 5))
        let previousMargin = margin.value as? String
        margin.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let expectedMargin = previousMargin == "1" ? "0" : "1"
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expectedMargin), object: margin)
        wait(for: [changed], timeout: 5)
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["saveCoverButton"].tap()
        XCTAssertTrue(notebook.waitForExistence(timeout: 5))
        app.terminate(); app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(notebook.waitForExistence(timeout: 10)); notebook.press(forDuration: 1)
        XCTAssertTrue(cover.waitForExistence(timeout: 5)); cover.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: toggle)], timeout: 5)
        XCTAssertEqual(toggle.value as? String, "1")
        app.segmentedControls.buttons["Fogli"].tap()
        XCTAssertEqual(margin.value as? String, expectedMargin)
    }

    @MainActor
    func testNotebookSurvivesRenameAndProcessRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-ui-storage"]
        app.launch()
        let newNotebook = app.buttons["newNotebookButton"]
        XCTAssertTrue(newNotebook.waitForExistence(timeout: 10))
        newNotebook.tap()
        let name = app.textFields["notebookNameField"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Fisica")
        app.buttons["saveNotebookButton"].tap()
        let notebook = app.buttons.matching(NSPredicate(format: "label == %@", "Fisica")).firstMatch
        XCTAssertTrue(notebook.waitForExistence(timeout: 5))
        notebook.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "documentIntegrityStatus")
            .firstMatch.waitForExistence(timeout: 5))
        app.buttons["editOpenedNotebookButton"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "Fisica II")
        app.buttons["saveNotebookButton"].tap()
        let renamed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Fisica II"),
                                                object: app.staticTexts["openedNotebookTitle"])
        wait(for: [renamed], timeout: 5)
        XCTAssertEqual(app.staticTexts["openedNotebookTitle"].label, "Fisica II")
        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let reopened = app.buttons.matching(NSPredicate(format: "label == %@", "Fisica II")).firstMatch
        XCTAssertTrue(reopened.waitForExistence(timeout: 10))
        reopened.tap()
        XCTAssertTrue(app.staticTexts["openedNotebookTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["openedNotebookTitle"].label, "Fisica II")
    }
}
