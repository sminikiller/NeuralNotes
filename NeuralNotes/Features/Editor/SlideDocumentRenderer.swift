import Foundation
import WebKit
import PDFKit
import SwiftUI
import CryptoKit

/// The bundled DeckCraft engine renders each original slide into a separate PDF
/// page. WebKit runs the local module; its Office viewer and printer are unused.
@MainActor
struct SlideDocumentRenderer: UIViewRepresentable {
    let source: URL
    let showAnimatedObjects: Bool
    let finish: (Result<URL, Error>) -> Void

    nonisolated static func cachedFile(for url: URL, showAnimatedObjects: Bool) -> URL? {
        var source = url
        source.removeAllCachedResourceValues()
        guard let metadata = try? source.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = metadata.contentModificationDate, let size = metadata.fileSize else { return nil }
        // A provider can replace the deck without changing the displayed date
        // or byte count. Include the file identity and ZIP directory tail (which
        // contains the member checksums), without reading the whole deck.
        guard (1...96 * 1024 * 1024).contains(size),
              let handle = try? FileHandle(forReadingFrom: source) else { return nil }
        defer { try? handle.close() }
        let length = min(size, 64 * 1024)
        do { try handle.seek(toOffset: UInt64(size - length)) } catch { return nil }
        guard let tail = try? handle.read(upToCount: length), tail.count == length else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        let identity = (attributes?[.systemFileNumber] as? NSNumber)?.stringValue ?? ""
        let key = "deckcraft-0.20.0-v3|\(url.absoluteString)|\(identity)|\(date.timeIntervalSince1970)|\(size)|\(showAnimatedObjects)"
        var hash = SHA256()
        hash.update(data: Data(key.utf8))
        hash.update(data: tail)
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return FileManager.default.temporaryDirectory.appendingPathComponent("slides-" + digest + ".pdf")
    }

    static func validCachedFile(for url: URL, showAnimatedObjects: Bool) async -> URL? {
        await Conversion(source: url, showAnimatedObjects: showAnimatedObjects).lookup()
    }

    func makeCoordinator() -> Coordinator { Coordinator(source: source, showAnimatedObjects: showAnimatedObjects, finish: finish) }
    func makeUIView(context: Context) -> WKWebView {
        Self.makeWebView(coordinator: context.coordinator)
    }

