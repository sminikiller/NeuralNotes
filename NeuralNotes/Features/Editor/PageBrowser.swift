import SwiftUI
import PencilKit
import NeuralNotesCore

/// The grid and its bulk actions must use the same set of live pages.
/// Section metadata may still contain IDs of pages in the trash.
struct PageBrowserScope {
    let pages: [PageSnapshot]
    let ids: Set<UUID>

    init(pages: [PageSnapshot], sections: [NotebookSection], sectionFilter: String, onlyBookmarks: Bool) {
        let sectionIDs: Set<UUID>?
        let unassigned = sectionFilter == "unassigned"
        if unassigned {
            sectionIDs = Set(sections.flatMap(\.pageIDs))
        } else {
            sectionIDs = sectionFilter.isEmpty ? nil : (UUID(uuidString: sectionFilter).map {
                NotebookSections.pages(in: $0, sections: sections)
            } ?? [])
        }
        if sectionIDs == nil && !onlyBookmarks {
            self.pages = pages
        } else {
            self.pages = pages.filter { page in
                guard !onlyBookmarks || page.isBookmarked == true else { return false }
                guard let sectionIDs else { return true }
                return unassigned ? !sectionIDs.contains(page.id) : sectionIDs.contains(page.id)
            }
        }
        ids = Set(self.pages.lazy.map(\.id))
    }

    /// nil means single-page mode. An empty selection never falls back to the open page.
    func targets(selection: Set<UUID>?, current: UUID?) -> Set<UUID> {
        if let selection { return selection.intersection(ids) }
        guard let current, ids.contains(current) else { return [] }
        return [current]
    }

    func canDelete(_ pending: Set<UUID>) -> Bool {
        !pending.isEmpty && pending.isSubset(of: ids)
    }
}

@MainActor
struct PageBrowser: View {
    @Bindable var model: EditorViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var onlyBookmarks = false
    @State private var reorder = false
    @State private var renaming: PageSnapshot?
    @State private var title = ""
    @State private var busy = false
    @State private var sectionFilter = ""
    @State private var managingSections = false
    @State private var showingLinks = false
    @State private var deleting: Set<UUID> = []
    @State private var confirmingDeletion = false
    @State private var selected: Set<UUID> = []
    @State private var selecting = false
    @State private var showingTrash = false
    @State private var typeDeletionPages: Set<UUID>?

    private var outline: [(section: NotebookSection, depth: Int)] { NotebookSections.outline(model.sections) }
    private var scope: PageBrowserScope {
        PageBrowserScope(pages: model.pages, sections: model.sections,
                         sectionFilter: reorder ? "" : sectionFilter, onlyBookmarks: onlyBookmarks)
    }

    var body: some View {
        let visible = scope
        NavigationStack {
            pageContents(visible.pages)
            .navigationTitle("Pagine · \(model.pages.count)")
            .confirmationDialog(deletionTitle, isPresented: $confirmingDeletion, titleVisibility: .visible) {
                Button("Sposta nel cestino", role: .destructive) { confirmDeletion() }
            } message: { Text("Puoi annullare l’eliminazione. I file restano recuperabili.") }
            .toolbar { controls(visible) }
            .onChange(of: visible.ids) { _, ids in
                selected.formIntersection(ids)
                if !deleting.isSubset(of: ids) {
                    confirmingDeletion = false
                    deleting = []
                }
            }
            .sheet(isPresented: $managingSections) { SectionsPanel(model: model) }
            .sheet(isPresented: $showingLinks) { PageLinksPanel(model: model) }
            .sheet(isPresented: $showingTrash) { PageTrashPanel(model: model) }
            .sheet(isPresented: Binding(get: { typeDeletionPages != nil }, set: { if !$0 { typeDeletionPages = nil } })) {
                if let pages = typeDeletionPages { TypeDeletionPanel(model: model, pages: pages) }
            }
            .task {
                do { model.sections = try await model.workspace.catalog().sections ?? [] }
                catch { model.error = error.localizedDescription }
            }
            .onChange(of: model.sections) { _, sections in
                if let id = UUID(uuidString: sectionFilter), !sections.contains(where: { $0.id == id }) { sectionFilter = "" }
            }
            .alert("Nome della pagina", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Titolo", text: $title)
                Button("Salva") {
                    if let page = renaming {
                        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { await model.setPageDetails(page, title: value.isEmpty ? nil : value, bookmarked: page.isBookmarked == true) }
                    }
                    renaming = nil
                }
                Button("Annulla", role: .cancel) { renaming = nil }
            }
        }
    }

