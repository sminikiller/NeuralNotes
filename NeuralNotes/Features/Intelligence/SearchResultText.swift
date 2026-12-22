import SwiftUI
import NeuralNotesCore

struct SearchResultText: View {
    let text: String
    let query: String
    private var highlighted: AttributedString {
        let snippet: String
        if !query.isEmpty, let match = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) {
            let start = text.index(match.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
            let end = text.index(match.upperBound, offsetBy: 180, limitedBy: text.endIndex) ?? text.endIndex
            snippet = (start == text.startIndex ? "" : "…") + text[start..<end] + (end == text.endIndex ? "" : "…")
        } else { snippet = String(text.prefix(260)) }
        var value = AttributedString(snippet)
        if !query.isEmpty, let range = value.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) {
            value[range].backgroundColor = .yellow.opacity(0.7); value[range].foregroundColor = .black
        }; return value
    }
    var body: some View { Text(highlighted).lineLimit(4).foregroundStyle(.primary) }
}

extension LibrarySearchResult {
    var locationDescription: String {
        var parts: [String] = []
        if let pageNumber { parts.append("Pagina \(pageNumber)") }
        if let seconds = chunk.reference.seconds {
            parts.append("Audio · \(TranscriptText.clock(seconds))")
        } else if let kind = chunk.kind { parts.append(kind.title) }
        if let positionOnPage { parts.append("Risultato \(positionOnPage)") }
        if let hiddenLayer { parts.append("Livello nascosto «\(hiddenLayer)»") }
        return parts.isEmpty ? "Documento" : parts.joined(separator: " · ")
    }
}

struct SearchResultRow: View {
    let result: LibrarySearchResult
    let query: String
    var notebook: String? = nil
    let navigate: () -> Void

    @ViewBuilder var body: some View {
        let reference = result.chunk.reference
        if result.chunk.kind == .glossary, reference.pageID == nil, reference.audioSessionID == nil {
            // A manually created definition has no source to jump to.
            NavigationLink {
                ScrollView {
                    Text(result.chunk.text).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled).padding()
                }.navigationTitle("Glossario").navigationBarTitleDisplayMode(.inline)
            } label: { label }
        } else {
            Button(action: navigate) { label }
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let notebook { Text(notebook).font(.headline) }
            SearchResultText(text: result.chunk.text, query: query)
            // The default secondary style inherits the button tint, making
            // page numbers and timestamps too pale to distinguish on white.
            Text(result.locationDescription)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(uiColor: .label))
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}
