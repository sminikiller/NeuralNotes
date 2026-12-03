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

    static func cachedFile(for url: URL, showAnimatedObjects: Bool) -> URL? {
        guard let metadata = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = metadata.contentModificationDate, let size = metadata.fileSize else { return nil }
        let key = "deckcraft-0.20.0-v2|\(url.absoluteString)|\(date.timeIntervalSince1970)|\(size)|\(showAnimatedObjects)"
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.temporaryDirectory.appendingPathComponent("slides-" + digest + ".pdf")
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

        private func complete(_ result: Result<URL, Error>) {
            guard !completed else { return }
            completed = true
            finish(result)
        }

        private func render(in web: WKWebView) async throws -> URL {
            guard let engine = appResourceBundle.url(forResource: "presentation-renderer", withExtension: "wasm") else {
                throw RenderFailure.conversion
            }
            let module = try Data(contentsOf: engine, options: .mappedIfSafe)
            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard (1...96 * 1024 * 1024).contains(size) else { throw RenderFailure.fileSize }
            let world = WKContentWorld.defaultClient
            let loaded = try await web.callAsyncJavaScript(
                """
                const bytes = Uint8Array.from(atob(module), c => c.charCodeAt(0));
                globalThis.renderer = (await WebAssembly.instantiate(bytes, {})).instance.exports;
                globalThis.inputPointer = renderer.reserve_input(size);
                return inputPointer;
                """,
                arguments: ["module": module.base64EncodedString(), "size": size], in: nil, contentWorld: world)
            guard let pointer = loaded as? Int, pointer > 0 else { throw RenderFailure.conversion }

            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let chunkSize = 256 * 1024
            var offset = 0
            while offset < size {
                try Task.checkCancellation()
                guard let chunk = try input.read(upToCount: min(chunkSize, size - offset)), !chunk.isEmpty else {
                    throw RenderFailure.conversion
                }
                _ = try await web.callAsyncJavaScript(
                    """
                    const bytes = Uint8Array.from(atob(chunk), c => c.charCodeAt(0));
                    new Uint8Array(renderer.memory.buffer, inputPointer + offset, bytes.length).set(bytes);
                    """,
                    arguments: ["chunk": chunk.base64EncodedString(), "offset": offset], in: nil, contentWorld: world)
                offset += chunk.count
            }

            try Task.checkCancellation()
            let prepared = try await web.callAsyncJavaScript(
                "return renderer.prepare(opening);",
                arguments: ["opening": showAnimatedObjects ? 0 : 1], in: nil, contentWorld: world)
            guard let slides = prepared as? Int, slides > 0 else { throw RenderFailure.conversion }

            let document = PDFDocument()
            let outline = PDFOutline()
            var parts: [PDFDocument] = []
            for start in stride(from: 0, to: slides, by: 12) {
                try Task.checkCancellation()
                let count = min(12, slides - start)
                let data = try await renderBatch(in: web, start: start, count: count)
                guard let part = PDFDocument(data: data), part.pageCount == count else { throw RenderFailure.conversion }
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
            document.outlineRoot = outline
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            var keep = false
            defer { if !keep { try? FileManager.default.removeItem(at: temporary) } }
            try Task.checkCancellation()
            guard withExtendedLifetime(parts, { document.write(to: temporary) }) else { throw RenderFailure.conversion }
            guard PDFDocument(url: temporary)?.pageCount == slides else { throw RenderFailure.conversion }
            if let cached = SlideDocumentRenderer.cachedFile(for: source, showAnimatedObjects: showAnimatedObjects) {
                let manager = FileManager.default
                do { try manager.moveItem(at: temporary, to: cached) }
                catch where manager.fileExists(atPath: cached.path) { /* Another reader prepared it. */ }
                return cached
            }
            keep = true
            return temporary
        }
        private func renderBatch(in web: WKWebView, start: Int, count: Int) async throws -> Data {
            let world = WKContentWorld.defaultClient
            let rendered = try await web.callAsyncJavaScript(
                "return renderer.render(start, count);",
                arguments: ["start": start, "count": count], in: nil, contentWorld: world)
            guard let length = rendered as? Int, (1...96 * 1024 * 1024).contains(length) else {
                throw RenderFailure.conversion
            }
            let chunkSize = 256 * 1024
            var data = Data()
            data.reserveCapacity(length)
            for offset in stride(from: 0, to: length, by: chunkSize) {
                try Task.checkCancellation()
                let size = min(chunkSize, length - offset)
                let value = try await web.callAsyncJavaScript(
                    """
                    const bytes = new Uint8Array(renderer.memory.buffer, renderer.output_pointer() + offset, size);
                    let text = "";
                    for (let i = 0; i < bytes.length; i += 8192) {
                        text += String.fromCharCode(...bytes.subarray(i, i + 8192));
                    }
                    return btoa(text);
                    """,
                    arguments: ["offset": offset, "size": size], in: nil, contentWorld: world)
                guard let base64 = value as? String, let bytes = Data(base64Encoded: base64), bytes.count == size else {
                    throw RenderFailure.conversion
                }
                data.append(bytes)
            }
            return data
        }
    }

    private enum RenderFailure: LocalizedError {
        case fileSize, conversion
        var errorDescription: String? {
            switch self {
            case .fileSize: return "Il motore di studio supporta presentazioni fino a 96 MB."
            case .conversion: return "Il motore di studio non ha potuto elaborare questa presentazione."
            }
        }
    }
}