    @ToolbarContentBuilder
    private func controls(_ visible: PageBrowserScope) -> some ToolbarContent {
        let targets = visible.targets(selection: selecting ? selected : nil, current: model.page?.id)
        ToolbarItem(placement: .cancellationAction) {
            Button(reorder ? "Fine riordino" : "Riordina") {
                onlyBookmarks = false; selecting = false; selected = []; reorder.toggle()
            }
        }
        ToolbarItem(placement: .confirmationAction) { Button("Chiudi") { dismiss() } }
        ToolbarItem(placement: .primaryAction) {
            Button(selecting ? "Fine selezione" : "Seleziona") {
                selecting.toggle(); selected = []; reorder = false
            }.accessibilityIdentifier("pageBrowserSelect")
        }
        ToolbarItem(placement: .bottomBar) {
            Button("Pagine eliminate", systemImage: "clock.arrow.circlepath") { showingTrash = true }.labelStyle(.titleAndIcon)
        }
        ToolbarItem(placement: .bottomBar) {
            if selecting {
                Button("Elimina \(targets.count)", role: .destructive) { requestDeletion(targets) }
                    .disabled(targets.isEmpty || busy).accessibilityIdentifier("pageBrowserDeleteSelection")
            }
        }
        ToolbarItem(placement: .bottomBar) {
            if selecting {
                Button("Tutte") { selected = visible.ids }
                    .disabled(visible.ids.isEmpty || busy).accessibilityIdentifier("pageBrowserSelectAll")
            }
        }
        ToolbarItem(placement: .bottomBar) {
            Menu("Organizza", systemImage: "folder") {
                Button("Sezioni", systemImage: "folder") { managingSections = true }
                Button("Collegamenti", systemImage: "link") { showingLinks = true }
                Button("Elimina elementi per tipo…", systemImage: "line.3.horizontal.decrease.circle", role: .destructive) {
                    if scope.canDelete(targets) { typeDeletionPages = targets }
                }.disabled(targets.isEmpty || busy)
            }
        }
    }

