import SwiftUI
import PencilKit
import NeuralNotesCore

/// Only the last unfinished gesture can be recovered. An OCR callback may
/// offer a preview but it must never commit a late edit by itself.
struct MarkerRecovery: Identifiable {
    let id = UUID()
    let pageID: UUID
    let layerID: UUID?
    let trace: [CGPoint]
    let index: PageWordIndex
    enum State: Equatable {
        case reading
        case ready(String)
        case missed
    }
    var state: State = .reading
}

@MainActor
extension EditorViewModel {
    func offerMarkerRecovery(_ trace: [CGPoint], index: PageWordIndex) {
        guard wordHighlightEnabled, let page, !trace.isEmpty, canEditActiveLayer else { return }
        markerRecovery = MarkerRecovery(pageID: page.id, layerID: activeLayerID, trace: trace, index: index)
        if page.pdfFile != nil || !page.images.isEmpty || !canvas.drawing.strokes.isEmpty {
            index.prepare(page, model: self)
        }
        refreshMarkerRecovery(index)
    }

    private func recoveredSelection(_ request: MarkerRecovery) -> (words: [PageWord], indices: [Int])? {
        guard let page, page.id == request.pageID, activeLayerID == request.layerID,
              hasLease, wordHighlightEnabled, canEditActiveLayer, !interactionBusy, !loading, !navigating else { return nil }
        return PageWords.selection(trace: request.trace, groups: request.index.groups(for: page))
    }

    func refreshMarkerRecovery(_ index: PageWordIndex) {
        guard let request = markerRecovery, request.index === index, request.state == .reading, let page, page.id == request.pageID,
              !index.isPreparing(page) else { return }
        if let match = recoveredSelection(request), let first = match.indices.first {
            let prefix = String(match.words[first].text.prefix(24))
            markerRecovery?.state = .ready(prefix + (match.indices.count > 1 || match.words[first].text.count > 24 ? "…" : ""))
        } else {
            markerRecovery?.state = .missed
        }
    }

    func acceptMarkerRecovery(_ id: UUID) {
        guard let request = markerRecovery, request.id == id, case .ready = request.state else { return }
        markerRecovery = nil
        guard let selection = recoveredSelection(request) else { return }
        highlightWords(selection)
    }

    func switchToFreehand(_ id: UUID) {
        guard let request = markerRecovery, request.id == id,
              request.pageID == page?.id, wordHighlightEnabled, !interactionBusy else { return }
        markerRecovery = nil
        editWriting { $0.markerMode = .freehand; $0.markerSnapWords = false }
    }

    var markerWidth: Double { writingOptions.markerWidth ?? max(1, min(80, thickness * 5)) }
    var wordHighlightEnabled: Bool { tool == .marker && !rulerActive && !protractorActive && writingOptions.effectiveMarkerMode == .words }
    var markerWordsActive: Bool {
        wordHighlightEnabled && page.map { !PageWordIndex.shared.groups(for: $0).isEmpty } == true
    }
    var markerCustomInput: Bool {
        tool == .marker && !rulerActive && !protractorActive
    }
    func prepareMarkerWords() {
        guard wordHighlightEnabled || (tool == .marker && writingOptions.effectiveMarkerMode == .rectangle && writingOptions.rectangleSnapLines == true), let page else { return }
        if page.pdfFile != nil || !page.images.isEmpty || !canvas.drawing.strokes.isEmpty { PageWordIndex.shared.prepare(page, model: self) }
    }
    func highlightWords(_ selection: (words: [PageWord], indices: [Int])) {
        guard hasLease, !loading, !navigating, !hasActiveStroke, canEditActiveLayer, var value = page else { return }
        do {
            let previous = value.pdfMarkups ?? []
            let marks = try WordHighlights.appending(words: selection.words, indices: selection.indices, to: previous,
                color: InkColor(ink), width: value.width, height: value.height, opacity: writingOptions.effectiveMarkerOpacity,
                pageID: value.id, layerID: activeLayerID)
            guard marks != previous else { status = "Parole già evidenziate"; return }
            let before = captureEdit()
            value.pdfMarkups = marks; try PageValidation.validate(value); page = value
            recordEdit(before, label: "Evidenzia parole"); drawingChanged(preservingRecognizedWords: true, markupOnly: true)
        } catch { self.error = error.localizedDescription }
    }
    func chooseMarkerWidth(_ value: Double) {
        guard value.isFinite, (1...80).contains(value) else { return }
        editWriting {
            $0.markerWidth = value
            var widths = $0.markerRecentWidths ?? []; widths.removeAll { abs($0 - value) < 0.01 }; widths.insert(value, at: 0)
            $0.markerRecentWidths = Array(widths.prefix(3))
        }
    }
}

@MainActor
struct MarkerRecoveryBar: View {
    let model: EditorViewModel
    let request: MarkerRecovery