    static func makeWebView(coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.navigationDelegate = coordinator
        browser.isUserInteractionEnabled = false
        browser.loadHTMLString("<!doctype html><meta charset=utf-8>", baseURL: nil)
        return browser
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.cancel()
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let source: URL
        private let showAnimatedObjects: Bool
        private let finish: (Result<URL, Error>) -> Void
        private var task: Task<Void, Never>?
        private var completed = false

        init(source: URL, showAnimatedObjects: Bool, finish: @escaping (Result<URL, Error>) -> Void) {
            self.source = source; self.showAnimatedObjects = showAnimatedObjects; self.finish = finish
        }

        func cancel() { completed = true; task?.cancel(); task = nil }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard task == nil, !completed else { return }
            task = Task {
                do { complete(.success(try await render(in: webView))) }
                catch is CancellationError {}
                catch { complete(.failure(error)) }
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            complete(.failure(RenderFailure.conversion))
            task?.cancel()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            complete(.failure(error))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            complete(.failure(error))
        }

        private func complete(_ result: Result<URL, Error>) {
            guard !completed else { return }
            completed = true
            finish(result)
        }

        private func render(in web: WKWebView) async throws -> URL {
            let worker = Conversion(source: source, showAnimatedObjects: showAnimatedObjects)
            if let cached = await worker.lookup() { return cached }
            try Task.checkCancellation()
            guard let engine = appResourceBundle.url(forResource: "presentation-renderer", withExtension: "wasm") else {
                throw RenderFailure.conversion
            }
            let world = WKContentWorld.defaultClient
            let moduleSize = try await worker.open(engine)
            _ = try await web.callAsyncJavaScript(
                "globalThis.moduleBytes = new Uint8Array(size);",
                arguments: ["size": moduleSize], in: nil, contentWorld: world)
            try await upload(in: web, worker: worker, size: moduleSize, isModule: true)
            let size = try await worker.open(source)
            let loaded = try await web.callAsyncJavaScript(
                """
                globalThis.renderer = (await WebAssembly.instantiate(moduleBytes, {})).instance.exports;
                globalThis.moduleBytes = null;
                globalThis.inputPointer = renderer.reserve_input(size);
                return inputPointer;
                """,
                arguments: ["size": size], in: nil, contentWorld: world)
            guard let pointer = loaded as? Int, pointer > 0 else { throw RenderFailure.conversion }
            try await upload(in: web, worker: worker, size: size, isModule: false)

            try Task.checkCancellation()
            let prepared = try await web.callAsyncJavaScript(
                "return renderer.prepare(opening);",
                arguments: ["opening": showAnimatedObjects ? 0 : 1], in: nil, contentWorld: world)
            guard let slides = prepared as? Int, slides > 0 else { throw RenderFailure.conversion }

            for start in stride(from: 0, to: slides, by: 12) {
                try Task.checkCancellation()
                let count = min(12, slides - start)
                try await renderBatch(in: web, worker: worker, start: start, count: count)
            }
            return try await worker.finish(slides: slides)
        }

        // Bound each message, including the 15 MB module itself. Decode into
        // the final buffer, without an intermediate array of boxed JS numbers.
        private func upload(in web: WKWebView, worker: Conversion, size: Int, isModule: Bool) async throws {
            var offset = 0
            while offset < size {
                let chunk = try await worker.nextChunk(remaining: size - offset)
                _ = try await web.callAsyncJavaScript(
                    """
                    const target = isModule ? moduleBytes.subarray(offset, offset + length)
                                            : new Uint8Array(renderer.memory.buffer, inputPointer + offset, length);
                    if (typeof target.setFromBase64 === "function") {
                        if (target.setFromBase64(chunk).written !== length) throw new Error("Incomplete input");
                    } else {
                        const raw = atob(chunk);
                        if (raw.length !== length) throw new Error("Incomplete input");
                        for (let i = 0; i < length; i++) target[i] = raw.charCodeAt(i);
                    }
                    """,
                    arguments: ["chunk": chunk.encoded, "offset": offset, "length": chunk.count, "isModule": isModule],
                    in: nil, contentWorld: .defaultClient)
                offset += chunk.count
            }
        }

        private func renderBatch(in web: WKWebView, worker: Conversion, start: Int, count: Int) async throws {
            let world = WKContentWorld.defaultClient
            let rendered = try await web.callAsyncJavaScript(
                "return renderer.render(start, count);",
                arguments: ["start": start, "count": count], in: nil, contentWorld: world)
            guard let length = rendered as? Int, (1...96 * 1024 * 1024).contains(length) else {
                throw RenderFailure.conversion
            }
            let chunkSize = 256 * 1024
            for offset in stride(from: 0, to: length, by: chunkSize) {
                try Task.checkCancellation()
                let size = min(chunkSize, length - offset)
                let value = try await web.callAsyncJavaScript(
                    """
                    const bytes = new Uint8Array(renderer.memory.buffer, renderer.output_pointer() + offset, size);
                    if (typeof bytes.toBase64 === "function") return bytes.toBase64();
                    let text = "";
                    for (let i = 0; i < bytes.length; i += 8192) {
                        text += String.fromCharCode(...bytes.subarray(i, i + 8192));
                    }
                    return btoa(text);
                    """,
                    arguments: ["offset": offset, "size": size], in: nil, contentWorld: world)
                guard let base64 = value as? String else { throw RenderFailure.conversion }
                try await worker.append(base64, size: size, offset: offset, length: length)
            }
            try await worker.addPages(start: start, count: count)
        }
    }

