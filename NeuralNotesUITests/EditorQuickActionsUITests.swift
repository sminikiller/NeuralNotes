import XCTest
import UIKit

final class EditorQuickActionsUITests: XCTestCase {
    @MainActor func testFloatingHistoryRestoresActualObjectsAndStaysAvailableInFocusWithoutResizingCanvas() {
        let device = XCUIDevice.shared, previous = device.orientation
        device.orientation = .portrait; defer { device.orientation = previous }
        let app = XCUIApplication(); openEditor(app)
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 8)); let original = canvas.frame
        let undo = app.buttons["quickUndo"], redo = app.buttons["quickRedo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5)); XCTAssertFalse(undo.isEnabled); XCTAssertFalse(redo.isEnabled)
        XCTAssertLessThan(undo.frame.midX, app.frame.width * 0.25)
        XCTAssertLessThan(undo.frame.midY, canvas.frame.minY + canvas.frame.height * 0.3)
        app.buttons["editorInsertMenu"].tap(); app.buttons["Rettangolo"].tap()
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.35, dy: 0.4)).press(forDuration: 0.05,
            thenDragTo: canvas.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.6)))
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: undo)], timeout: 10)
        undo.tap()
        app.buttons["tool-Oggetti"].tap(); app.buttons["Seleziona tutto"].tap()
        assertEmptyEditorSelection(app)
        XCTAssertTrue(redo.isEnabled); redo.tap(); app.buttons["Seleziona tutto"].tap()
        let handle = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shapeHandle-")).firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 8)); XCTAssertTrue(app.buttons["selectionTransfer"].isEnabled)
        XCTAssertEqual(canvas.frame.height, original.height, accuracy: 2); XCTAssertEqual(canvas.frame.width, original.width, accuracy: 2)
        app.buttons["editorFocus"].tap()
        XCTAssertTrue(undo.waitForExistence(timeout: 5)); XCTAssertTrue(undo.isHittable); XCTAssertTrue(redo.exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "floating-history-focus"; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor func testMarkerUnderlinesTypedWordsWithoutRawInkAndQuickUndoRestoresTheirOriginalAppearance() async throws {
        let device = XCUIDevice.shared, previous = device.orientation
        device.orientation = .portrait; defer { device.orientation = previous }
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorWorkspace"].tap()
        let gestures = app.buttons["workspaceGestures"], list = app.collectionViews["workspaceList"]
        revealWorkspaceRow(gestures, in: list)
        XCTAssertTrue(gestures.waitForExistence(timeout: 5)); gestures.tap()
        let finger = app.switches["Scrittura con il dito"]; XCTAssertTrue(finger.waitForExistence(timeout: 5))
        finger.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: finger)], timeout: 5)
        app.navigationBars["Gesti e automatismi"].buttons["Workspace"].tap(); app.buttons["Fine"].tap()
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 8))
        app.buttons["tool-Testo con Pencil"].tap()
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.4, dy: 0.4)).tap()
        let input = app.textViews["pageTextInput"]; XCTAssertTrue(input.waitForExistence(timeout: 5))
        // Read the page position before the software keyboard temporarily
        // shortens the viewport. Fine returns to this full-page viewport.
        let box = input.frame
        input.tap(); input.typeText("Energia conservata")
        app.buttons["pageTextDone"].tap(); app.buttons["tool-Evidenziatore"].tap()
        let area = CGRect(x: box.minX - 4, y: box.minY - 4, width: min(160, box.width), height: 45)
        @MainActor func yellowPixels() throws -> Int {
            let source = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let scale = CGFloat(source.width) / app.frame.width
            let crop = try XCTUnwrap(source.cropping(to: area.applying(.init(scaleX: scale, y: scale))))
            var pixels = [UInt8](repeating: 255, count: crop.width * crop.height * 4)
            try pixels.withUnsafeMutableBytes { data in
                let context = try XCTUnwrap(CGContext(data: data.baseAddress, width: crop.width, height: crop.height, bitsPerComponent: 8,
                    bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            }
            var count = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let red = Int(pixels[i]), green = Int(pixels[i + 1]), blue = Int(pixels[i + 2])
                if red > 200 && green > 160 && red - blue > 20 { count += 1 }
            }
            return count
        }
        let baseline = try yellowPixels(), origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(.init(dx: box.minX + 4, dy: box.minY + 10)).press(forDuration: 0.05,
            thenDragTo: origin.withOffset(.init(dx: box.minX + 30, dy: box.minY + 10)))
        let deadline = Date().addingTimeInterval(8)
        var marked = try yellowPixels()
        while marked <= baseline + 30, Date() < deadline { try await Task.sleep(for: .milliseconds(100)); marked = try yellowPixels() }
        XCTAssertGreaterThan(marked, baseline + 30)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "word-highlight-typed-text"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["quickUndo"].tap()
        let undoneDeadline = Date().addingTimeInterval(8)
        var undone = try yellowPixels()
        while undone > baseline + 10, Date() < undoneDeadline { try await Task.sleep(for: .milliseconds(100)); undone = try yellowPixels() }
        XCTAssertLessThanOrEqual(undone, baseline + 10)
        app.buttons["quickRedo"].tap()
        let restoredDeadline = Date().addingTimeInterval(8)
        var restored = try yellowPixels()
        while restored <= baseline + 30, Date() < restoredDeadline { try await Task.sleep(for: .milliseconds(100)); restored = try yellowPixels() }
        XCTAssertGreaterThan(restored, baseline + 30)

        // A miss must offer a fallback without marking blank paper or changing
        // the successful selection. The shortcut should open the actual freehand mode.
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.35, dy: 0.68)).press(forDuration: 0.05,
            thenDragTo: canvas.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: 0.68)))
        let fallback = app.buttons["useFreehandMarker"]
        XCTAssertTrue(fallback.waitForExistence(timeout: 5))
        fallback.tap()
        XCTAssertGreaterThan(try yellowPixels(), baseline + 30)
        app.buttons["tool-Evidenziatore"].press(forDuration: 0.6)
        let width = app.sliders["markerActualWidth"]
        XCTAssertTrue(width.waitForExistence(timeout: 5))
        XCTAssertTrue(width.isHittable)
        width.adjust(toNormalizedSliderPosition: 0.5)
        XCTAssertEqual(width.normalizedSliderPosition, 0.5, accuracy: 0.05)
        let freehand = XCTAttachment(screenshot: app.screenshot())
        freehand.name = "marker-freehand-width"; freehand.lifetime = .keepAlways; add(freehand)
    }
    @MainActor func testFeatureGuideSearchStepsAndCompletionPersist() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--reset-ui-storage"]; app.launch()
        let guide = app.buttons["libraryGuide"]
        if !guide.waitForExistence(timeout: 3) || !guide.isHittable {
            let sidebar = app.buttons["ToggleSidebar"].firstMatch
            XCTAssertTrue(sidebar.waitForExistence(timeout: 5)); sidebar.tap()
        }
        for _ in 0..<4 where !guide.isHittable { app.swipeUp() }
        XCTAssertTrue(guide.waitForExistence(timeout: 5)); guide.tap()
        let search = app.searchFields.matching(NSPredicate(format: "placeholderValue == %@", "Cerca una funzione o un gesto")).firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap(); search.typeText("cronologia")
        let tutorial = app.buttons["guide-undo"]
        XCTAssertTrue(tutorial.waitForExistence(timeout: 5)); tutorial.tap()
        XCTAssertTrue(app.staticTexts["guideStep"].waitForExistence(timeout: 5))
        app.buttons["Avanti"].tap(); app.buttons["Avanti"].tap()
        let complete = app.buttons["guideComplete"]
        let lesson = app.scrollViews["guideLessonScroll"]
        for _ in 0..<7 where !complete.isHittable { lesson.swipeUp() }
        XCTAssertTrue(complete.exists); XCTAssertFalse(complete.isEnabled)
        for index in [2, 1] {
            let exercise = app.switches["guideExercise-undo/\(index)"]
            for _ in 0..<7 where !exercise.isHittable { lesson.swipeDown() }
            XCTAssertTrue(exercise.isHittable)
            exercise.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
            XCTAssertEqual(exercise.value as? String, "1")
            if index == 2 { XCTAssertFalse(complete.isEnabled) }
        }
        for _ in 0..<7 where !complete.isHittable { lesson.swipeUp() }
        XCTAssertTrue(complete.isEnabled); complete.tap(); XCTAssertFalse(complete.isEnabled)
        app.terminate(); app.launchArguments = ["--ui-testing"]; app.launch()
        let reopened = app.buttons["libraryGuide"]
        if !reopened.waitForExistence(timeout: 3) || !reopened.isHittable { app.buttons["ToggleSidebar"].firstMatch.tap() }
        for _ in 0..<4 where !reopened.isHittable { app.swipeUp() }
        reopened.tap()
        let progress = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1 di ' AND label ENDSWITH ' tutorial completati'")).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let resume = app.buttons["guideResume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5)); resume.tap()
        XCTAssertTrue(app.staticTexts["guideStep"].waitForExistence(timeout: 5))
        for _ in 0..<7 where !complete.isHittable { lesson.swipeUp() }
        XCTAssertEqual(app.switches["guideExercise-undo/2"].value as? String, "1")
        XCTAssertFalse(complete.isEnabled)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = "feature-guide-progress"; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor func testNewNativeStrokeAfterUndoDoesNotBringBackTheErasedStroke() async throws {
        let device = XCUIDevice.shared, orientation = device.orientation
        device.orientation = .portrait; defer { device.orientation = orientation }
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorWorkspace"].tap()
        let gestures = app.buttons["workspaceGestures"]
        let list = app.collectionViews["workspaceList"]
        revealWorkspaceRow(gestures, in: list)
        XCTAssertTrue(gestures.waitForExistence(timeout: 5)); gestures.tap()
        let finger = app.switches["Scrittura con il dito"]
        XCTAssertTrue(finger.waitForExistence(timeout: 5))
        // The Switch AX node covers its full row; tap the actual trailing knob.
        finger.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: finger)
        await fulfillment(of: [enabled], timeout: 5)
        app.navigationBars["Gesti e automatismi"].buttons["Workspace"].tap()
        let done = app.buttons["Fine"]; XCTAssertTrue(done.waitForExistence(timeout: 5)); done.tap()
        app.buttons["tool-Penna"].tap()
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        let frame = canvas.frame
        let first = CGRect(x: frame.midX - 45, y: frame.minY + frame.height * 0.45 - 12, width: 90, height: 24)
        let second = first.offsetBy(dx: 0, dy: 80)
        @MainActor func draw(in area: CGRect) {
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: area.minX, dy: area.midY)).press(forDuration: 0.05,
                thenDragTo: origin.withOffset(CGVector(dx: area.maxX, dy: area.midY)), withVelocity: .slow, thenHoldForDuration: 0)
        }
        @MainActor func renderedPixels(in area: CGRect, ink: Bool, baseline: Int) async throws -> Int {
            let deadline = Date().addingTimeInterval(5)
            var pixels = try darkPixels(in: area, app: app)
            while Date() < deadline {
                if ink ? pixels > baseline + 30 : pixels <= baseline + 10 { return pixels }
                try await Task.sleep(for: .milliseconds(100))
                pixels = try darkPixels(in: area, app: app)
            }
            return pixels
        }
        let blank = try darkPixels(in: first, app: app)
        draw(in: first)
        let undo = app.buttons["quickUndo"], redo = app.buttons["quickRedo"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: undo)
        await fulfillment(of: [ready], timeout: 5)
        let initialInk = try await renderedPixels(in: first, ink: true, baseline: blank)
        XCTAssertGreaterThan(initialInk, blank + 30, "The test must really draw through PencilKit")
        undo.tap()
        let undone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: redo)
        await fulfillment(of: [undone], timeout: 5)
        let erasedInk = try await renderedPixels(in: first, ink: false, baseline: blank)
        XCTAssertLessThanOrEqual(erasedInk, blank + 10)
        draw(in: second)
        let branched = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: redo)
        await fulfillment(of: [branched], timeout: 5)
        let newInk = try await renderedPixels(in: second, ink: true, baseline: blank)
        XCTAssertGreaterThan(newInk, blank + 30)
        XCTAssertLessThanOrEqual(try darkPixels(in: first, app: app), blank + 10, "The undone line must remain absent after a new native stroke")
        undo.tap()
        let redoReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: redo)
        await fulfillment(of: [redoReady], timeout: 5); redo.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: undo)
        await fulfillment(of: [restored], timeout: 5)
        let restoredInk = try await renderedPixels(in: second, ink: true, baseline: blank)
        XCTAssertGreaterThan(restoredInk, blank + 30)
        XCTAssertLessThanOrEqual(try darkPixels(in: first, app: app), blank + 10)
    }

    @MainActor private func darkPixels(in area: CGRect, app: XCUIApplication) throws -> Int {
        let screen = XCUIScreen.main.screenshot().image
        let image = try XCTUnwrap(screen.cgImage)
        // Screenshot UIImage.scale can differ between simulator captures;
        // automation coordinates are always in the application's logical points.
        let frame = app.frame
        // LandscapeLeft may still supply a clockwise-rotated portrait CGImage.
        let rotated = frame.width > frame.height && image.width < image.height
        let source = rotated ? CGRect(x: frame.height - area.maxY, y: area.minX, width: area.height, height: area.width) : area
        let scale = CGFloat(image.width) / (rotated ? frame.height : frame.width)
        let crop = try XCTUnwrap(image.cropping(to: source.applying(CGAffineTransform(scaleX: scale, y: scale))))
        var pixels = [UInt8](repeating: 255, count: crop.width * crop.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: crop.width, height: crop.height, bitsPerComponent: 8,
                bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        return stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0] < 100 && pixels[$0 + 1] < 100 && pixels[$0 + 2] < 100 }.count
    }

    @MainActor func testAccountCanBeOpenedFromLibraryWithoutCreatingANotebook() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--reset-ui-storage"]; app.launch()
        let account = app.buttons["libraryAccount"]
        if !account.waitForExistence(timeout: 3) || !account.isHittable {
            let sidebar = app.buttons["ToggleSidebar"].firstMatch
            XCTAssertTrue(sidebar.waitForExistence(timeout: 5)); sidebar.tap()
        }
        XCTAssertTrue(account.waitForExistence(timeout: 5)); account.tap()
        let access = app.buttons["services-account"].firstMatch
        XCTAssertTrue(access.waitForExistence(timeout: 5)); access.tap()
        XCTAssertTrue(app.staticTexts["managedAINotConfigured"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["managedAIEmail"].exists)
        XCTAssertFalse(app.buttons["managedAISendCode"].exists)
    }

    @MainActor func testAppleAccountShowsFileBackupsWhenCloudKitIsUnavailable() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--reset-ui-storage"]; app.launch()
        let account = app.buttons["libraryAccount"]
        if !account.waitForExistence(timeout: 3) || !account.isHittable {
            app.buttons["ToggleSidebar"].firstMatch.tap()
        }
        XCTAssertTrue(account.waitForExistence(timeout: 5)); account.tap()
        let iCloud = app.buttons["services-iCloud"]
        XCTAssertTrue(iCloud.waitForExistence(timeout: 5)); iCloud.tap()
        XCTAssertTrue(app.navigationBars["Account Apple e iCloud"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["iCloudConnectionStatus"].exists)
        XCTAssertTrue(app.buttons["iCloudRestoreNotebook"].isEnabled)
        XCTAssertFalse(app.buttons["Sincronizza tutti i quaderni chiusi"].exists)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "apple-account-and-file-backups"; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor func testPrivacyInformationIsAvailableWithoutAnAccount() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--reset-ui-storage"]; app.launch()
        let account = app.buttons["libraryAccount"]
        if !account.waitForExistence(timeout: 3) || !account.isHittable {
            app.buttons["ToggleSidebar"].firstMatch.tap()
        }
        XCTAssertTrue(account.waitForExistence(timeout: 5)); account.tap()
        let privacy = app.buttons["services-privacy"].firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 5)); privacy.tap()
        XCTAssertTrue(app.navigationBars["Privacy e assistenza"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Sul tuo iPad"].exists)
        XCTAssertFalse(app.links["privacyPolicyLink"].exists, "An unconfigured build must not invent a public privacy URL")
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = "privacy-and-support"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["Chiudi"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Account e servizi"].waitForExistence(timeout: 5))
    }

    @MainActor func testManagedAIAccountExplainsMissingServiceWithoutEnablingLogin() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorLens"].tap()
        // The Lens is now a tool: its bar opens the AI connection.
        let settings = app.buttons["lensSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        // Without an online service the personal key path comes first; the account sits below.
        XCTAssertTrue(app.buttons["quickStartDeepSeek"].waitForExistence(timeout: 5))
        let account = app.buttons["managedAIAccount"]
        for _ in 0..<5 where !(account.exists && account.isHittable) { app.swipeUp() }
        account.tap()
        XCTAssertTrue(app.staticTexts["managedAINotConfigured"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["managedAIEmail"].exists)
        XCTAssertFalse(app.buttons["managedAISendCode"].exists)
    }

    @MainActor func testPageStripStaysCompactAndLeavesTheRemainingHeightToTheCanvas() {
        let device = XCUIDevice.shared, previous = device.orientation
        defer { device.orientation = previous }
        device.orientation = .landscapeLeft
        let app = XCUIApplication(); openEditor(app)
        let strip = app.descendants(matching: .any)["editorPageStrip"].firstMatch
        let track = app.descendants(matching: .any)["editorPageScrubber"].firstMatch
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 5)); XCTAssertTrue(canvas.exists)
        for number in 2...6 {
            app.buttons["editorAddPage"].tap()
            waitForPage(number, total: number, in: app)
        }
        let orientations: [UIDeviceOrientation] = [.landscapeLeft, .portrait]
        for orientation in orientations {
            device.orientation = orientation
            let compact = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let bar = strip.frame, page = canvas.frame, scrubber = track.frame
                let orientationReady = orientation == .portrait ? app.frame.height > app.frame.width : app.frame.width > app.frame.height
                // The material background's AX frame includes the home-indicator
                // safe area (25 pt on this iPad), not just the 48 pt controls.
                return orientationReady && abs(scrubber.height - 44) <= 2 && bar.height <= 90
                    && page.height > app.frame.height * 0.75
                    && abs(bar.minY - page.maxY) <= 2
                    && abs(scrubber.minY - page.maxY - 2) <= 2
            }, object: strip)
            wait(for: [compact], timeout: 15)
            XCTAssertGreaterThanOrEqual(app.buttons["editorPageCounter"].frame.height, 44)
            XCTAssertTrue(app.buttons["editorNotebookSwitcher"].exists)
            let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.lifetime = .keepAlways; add(attachment)
        }
    }

    @MainActor func testPageDeleteConfirmationKeepsItsTargetAndTrashRestoresIt() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorAddPage"].tap()
        app.buttons["Pagine"].firstMatch.tap()
        let remove = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "deletePage-")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5)); remove.tap()
        let confirm = app.buttons["Sposta nel cestino"]; XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.tap()
        app.buttons["Pagine eliminate"].tap()
        let removed = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "trashedPage-")).firstMatch
        XCTAssertTrue(removed.waitForExistence(timeout: 5)); removed.tap()
        app.buttons["restoreTrashedPages"].tap()
        XCTAssertTrue(app.staticTexts["Cestino vuoto"].waitForExistence(timeout: 5))
    }

    @MainActor func testPageBrowserFiltersLimitSelectionAndDeletionToVisiblePages() {
        let app = XCUIApplication(); openEditor(app)
        for number in 2...3 { app.buttons["editorAddPage"].tap(); waitForPage(number, total: number, in: app) }
        app.buttons["Pagine"].firstMatch.tap()
        let select = app.buttons["pageBrowserSelect"], all = app.buttons["pageBrowserSelectAll"]
        let remove = app.buttons["pageBrowserDeleteSelection"], filter = app.switches["pageBrowserBookmarks"].firstMatch
        let first = app.buttons["pageBrowserCard-1"], second = app.buttons["pageBrowserCard-2"], third = app.buttons["pageBrowserCard-3"]
        func expectSelection(_ count: Int) {
            XCTAssertTrue(remove.waitForExistence(timeout: 5))
            let label = NSPredicate(format: "label == %@", "Elimina \(count)")
            wait(for: [XCTNSPredicateExpectation(predicate: label, object: remove)], timeout: 5)
            XCTAssertEqual(remove.isEnabled, count > 0)
        }
        func setBookmarksOnly(_ enabled: Bool) {
            XCTAssertTrue(filter.waitForExistence(timeout: 5))
            filter.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.5)).tap()
            let value = NSPredicate(format: "value == %@", enabled ? "1" : "0")
            wait(for: [XCTNSPredicateExpectation(predicate: value, object: filter)], timeout: 5)
        }

        XCTAssertTrue(third.waitForExistence(timeout: 5))
        select.tap(); all.tap(); expectSelection(3)
        setBookmarksOnly(true); expectSelection(0)
        XCTAssertFalse(first.exists || second.exists || third.exists)
        setBookmarksOnly(false)
        XCTAssertTrue(third.waitForExistence(timeout: 5))
        expectSelection(0)
        XCTAssertFalse(first.isSelected || second.isSelected || third.isSelected)

        // Wait for the bookmark to be persisted before narrowing the selection.
        select.tap()
        second.press(forDuration: 1)
        let bookmark = app.buttons["Aggiungi segnalibro"].firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5)); bookmark.tap()
        let saved = NSPredicate(format: "value == %@", "Segnalibro")
        wait(for: [XCTNSPredicateExpectation(predicate: saved, object: second)], timeout: 8)
        select.tap(); all.tap(); expectSelection(3)
        setBookmarksOnly(true); expectSelection(1)
        XCTAssertTrue(second.isSelected)
        XCTAssertFalse(first.exists || third.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "page-browser-only-visible-bookmark-selected"; shot.lifetime = .keepAlways; add(shot)

        remove.tap()
        let confirm = app.buttons["Sposta nel cestino"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.tap()
        expectSelection(0)
        XCTAssertFalse(second.exists)
        setBookmarksOnly(false)
        XCTAssertTrue(first.waitForExistence(timeout: 5)); XCTAssertTrue(second.exists)
        XCTAssertFalse(third.exists)
        app.navigationBars.buttons["Chiudi"].firstMatch.tap()
        waitForPage(2, total: 2, in: app)
    }

    @MainActor func testMarkerIntensityIsAccessibleAndPersistsAcrossToolChanges() {
        let app = XCUIApplication(); openEditor(app)
        let marker = app.buttons["tool-Evidenziatore"]
        marker.press(forDuration: 0.6)
        let intensity = app.sliders["markerOpacity"]
        XCTAssertTrue(intensity.waitForExistence(timeout: 5))
        XCTAssertTrue(intensity.isHittable)
        intensity.adjust(toNormalizedSliderPosition: 1)
        XCTAssertGreaterThan(intensity.normalizedSliderPosition, 0.95)
        app.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.8)).tap()
        app.buttons["tool-Penna"].tap()
        marker.press(forDuration: 0.6)
        XCTAssertTrue(intensity.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(intensity.normalizedSliderPosition, 0.95)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "marker-intensity"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    @MainActor func testLongPressShowsOptionsAnchoredToPenAndEraser() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["tool-Penna"].press(forDuration: 0.6)
        XCTAssertTrue(app.buttons["Tipo di penna"].waitForExistence(timeout: 5) || app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Tipo di penna")).firstMatch.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.8)).tap()
        app.buttons["tool-Gomma"].press(forDuration: 0.6)
        XCTAssertTrue(app.switches["Solo evidenziatore"].waitForExistence(timeout: 5))
    }
    @MainActor func testSelectionMovesToANewPageAndOneUndoRemovesThatPage() {
        let app = XCUIApplication(); openEditor(app)
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 8))
        app.buttons["editorInsertMenu"].tap(); app.buttons["Rettangolo"].tap()
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.35, dy: 0.4)).press(forDuration: 0.05,
            thenDragTo: canvas.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.6)))
        app.buttons["tool-Oggetti"].tap(); app.buttons["Seleziona tutto"].tap()
        let transfer = app.buttons["selectionTransfer"]; XCTAssertTrue(transfer.waitForExistence(timeout: 5)); transfer.tap()
        let newPage = app.buttons["selectionNewPageAfter"]; XCTAssertTrue(newPage.waitForExistence(timeout: 8))
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "selection-new-destination"; screenshot.lifetime = .keepAlways; add(screenshot)
        newPage.tap(); waitForPage(2, total: 2, in: app)
        app.buttons["quickUndo"].tap(); waitForPage(1, total: 1, in: app)
        app.buttons["quickRedo"].tap(); waitForPage(2, total: 2, in: app)
        // History restores page contents, and deliberately clears the active
        // selection. Select again to verify the restored object is available.
        app.buttons["Seleziona tutto"].tap()
        let handle = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shapeHandle-")).firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["selectionTransfer"].isEnabled)
    }
    @MainActor func testTypeDeletionCountsTheShapeAndOneUndoRestoresIt() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(); openEditor(app)
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 8))
        app.buttons["editorInsertMenu"].tap(); app.buttons["Rettangolo"].tap()
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.35, dy: 0.4)).press(forDuration: 0.05,
            thenDragTo: canvas.coordinate(withNormalizedOffset: .init(dx: 0.6, dy: 0.6)))
        app.buttons["editorPageActions"].tap(); app.buttons["Elimina elementi per tipo…"].tap()
        let shapes = app.switches["deleteType-shapes"]; XCTAssertTrue(shapes.waitForExistence(timeout: 8))
        shapes.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        let apply = app.buttons["typeDeletionApply"], list = app.collectionViews["typeDeletionList"]
        for _ in 0..<5 where !(apply.exists && apply.isHittable) { list.swipeUp() }
        XCTAssertTrue(apply.waitForExistence(timeout: 8))
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: apply)], timeout: 10)
        XCTAssertTrue(apply.label.contains("1")); apply.tap()
        // SwiftUI exposes both a confirmation button and its nested AX node.
        // Scope the query to this dialog and resolve that one visible action.
        let dialog = app.sheets.matching(NSPredicate(format: "label BEGINSWITH %@", "Eliminare 1 elemento in 1 pagina?")).firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        let confirm = dialog.buttons["typeDeletionConfirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5)); XCTAssertEqual(confirm.label, "Elimina elementi"); confirm.tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: dialog)], timeout: 8)
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: apply)], timeout: 12)
        XCTAssertTrue(app.buttons["quickUndo"].waitForExistence(timeout: 8))
        app.buttons["tool-Oggetti"].tap(); app.buttons["Seleziona tutto"].tap()
        assertEmptyEditorSelection(app)
        app.buttons["quickUndo"].tap(); app.buttons["Seleziona tutto"].tap()
        let handle = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shapeHandle-")).firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5)); XCTAssertTrue(app.buttons["selectionTransfer"].isEnabled)
        app.buttons["quickRedo"].tap(); app.buttons["Seleziona tutto"].tap()
        assertEmptyEditorSelection(app)
    }
    @MainActor func testPhotoLibraryOpensAndCancelReturnsToTheSameCanvas() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorInsertMenu"].tap(); app.buttons["Inserisci foto"].tap()
        let cancel = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "Annulla"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 8)); cancel.tap()
        XCTAssertTrue(app.buttons["editorAddText"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["pencilCanvas"].firstMatch.exists)
    }
    @MainActor
    func testChangingPageModeKeepsTheFullEditorCanvasBounds() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorPageNavigation"].tap(); app.buttons["Pagina singola"].tap()
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@ AND isHittable == true", "Zoom in corso"), object: canvas)
        wait(for: [ready], timeout: 15)
        let original = canvas.frame
        for title in ["Scorrimento verticale", "Sfoglia orizzontalmente", "Pagina singola"] {
            app.buttons["editorPageNavigation"].tap(); app.buttons[title].tap()
            let stable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (canvas.value as? String) != "Zoom in corso" && abs(canvas.frame.width - original.width) <= 2 && abs(canvas.frame.height - original.height) <= 2
            }, object: canvas)
            wait(for: [stable], timeout: 15)
            XCTAssertFalse(app.scrollViews["continuousPages"].exists)
        }
    }
    @MainActor
    func testDoubleTapAndFitButtonReturnFromZoomToTheWholePage() async {
        let app = XCUIApplication(); openEditor(app)
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        func waitForSettledViewport(_ value: String, line: UInt = #line) async -> Bool {
            // The viewport reports "Zoom in corso" until UIKit's animation or
            // pinch ends. Do not send the next double tap on an intermediate frame.
            let settled = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@ AND isHittable == true", value), object: canvas)
            // Yield the MainActor while XCTest obtains remote AX snapshots.
            // A synchronous waiter can block publication of the UIKit state.
            // Keep the same timeout and both state/hittability requirements.
            let completed = await XCTWaiter.fulfillment(of: [settled], timeout: 15) == .completed
            if !completed {
                let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                screenshot.lifetime = .keepAlways; add(screenshot)
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.lifetime = .keepAlways; add(hierarchy)
            }
            XCTAssertTrue(completed, "Viewport did not settle at \(value); actual: \(String(describing: canvas.value))", line: line)
            return completed
        }
        guard await waitForSettledViewport("Pagina intera") else { return }
        // Xcode 26 synthesizes a scale-2 pinch with less than ten points of
        // travel per finger, below UIKit's gesture slop on this simulator.
        // Use a clear spread; the same zoom/double-tap assertions remain below.
        canvas.pinch(withScale: 4, velocity: 2)
        guard await waitForSettledViewport("Ingrandita") else { return }
        canvas.doubleTap()
        guard await waitForSettledViewport("Pagina intera") else { return }
        canvas.doubleTap()
        guard await waitForSettledViewport("Ingrandita") else { return }
        canvas.doubleTap()
        guard await waitForSettledViewport("Pagina intera") else { return }
        canvas.doubleTap()
        guard await waitForSettledViewport("Ingrandita") else { return }
        app.buttons["editorFitPage"].tap()
        _ = await waitForSettledViewport("Pagina intera")
    }

    @MainActor
    func testHorizontalAndVerticalPageNavigationKeepTheSelectedPageInSync() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorAddPage"].tap()
        waitForPage(2, total: 2, in: app)
        app.buttons["editorAddPage"].tap()
        waitForPage(3, total: 3, in: app)
        app.buttons["editorPageNavigation"].tap(); app.buttons["Sfoglia orizzontalmente"].tap()
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        canvas.swipeRight()
        waitForPage(2, total: 3, in: app)
        canvas.swipeLeft()
        waitForPage(3, total: 3, in: app)
        app.buttons["editorPageNavigation"].tap(); app.buttons["Scorrimento verticale"].tap()
        canvas.swipeDown()
        // Continuous deceleration may pass more than one sheet; never require
        // the artificial one-page quantization used by the previous swipe mode.
        let scrolled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "Pagina 3 di 3"), object: app.buttons["editorPageCounter"])
        wait(for: [scrolled], timeout: 5)
    }
    @MainActor
    func testPencilTextInputOnPageAndNavigationChoiceAreAvailable() {
        let app = XCUIApplication(); openEditor(app)
        XCTAssertTrue(app.descendants(matching: .any)["pencilCanvas"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.scrollViews["continuousPages"].exists)
        XCTAssertTrue(app.buttons["editorPageNavigation"].exists)
        XCTAssertTrue(app.buttons["editorFitPage"].exists)
        let textTool = app.buttons["tool-Testo con Pencil"]
        XCTAssertTrue(textTool.exists); textTool.tap()
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.exists)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3)).tap()
        let input = app.textViews["pageTextInput"]
        let appeared = input.waitForExistence(timeout: 5)
        if !appeared {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); screenshot.lifetime = .keepAlways; add(screenshot)
            let hierarchy = XCTAttachment(string: app.debugDescription); hierarchy.lifetime = .keepAlways; add(hierarchy)
        }
        XCTAssertTrue(appeared); input.tap(); input.typeText("Testo sul foglio")
        app.buttons["pageTextDone"].tap()
        XCTAssertFalse(app.textViews["pageTextInput"].exists)
        app.buttons["editorFitPage"].tap()
    }
    @MainActor
    private func openEditor(_ app: XCUIApplication, appearance: String? = nil) {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--reset-ui-storage"]
        if let appearance { app.launchArguments.append(appearance) }
        app.launch()
        let create = app.buttons["newNotebookButton"]; XCTAssertTrue(create.waitForExistence(timeout: 10)); create.tap()
        let name = app.textFields["notebookNameField"]; XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText("Editor test"); app.buttons["saveNotebookButton"].tap()
        let notebook = app.buttons.matching(NSPredicate(format: "label == %@", "Editor test")).firstMatch
        XCTAssertTrue(notebook.waitForExistence(timeout: 5)); notebook.tap()
        let editor = app.buttons["openEditorButton"]; XCTAssertTrue(editor.waitForExistence(timeout: 5)); editor.tap()
        let focus = app.buttons["editorFocus"]
        if focus.waitForExistence(timeout: 10), !app.buttons["editorAddText"].exists { focus.tap() }
        XCTAssertTrue(app.buttons["editorAddText"].waitForExistence(timeout: 10))
    }

    @MainActor private func waitForPage(_ number: Int, total: Int, in app: XCUIApplication) {
        let counter = app.buttons["editorPageCounter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 5))
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Pagina \(number) di \(total)"), object: counter)
        wait(for: [selected], timeout: 10)
    }

    @MainActor func testPageScrubberJumpAndStatusPopoverKeepTheCanvasVisible() {
        let app = XCUIApplication(); openEditor(app)
        XCTAssertFalse(app.buttons["editorPreviousPage"].isEnabled)
        XCTAssertFalse(app.buttons["editorNextPage"].isEnabled)
        for number in 2...6 { app.buttons["editorAddPage"].tap(); waitForPage(number, total: number, in: app) }
        let scrubber = app.descendants(matching: .any)["editorPageScrubber"].firstMatch
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5))
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)))
        waitForPage(1, total: 6, in: app)
        app.buttons["editorNextPage"].tap(); waitForPage(2, total: 6, in: app)
        app.buttons["editorPageCounter"].tap()
        let field = app.textFields["editorPageNumber"]; XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText(XCUIKeyboardKey.delete.rawValue + "99")
        XCTAssertFalse(app.buttons["editorJumpConfirm"].isEnabled)
        field.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + "5")
        app.buttons["editorJumpConfirm"].tap(); waitForPage(5, total: 6, in: app)
        let status = app.buttons["editorSaveStatus"]; XCTAssertTrue(status.waitForExistence(timeout: 5)); status.tap()
        XCTAssertTrue(app.buttons["Salva adesso"].waitForExistence(timeout: 5))
        app.buttons["Chiudi"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["pencilCanvas"].firstMatch.exists)
        app.buttons["editorFocus"].tap()
        XCTAssertFalse(app.buttons["editorPageCounter"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["editorNotebookSwitcher"].exists)
        app.buttons["editorFocus"].tap(); waitForPage(5, total: 6, in: app)
    }

    @MainActor func testNotebookTitleSwitcherOpensChangesAndClosesTabs() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorReturnToLibrary"].tap()
        // The desk dismisses onto the notebook overview, whose parent is the library.
        let back = app.navigationBars.buttons["Libreria"]
        XCTAssertTrue(back.waitForExistence(timeout: 5)); back.tap()
        let create = app.buttons["newNotebookButton"]; XCTAssertTrue(create.waitForExistence(timeout: 5)); create.tap()
        let name = app.textFields["notebookNameField"]; XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText("Secondo test"); app.buttons["saveNotebookButton"].tap()
        let notebook = app.buttons.matching(NSPredicate(format: "label == %@", "Secondo test")).firstMatch
        XCTAssertTrue(notebook.waitForExistence(timeout: 5)); notebook.tap()
        let open = app.buttons["openEditorButton"]; XCTAssertTrue(open.waitForExistence(timeout: 5)); open.tap()
        let switcher = app.buttons["editorNotebookSwitcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 10)); switcher.tap()
        let add = app.buttons["editorOpenNotebook"]; XCTAssertTrue(add.waitForExistence(timeout: 5)); add.tap()
        let first = app.buttons["Editor test"]; XCTAssertTrue(first.waitForExistence(timeout: 5)); first.tap()
        let twoTabs = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2 schede"), object: switcher)
        wait(for: [twoTabs], timeout: 10)
        XCTAssertTrue(switcher.label.contains("Editor test")); switcher.tap()
        let second = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "deskSelect-", "Secondo test")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5)); second.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Secondo test"), object: switcher)
        wait(for: [selected], timeout: 10)
        switcher.tap(); app.buttons["Chiudi scheda Editor test"].tap()
        let oneTab = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1 schede"), object: switcher)
        wait(for: [oneTab], timeout: 10)
        XCTAssertTrue(app.buttons["editorAddPage"].exists)
    }
    @MainActor
    func testFocusHidesToolbarAndFloatingButtonRestoresIt() {
        let app = XCUIApplication(); openEditor(app)
        let focus = app.buttons["editorFocus"]; XCTAssertTrue(focus.waitForExistence(timeout: 5))
        focus.tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["editorAddText"])
        wait(for: [hidden], timeout: 5)
        XCTAssertTrue(focus.exists); focus.tap()
        XCTAssertTrue(app.buttons["editorAddText"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testFocusEssentialToolsExpandCollapseAndFullToolbarReturns() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorFocus"].tap()
        let mini = app.buttons["editorMiniToolbar"]; XCTAssertTrue(mini.waitForExistence(timeout: 5)); mini.tap()
        XCTAssertTrue(app.buttons["focusTool-pen"].waitForExistence(timeout: 5))
        app.buttons["focusTool-marker"].tap(); XCTAssertFalse(app.buttons["editorAddText"].exists)
        mini.tap(); XCTAssertFalse(app.buttons["focusTool-pen"].exists)
        app.buttons["editorFocus"].tap(); XCTAssertTrue(app.buttons["editorAddText"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testFocusToolChangesKeepThirdPageInVerticalScrolling() throws {
        let device = XCUIDevice.shared, previous = device.orientation
        device.orientation = .landscapeLeft; defer { device.orientation = previous }
        let app = XCUIApplication(); openEditor(app)
        for number in 2...3 { app.buttons["editorAddPage"].tap(); waitForPage(number, total: number, in: app) }
        app.buttons["editorPageNavigation"].tap(); app.buttons["Scorrimento verticale"].tap()
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        // Only page three contains a rectangle. Verify the visible paper while
        // the page counter is hidden, before leaving focus can relayout it.
        app.buttons["editorInsertMenu"].tap(); app.buttons["Rettangolo"].tap()
        canvas.coordinate(withNormalizedOffset: .init(dx: 0.43, dy: 0.42)).press(forDuration: 0.05,
            thenDragTo: canvas.coordinate(withNormalizedOffset: .init(dx: 0.57, dy: 0.58)))
        app.buttons["tool-Penna"].tap()
        waitForPage(3, total: 3, in: app)
        let focus = app.buttons["editorFocus"]
        focus.tap()
        let mini = app.buttons["editorMiniToolbar"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5)); mini.tap()
        let pen = app.buttons["focusTool-pen"]
        XCTAssertTrue(pen.waitForExistence(timeout: 5))
        XCTAssertTrue(pen.isSelected)
        let frame = canvas.frame
        let area = frame.insetBy(dx: frame.width * 0.37, dy: frame.height * 0.32)
        let rectangle = try darkPixels(in: area, app: app)
        XCTAssertGreaterThan(rectangle, 100)
        var previousTool = pen
        for tool in ["marker", "eraser", "pen"] {
            let button = app.buttons["focusTool-\(tool)"]
            XCTAssertTrue(button.isHittable)
            button.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.15)).tap()
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)], timeout: 5)
            XCTAssertTrue(button.isSelected); XCTAssertFalse(previousTool.isSelected)
            previousTool = button
            XCTAssertFalse(app.buttons["editorPageCounter"].exists)
            XCTAssertGreaterThan(try darkPixels(in: area, app: app), rectangle / 2, "Third page lost after selecting \(tool)")
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "focus-vertical-third-page-after-tool-changes"; shot.lifetime = .keepAlways; add(shot)
        focus.tap()
        waitForPage(3, total: 3, in: app)
    }

    @MainActor
    func testMathWorkspaceExposesGeometryFavoritesWithoutLongActionsMenu() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorWorkspace"].tap(); app.buttons["Matematica"].tap(); app.buttons["Fine"].tap()
        XCTAssertTrue(app.buttons["tool-Righello"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tool-Linea"].exists); XCTAssertTrue(app.buttons["tool-Cerchio"].exists)
        app.buttons["tool-Freccia"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["pencilCanvas"].exists)
    }

    @MainActor
    func testGlobalSearchDistinguishesIdenticalTextByPageAndOpensThirdPage() {
        let device = XCUIDevice.shared, previous = device.orientation
        device.orientation = .landscapeLeft
        defer { device.orientation = previous }
        let app = XCUIApplication(); openEditor(app, appearance: "--ui-light")

        @MainActor func insertPhrase() {
            app.buttons["editorAddText"].tap()
            let input = app.textViews["pageTextInput"]
            XCTAssertTrue(input.waitForExistence(timeout: 8))
            input.tap(); input.typeText(" Energia cinetica")
            app.buttons["pageTextDone"].tap()
            app.buttons["tool-Penna"].tap()
        }

        // Skip page 2 so the second result cannot use its list position as the page number.
        for page in 2...3 {
            app.buttons["editorAddPage"].tap()
            waitForPage(page, total: page, in: app)
        }
        insertPhrase()
        // The editor reopens the most recently edited page. Edit page 1 last so
        // only following the search result can bring the editor back to page 3.
        for page in [2, 1] {
            app.buttons["editorPreviousPage"].tap()
            waitForPage(page, total: 3, in: app)
        }
        insertPhrase()
        waitForPage(1, total: 3, in: app)
        app.buttons["editorReturnToLibrary"].tap()
        let back = app.navigationBars.buttons["Libreria"]
        XCTAssertTrue(back.waitForExistence(timeout: 5)); back.tap()
        XCTAssertTrue(app.buttons["newNotebookButton"].waitForExistence(timeout: 10))
        let sidebarItem = app.buttons["newFolderButton"].firstMatch
        if !sidebarItem.waitForExistence(timeout: 3) || !sidebarItem.isHittable {
            let sidebar = app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label == %@", "ToggleSidebar", "Mostra barra laterale")).firstMatch
            XCTAssertTrue(sidebar.waitForExistence(timeout: 5)); sidebar.tap()
        }
        let search = app.buttons["libraryGlobalSearch"].firstMatch
        if !search.waitForExistence(timeout: 3) || !search.isHittable { sidebarItem.swipeUp() }
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap()
        let field = app.searchFields.matching(NSPredicate(format: "placeholderValue == %@", "Tutti i quaderni")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8)); field.tap(); field.typeText("energia\n")

        let first = app.buttons["globalSearchHit-0"], second = app.buttons["globalSearchHit-1"]
        for (result, location) in [(first, "Pagina 1 · Testo"), (second, "Pagina 3 · Testo")] {
            XCTAssertTrue(result.waitForExistence(timeout: 10))
            let label = result.label
            XCTAssertTrue(label.contains("Editor test"), label)
            XCTAssertTrue(label.localizedCaseInsensitiveContains("Energia cinetica"), label)
            XCTAssertTrue(label.contains(location), label)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "global-search-identical-text-pages-1-and-3"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(second.isHittable); second.tap()
        waitForPage(3, total: 3, in: app)
    }

    @MainActor
    func testNotebookSearchFiltersAndReplacesOldResults() {
        let app = XCUIApplication(); openEditor(app, appearance: "--ui-dark")
        app.buttons["editorAddText"].tap()
        let input = app.textViews["pageTextInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap(); input.typeText(" Energia cinetica")
        app.buttons["pageTextDone"].tap()
        app.buttons["tool-Penna"].tap()
        app.buttons["Azioni"].firstMatch.tap()
        let document = app.buttons["Documento"].firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 8)); document.tap()
        let search = app.buttons["Cerca nel documento"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8)); search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8)); field.tap(); field.typeText("energia")
        let result = app.buttons["documentSearchHit-0"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertTrue(result.label.localizedCaseInsensitiveContains("cinetica"))
        XCTAssertTrue(result.label.contains("Pagina 1 · Testo"), result.label)
        let filter = app.buttons["documentSearchFilter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 8)); filter.tap()
        let pdf = app.buttons["PDF"].firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 8)); pdf.tap()
        let reset = app.buttons["documentSearchClearFilter"]
        XCTAssertTrue(reset.waitForExistence(timeout: 8)); XCTAssertFalse(result.exists)
        reset.tap(); XCTAssertTrue(result.waitForExistence(timeout: 8))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "notebook-search-filter"; shot.lifetime = .keepAlways; add(shot)
        field.tap(); field.typeText("zzzz")
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: result)], timeout: 8)
    }

    @MainActor
    func testQuickTextEditUndoRedoAndAccessibleTools() {
        let app = XCUIApplication(); openEditor(app)
        XCTAssertTrue(app.buttons["tool-Penna"].exists); XCTAssertTrue(app.buttons["tool-Oggetti"].exists)
        app.buttons["editorAddText"].tap()
        let text = app.textViews["pageTextInput"]; XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap(); text.typeText(" Nota dal test")
        app.buttons["pageTextDone"].tap()
        let undo = app.buttons["quickUndo"]; XCTAssertTrue(undo.waitForExistence(timeout: 5)); XCTAssertTrue(undo.isEnabled); undo.tap()
        let redo = app.buttons["quickRedo"]; XCTAssertTrue(redo.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: redo)
        wait(for: [ready], timeout: 5); redo.tap()
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor
    func testSceneRestoresTheOpenNotebookAfterProcessRelaunch() {
        let app = XCUIApplication(); openEditor(app)
        XCTAssertTrue(app.descendants(matching: .any)["pencilCanvas"].waitForExistence(timeout: 10))
        app.terminate(); app.launchArguments = ["--ui-testing"]; app.launch()
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); screenshot.lifetime = .keepAlways; add(screenshot)
        XCTAssertTrue(app.buttons["editorAddText"].waitForExistence(timeout: 15))
    }
    @MainActor
    func testLensInspectorOpensAndClosesWithoutReplacingTheWritingCanvas() {
        let app = XCUIApplication(); openEditor(app)
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5)); let original = canvas.frame
        app.buttons["editorLens"].tap()
        let chat = app.buttons["lensOpenChat"]; XCTAssertTrue(chat.waitForExistence(timeout: 5)); chat.tap()
        XCTAssertTrue(app.descendants(matching: .any)["lensPanelTitle"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(canvas.exists); XCTAssertGreaterThan(canvas.frame.width, 0)
        app.buttons["closeStudyInspector"].tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in abs(canvas.frame.width - original.width) <= 2 }, object: canvas)
        wait(for: [restored], timeout: 5)
        app.buttons["lensExit"].tap(); XCTAssertFalse(app.buttons["lensOpenChat"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["editorAddText"].exists)
    }
    @MainActor
    func testLensBarSitsUnderTheToolbarAndOpensTheNotesBesideThePage() {
        let app = XCUIApplication(); openEditor(app)
        let canvas = app.descendants(matching: .any)["pencilCanvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        app.buttons["editorLens"].tap()
        let notes = app.buttons["lensNotes"]; XCTAssertTrue(notes.waitForExistence(timeout: 5))
        // The Lens commands stay in the top part of the writing area, not over the middle of the page.
        XCTAssertLessThan(notes.frame.midY, canvas.frame.minY + canvas.frame.height * 0.3)
        notes.tap()
        XCTAssertTrue(app.descendants(matching: .any)["lensTabs"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Nessuna nota della Lente"].waitForExistence(timeout: 5))
        XCTAssertTrue(canvas.exists); XCTAssertGreaterThan(canvas.frame.width, 0)
        app.buttons["closeStudyInspector"].tap()
        app.buttons["lensExit"].tap(); XCTAssertFalse(app.buttons["lensNotes"].waitForExistence(timeout: 2))
    }
    @MainActor
    func testWorkspaceProvidesNativePenKindsAndEraserSettings() {
        let app = XCUIApplication(); openEditor(app)
        app.buttons["editorWorkspace"].tap()
        let options = app.buttons["Penne, preset e gomma"]
        let list = app.collectionViews["workspaceList"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        for _ in 0..<12 {
            if options.exists && options.isHittable && list.frame.insetBy(dx: 12, dy: 110).contains(options.frame) { break }
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78)).press(forDuration: 0.05,
                thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)))
        }
        XCTAssertTrue(options.waitForExistence(timeout: 5)); XCTAssertTrue(options.isHittable); options.tap()
        let kind = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Tipo")).firstMatch
        XCTAssertTrue(kind.waitForExistence(timeout: 5)); kind.tap()
        let fountain = app.buttons["Stilografica"]
        if fountain.waitForExistence(timeout: 3) { fountain.tap() }
        else { app.staticTexts["Stilografica"].tap() }
        XCTAssertTrue(app.switches["Solo evidenziatore"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Torna alla penna dopo aver cancellato"].exists)
    }
}