    private func pageContents(_ visible: [PageSnapshot]) -> some View {
        VStack(spacing: 0) {
            Toggle("Solo segnalibri", isOn: $onlyBookmarks).padding().disabled(reorder)
                .accessibilityIdentifier("pageBrowserBookmarks")
            if !model.sections.isEmpty && !reorder { sectionPicker.padding(.horizontal).padding(.bottom, 8) }
            if reorder {
                List {
                    ForEach(model.pages) { page in
                        Label(label(page), systemImage: page.isBookmarked == true ? "bookmark.fill" : "doc")
                    }
                    .onMove { indices, destination in
                        var pages = model.pages
                        pages.move(fromOffsets: indices, toOffset: destination)
                        Task {
                            busy = true; defer { busy = false }
                            await model.reorder(pages.map(\.id))
                        }
                    }
                }.environment(\.editMode, .constant(.active))
            } else if visible.isEmpty {
                ContentUnavailableView("Nessuna pagina in questa vista", systemImage: "doc", description: Text("Cambia filtro o assegna una pagina a questa sezione dal menu dell’anteprima."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 230))], spacing: 20) {
                        ForEach(visible) { page in
                            pageCard(page)
                        }
                    }.padding()
                }
            }
        }.disabled(busy)

    }

    private func pageCard(_ page: PageSnapshot) -> some View {
        VStack(spacing: 2) {
            Button {
                if selecting {
                    if selected.contains(page.id) { selected.remove(page.id) } else { selected.insert(page.id) }
                    return
                }
                Task { await model.select(page); if model.page?.id == page.id { dismiss() } }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    PageThumbnail(page: page, workspace: model.workspace)
                        .overlay(alignment: .topTrailing) {
                            if selecting { Image(systemName: selected.contains(page.id) ? "checkmark.circle.fill" : "circle").font(.title2).padding(6).foregroundStyle(Brand.accent) }
                            else if page.isBookmarked == true { Image(systemName: "bookmark.fill").padding(6).foregroundStyle(Brand.accent) }
                        }
                    Text(label(page)).font(.caption).lineLimit(2)
                }.padding(8).background(model.page?.id == page.id ? Brand.accent.opacity(0.16) : Brand.surface,
                    in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain)
            .accessibilityIdentifier("pageBrowserCard-\(number(page))")
            .accessibilityLabel(label(page))
            .accessibilityValue(page.isBookmarked == true ? "Segnalibro" : "")
            .accessibilityAddTraits(selecting && selected.contains(page.id) ? .isSelected : [])
            .onDrop(of: [SelectionPageDragPayload.type.identifier], delegate: SelectionPageDropDelegate(model: model, pageID: page.id, targeted: .constant(false)))
            .contextMenu {
                Button(page.isBookmarked == true ? "Rimuovi segnalibro" : "Aggiungi segnalibro", systemImage: "bookmark") {
                    Task { await model.setPageDetails(page, title: page.title, bookmarked: page.isBookmarked != true) }
                }
                Button("Rinomina pagina", systemImage: "pencil") { title = page.title ?? ""; renaming = page }
                assignmentMenu(page)
                Button("Elimina elementi per tipo…", systemImage: "line.3.horizontal.decrease.circle", role: .destructive) {
                    if scope.canDelete([page.id]) { typeDeletionPages = [page.id] }
                }
                Button("Elimina pagina", systemImage: "trash", role: .destructive) { requestDeletion([page.id]) }
            }
            if !selecting {
                Button("Elimina pagina", systemImage: "trash", role: .destructive) { requestDeletion([page.id]) }
                    .labelStyle(.titleAndIcon).buttonStyle(.bordered).controlSize(.small)
                    .accessibilityLabel("Elimina pagina \(number(page))")
                    .frame(minHeight: 44).accessibilityIdentifier("deletePage-\(page.id)")
            }
        }
    }

    private var deletionTitle: String {
        if deleting.count == 1, let id = deleting.first, let index = model.pageOrder[id] {
            return "Spostare la pagina \(index + 1) nel cestino?"
        }
        return "Spostare \(deleting.count) pagine nel cestino?"
    }

    private func requestDeletion(_ ids: Set<UUID>) {
        guard !busy, scope.canDelete(ids) else { return }
        deleting = ids
        confirmingDeletion = true
    }

    private func confirmDeletion() {
        let ids = deleting
        deleting = []
        guard !busy, scope.canDelete(ids) else { return }
        busy = true
        Task {
            defer { busy = false }
            // The grid prunes only pages that actually left the document.
            await model.deletePages(ids)
        }
    }

    private var sectionPicker: some View {
        Picker("Sezione", selection: $sectionFilter) {
            Text("Tutte le pagine").tag("")
            Text("Senza sezione").tag("unassigned")
            ForEach(outline, id: \.section.id) { row in Text(String(repeating: "  ", count: row.depth) + row.section.title).tag(row.section.id.uuidString) }
        }.pickerStyle(.menu)
    }

    private func assignmentMenu(_ page: PageSnapshot) -> some View {
        Menu("Sposta nella sezione", systemImage: "folder") {
            Button("Senza sezione") { assign(page, sectionID: nil) }
            ForEach(outline, id: \.section.id) { row in
                Button(String(repeating: "  ", count: row.depth) + row.section.title) { assign(page, sectionID: row.section.id) }
            }
            Button("Gestisci sezioni…") { managingSections = true }
        }
    }
    private func assign(_ page: PageSnapshot, sectionID: UUID?) {
        Task { busy = true; defer { busy = false }; _ = await model.changeSections { try await $0.assignPages([page.id], toSection: sectionID) } }
    }

    private func number(_ page: PageSnapshot) -> Int { (model.pageOrder[page.id] ?? 0) + 1 }

    private func label(_ page: PageSnapshot) -> String {
        let number = self.number(page)
        return page.title.map { "\(number) · \($0)" } ?? "Pagina \(number)"
    }
}

@MainActor
struct PageThumbnail: View {
    let page: PageSnapshot
    let workspace: DocumentWorkspace
    var maxDimension: CGFloat = 320
    @State private var image: UIImage?
    @State private var failed = false
    @State private var shownPage: UUID?

    var body: some View {
        Group {
            if shownPage == page.id, let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Image(systemName: "exclamationmark.triangle").frame(maxWidth: .infinity, minHeight: 160) }
            else { ProgressView().frame(maxWidth: .infinity, minHeight: 160) }
        }
        .frame(maxWidth: .infinity).aspectRatio(page.width / page.height, contentMode: .fit)
        .background(.white).clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: "\(workspace.package.path)|\(page.id)|\(page.revision)|\(maxDimension)") {
            failed = false
            if shownPage != page.id { image = nil }
            do {
                let bytes = try await workspace.drawing(page)
                try Task.checkCancellation()
                let drawing = try bytes.map { try PKDrawing(data: $0) } ?? PKDrawing()
                await PDFRasterCache.shared.preparePreview(page: page, package: workspace.package)
                try Task.checkCancellation()
                let result = try await DocumentServices.compositeImage(page: page, drawing: drawing, drawingLayerID: page.id, workspace: workspace, maxDimension: maxDimension, pdfMode: .preview)
                try Task.checkCancellation()
                image = result; shownPage = page.id
            } catch is CancellationError { }
            catch { if !Task.isCancelled { image = nil; failed = true } }
        }
    }
}