    // One conversion owns its file handles and PDFKit graph. Only bounded
    // strings and the final URL cross the boundary to WebKit and the editor.
    actor Conversion {
        private let source: URL
        private let showAnimatedObjects: Bool
        private var cache: URL?
        private var input: FileHandle?
        private var batch = Data()
        private lazy var document = PDFDocument()
        private lazy var outline = PDFOutline()
        private var parts: [PDFDocument] = []

        init(source: URL, showAnimatedObjects: Bool) {
            self.source = source; self.showAnimatedObjects = showAnimatedObjects
        }

        deinit { try? input?.close() }

        func lookup() -> URL? {
            cache = SlideDocumentRenderer.cachedFile(for: source, showAnimatedObjects: showAnimatedObjects)
            guard !Task.isCancelled, let cache, readable(cache) else { return nil }
            return cache
        }

        private func readable(_ url: URL, expecting count: Int? = nil) -> Bool {
            guard FileManager.default.fileExists(atPath: url.path),
                  let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0,
                  count == nil || count == pdf.pageCount else { return false }
            // This renderer writes one top-level outline entry per slide.
            // A readable PDF without the complete slide list is not a cache hit.
            guard count != nil || pdf.outlineRoot?.numberOfChildren == pdf.pageCount else { return false }
            return pdf.page(at: 0) != nil && pdf.page(at: pdf.pageCount - 1) != nil
        }

        func open(_ file: URL) throws -> Int {
            try Task.checkCancellation()
            var file = file
            file.removeAllCachedResourceValues()
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard (1...96 * 1024 * 1024).contains(size) else { throw RenderFailure.fileSize }
            input = try FileHandle(forReadingFrom: file)
            return size
        }

        func nextChunk(remaining: Int) throws -> (encoded: String, count: Int) {
            try Task.checkCancellation()
            guard let input, let chunk = try input.read(upToCount: min(256 * 1024, remaining)), !chunk.isEmpty else {
                throw RenderFailure.conversion
            }
            if chunk.count == remaining { try input.close(); self.input = nil }
            return (chunk.base64EncodedString(), chunk.count)
        }

        func append(_ encoded: String, size: Int, offset: Int, length: Int) throws {
            try Task.checkCancellation()
            guard batch.count == offset, let bytes = Data(base64Encoded: encoded), bytes.count == size else {
                throw RenderFailure.conversion
            }
            if offset == 0 { batch.reserveCapacity(length) }
            batch.append(bytes)
        }

        func addPages(start: Int, count: Int) throws {
            try Task.checkCancellation()
            guard let part = PDFDocument(data: batch), part.pageCount == count else { throw RenderFailure.conversion }
            batch = Data()
            parts.append(part)
            let pages = (0..<count).compactMap { part.page(at: $0) }
            guard pages.count == count else { throw RenderFailure.conversion }
            let titles = (0..<count).map { part.outlineRoot?.child(at: $0)?.label }
            for (index, page) in pages.enumerated() {
                document.insert(page, at: start + index)
                let item = PDFOutline()
                item.label = titles[index] ?? "Slide \(start + index + 1)"
                item.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .cropBox).maxY))
                outline.insertChild(item, at: start + index)
            }
        }

        func finish(slides: Int) throws -> URL {
            try Task.checkCancellation()
            document.outlineRoot = outline
            let manager = FileManager.default
            let temporary = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            var keep = false
            defer { if !keep { try? manager.removeItem(at: temporary) } }
            guard document.write(to: temporary), readable(temporary, expecting: slides) else { throw RenderFailure.conversion }
            try Task.checkCancellation()
            // A file provider may have delivered a newer version while WebKit
            // was rendering. Never publish old bytes under that version's key.
            guard cache == SlideDocumentRenderer.cachedFile(for: source, showAnimatedObjects: showAnimatedObjects) else {
                throw RenderFailure.sourceChanged
            }
            if let cache {
                do {
                    if manager.fileExists(atPath: cache.path) {
                        if readable(cache, expecting: slides) { return cache }
                        _ = try manager.replaceItemAt(cache, withItemAt: temporary)
                    } else {
                        try manager.moveItem(at: temporary, to: cache)
                    }
                    return cache
                } catch {
                    if readable(cache, expecting: slides) { return cache }
                    guard manager.fileExists(atPath: temporary.path) else { throw error }
                }
            }
            keep = true
            return temporary
        }
    }

    private enum RenderFailure: LocalizedError {
        case fileSize, conversion, sourceChanged
        var errorDescription: String? {
            switch self {
            case .fileSize: return "Il motore di studio supporta presentazioni fino a 96 MB."
            case .conversion: return "Il motore di studio non ha potuto elaborare questa presentazione."
            case .sourceChanged: return "La presentazione è stata modificata durante la conversione. Riaprila da File."
            }
        }
    }
}