    var body: some View {
        HStack(spacing: 10) {
            switch request.state {
            case .reading:
                ProgressView().controlSize(.small)
                Text("Cerco le parole…")
            case .ready(let word):
                Button { model.acceptMarkerRecovery(request.id) } label: {
                    Label("Evidenzia «\(word)»", systemImage: "highlighter").lineLimit(1)
                }.accessibilityIdentifier("recoverWordHighlight")
            case .missed:
                Text("Nessuna parola").foregroundStyle(.secondary)
                Button("Tratto libero") { model.switchToFreehand(request.id) }
                    .accessibilityIdentifier("useFreehandMarker")
            }
            Button {
                if model.markerRecovery?.id == request.id { model.markerRecovery = nil }
            } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Chiudi suggerimento")
        }
        .font(.subheadline.weight(.medium)).buttonStyle(.borderless)
        .padding(.leading, 14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12).padding(.bottom, 10)
        .id(request.id)
        .task(id: request.state == .reading) {
            do { try await Task.sleep(for: .seconds(request.state == .reading ? 25 : 8)) } catch { return }
            if model.markerRecovery?.id == request.id { model.markerRecovery = nil }
        }
    }
}

@MainActor
struct MarkerOptions: View {
    let model: EditorViewModel
    @State private var draftWidth: Double?
    private var displayedWidth: Double { draftWidth ?? model.markerWidth }
    private func commitWidth() {
        guard let value = draftWidth else { return }
        draftWidth = nil
        if model.markerWidth != value { model.chooseMarkerWidth(value) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Modalità evidenziatore", selection: Binding(get: { model.writingOptions.effectiveMarkerMode }, set: { value in model.editWriting { $0.markerMode = value; $0.markerSnapWords = value == .words } })) {
                ForEach(MarkerInputMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("markerMode")
            HStack(spacing: 10) {
                Text("Intensità")
                Slider(value: Binding(get: { model.writingOptions.effectiveMarkerOpacity }, set: { value in
                    guard !model.hasActiveStroke else { return }
                    model.editWorkspace { profile in
                        var writing = profile.writing ?? WritingOptions()
                        writing.markerOpacity = value
                        profile.writing = writing
                    }
                }), in: 0.1...1, step: 0.05)
                    .accessibilityLabel("Intensità evidenziatore").accessibilityIdentifier("markerOpacity")
                Text(model.writingOptions.effectiveMarkerOpacity, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(minWidth: 48, alignment: .trailing)
                Text("Aa").font(.body.bold()).foregroundStyle(.black).padding(.horizontal, 7)
                    .background(model.ink.opacity(model.writingOptions.effectiveMarkerOpacity))
                    .background(.white).clipShape(RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("Anteprima su bianco")
            }
            if model.writingOptions.effectiveMarkerMode == .rectangle {
                Toggle("Aggancia alle righe del PDF", isOn: Binding(get: { model.writingOptions.rectangleSnapLines == true }, set: { value in model.editWriting { $0.rectangleSnapLines = value } }))
                Text("Trascina da un angolo all’altro. Poi usa il lazo per spostare, ridimensionare o cambiare colore al rettangolo.").font(.caption).foregroundStyle(.secondary)
            }
            if model.writingOptions.effectiveMarkerMode == .words {
                Text("Sottolinea le parole come con la Lente. Il colore segue le parole riconosciute, anche nelle scansioni. Per regolare la larghezza scegli Tratto libero.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.writingOptions.effectiveMarkerMode == .freehand {
                HStack {
                    Text("Larghezza reale").font(.callout)
                    Spacer()
                    Text("\(displayedWidth, specifier: "%.1f") pt").font(.callout.monospacedDigit())
                }
                HStack {
                    ForEach(widths, id: \.self) { width in
                        let selected = abs(width - displayedWidth) < 0.01
                        Button { model.chooseMarkerWidth(width) } label: {
                            Text("\(width, specifier: "%.1f") pt").font(.caption.monospacedDigit())
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(selected ? Brand.accent.opacity(0.18) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel("Evidenziatore largo \(width.formatted()) punti")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                // Keep the live readout local and save one recent width per drag.
                Slider(value: Binding(get: { displayedWidth }, set: { value in
                    if draftWidth != nil { draftWidth = value }
                    else { model.chooseMarkerWidth(value) }
                }), in: 1...80, step: 0.5, onEditingChanged: { editing in
                    if editing { draftWidth = model.markerWidth } else { commitWidth() }
                })
                    .onDisappear { commitWidth() }
                    .accessibilityLabel("Larghezza reale dell’evidenziatore").accessibilityIdentifier("markerActualWidth")
                Text("Trascina per evidenziare. Tieni ferma la punta alla fine per raddrizzare il tratto.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var widths: [Double] {
        var values: [Double] = []
        for width in (model.writingOptions.markerRecentWidths ?? []) + [1, 3, 6] {
            if !values.contains(where: { abs($0 - width) < 0.01 }) { values.append(width) }
            if values.count == 3 { break }
        }
        return values
    }
}
