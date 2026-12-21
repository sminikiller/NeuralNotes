#if DEBUG
import UIKit
import PencilKit
import NeuralNotesCore

/// Only installed behind both UI-test flags in AppController's isolated store.
@MainActor
enum PDFRenderUITestFixture {
    static func install(repository: SwiftDataLibraryRepository, documents: NativeDocumentStore) throws {
        let notebook = try repository.createNotebook(title: "PDF performance test", folderID: nil, cover: .lagoon)
        let package = documents.packageURL(for: notebook.documentID), file = "attachments/render-fixture.pdf"
        if ProcessInfo.processInfo.arguments.contains("--ui-external-snippet") {
            try installExternalClip(in: package, url: package.appendingPathComponent(file), documentID: notebook.documentID,
                                    manifest: documents.read(documentID: notebook.documentID, notebookID: notebook.id))
            return
        }
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800)).writePDF(to: package.appendingPathComponent(file)) { output in
            for number in 1...6 {
                output.beginPage()
                ("Energia conservata pagina \(number)" as NSString).draw(at: CGPoint(x: 40, y: 250), withAttributes: [.font: UIFont.systemFont(ofSize: 22), .foregroundColor: UIColor.black])
                output.cgContext.setStrokeColor(UIColor.lightGray.cgColor); output.cgContext.setLineWidth(0.3)
                for i in 0..<1800 {
                    let y = CGFloat(i % 380) + 360
                    output.cgContext.move(to: CGPoint(x: CGFloat(i % 40) + 30, y: y))
                    output.cgContext.addLine(to: CGPoint(x: 560, y: y + 3)); output.cgContext.strokePath()
                }
                if number == 4, ProcessInfo.processInfo.arguments.contains("--ui-pdf-snippet-pixels") {
                    output.cgContext.setFillColor(UIColor.yellow.cgColor)
                    output.cgContext.fill(CGRect(x: 45, y: 120, width: 250, height: 560))
                    output.cgContext.setFillColor(UIColor.blue.cgColor)
                    output.cgContext.fill(CGRect(x: 305, y: 120, width: 250, height: 560))
                }
            }
        }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var pages: [PageSnapshot] = []
        for i in 0..<6 {
            var page = PageSnapshot(); page.width = 600; page.height = 800; page.paper = .plain
            page.pdfFile = file; page.pdfIndex = i
            try encoder.encode(page).write(to: package.appendingPathComponent("pages/\(page.id.uuidString).json"), options: .atomic)
            pages.append(page)
        }
        var manifest = try documents.read(documentID: notebook.documentID, notebookID: notebook.id)
        manifest.pageIDs = pages.map(\.id)
        try encoder.encode(manifest).write(to: package.appendingPathComponent("manifest.json"), options: .atomic)
    }

    /// The reference is opened through a Files bookmark, independently of
    /// notebook pages. Only page 170 contains the two-colour target.
    private static func installExternalClip(in package: URL, url: URL, documentID: UUID, manifest: DocumentManifest) throws {
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800)).writePDF(to: url) { output in
            for number in 1...240 {
                output.beginPage()
                ("Lezione \(number)" as NSString).draw(at: CGPoint(x: 20, y: 12), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
                if number == 170 {
                    output.cgContext.setFillColor(UIColor.yellow.cgColor)
                    output.cgContext.fill(CGRect(x: 10, y: 60, width: 290, height: 700))
                    output.cgContext.setFillColor(UIColor.blue.cgColor)
                    output.cgContext.fill(CGRect(x: 300, y: 60, width: 290, height: 700))
                }
            }
        }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        StudyReadingPosition(file: url.absoluteString, bookmark: bookmark, index: 169).save(documentID)
        var page = PageSnapshot()
        page.paper = .ruled
        let imageFile = "images/\(UUID()).png"
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: 3200, height: 1800), format: format).image {
            UIColor.darkGray.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 3200, height: 1800))
        }
        guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: package.appendingPathComponent(imageFile))
        var photo = ImageElement(file: imageFile, width: 160, height: 90)
        photo.x = 48; photo.y = 96; photo.photoEnhanced = true
        page.images = [photo]; page.aboveInkObjects = [photo.id]
        var title = TextElement(text: "Appunti della lezione")
        title.x = 224; title.y = 118
        page.texts = [title]
        let strokes = (0..<80).map { i -> PKStroke in
            let x = 56 + CGFloat(i % 20) * 32, y = 832 + CGFloat(i / 20) * 32
            let points = [0, 1, 2].map { n in
                PKStrokePoint(location: CGPoint(x: x + CGFloat(n) * 12, y: y + (n == 1 ? 12 : 0)),
                              timeOffset: Double(n) / 30, size: CGSize(width: 3, height: 3),
                              opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }
        let drawingFile = "drawings/\(page.id)-\(UUID()).drawing"
        try PKDrawing(strokes: strokes).dataRepresentation().write(to: package.appendingPathComponent(drawingFile))
        page.drawingFile = drawingFile
        var index = manifest; index.pageIDs = [page.id]
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(page).write(to: package.appendingPathComponent("pages/\(page.id).json"), options: .atomic)
        try encoder.encode(index).write(to: package.appendingPathComponent("manifest.json"), options: .atomic)
    }
}
#endif
