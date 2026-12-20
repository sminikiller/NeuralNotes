import SwiftUI
import UIKit
import UniformTypeIdentifiers
import NeuralNotesCore
import CoreSpotlight

private enum LibrarySheet: Identifiable {
    case account, createNotebook, editNotebook(Notebook), createFolder(UUID?), renameFolder(LibraryFolder), diagnostics, cover(Notebook), storage(Notebook), recovery, search, cloud, organization(Notebook), help, about
    var id: String {
        switch self {
        case .createNotebook: return "new-notebook"
        case .editNotebook(let notebook): return "edit-\(notebook.id)"
        case .createFolder(let parent): return "new-folder-\(parent?.uuidString ?? "root")"
        case .renameFolder(let folder): return "folder-\(folder.id)"
        case .diagnostics: return "diagnostics"
        case .cover(let notebook): return "cover-\(notebook.id)"
        case .storage(let notebook): return "storage-\(notebook.id)"
        case .recovery: return "recovery"
        case .search: return "search"
        case .cloud: return "cloud"
        case .account: return "account"
        case .organization(let book): return "organization-\(book.id)"
        case .help: return "help"
        case .about: return "about"
        }
    }
}

@MainActor
struct LibraryView: View {
    @Bindable var model: LibraryViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("library.usesGrid") private var usesGrid = true
    @AppStorage("library.sort") private var persistedSort = LibrarySort.modified.rawValue
    @State private var pendingSearch: (Notebook, EditorSearchDestination)?
    @State private var pendingSpotlight: UUID?
    @State private var sheet: LibrarySheet?
    @State private var pendingDeletion: Notebook?
    @State private var pendingFolderDeletion: LibraryFolder?
    @State private var path: [UUID] = []
    @State private var showIntegrityReport = false
    @State private var importingNotebook = false
    @SceneStorage("desk.session") private var savedSession = ""
    @AppStorage("desk.lastSession") private var lastSession = ""
    // Present the model with the notebook. A separate optional captured by
    // the cover's closure could still be nil on the first opening from search.
    private struct PresentedDesk: Identifiable {
        let notebook: Notebook
        let editor: EditorViewModel
        var id: UUID { notebook.id }
    }
    @State private var presentedDesk: PresentedDesk?
    @State private var checkedResume = false

    private var navigationShell: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            NavigationStack(path: $path) {
                collection
                    .navigationDestination(for: UUID.self) { id in
                        NotebookOverview(notebookID: id, model: model)
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var organizationRevision: String {
        model.notebooks.map { "\($0.id)|\($0.updatedAt.timeIntervalSince1970)" }.joined(separator: ",")
    }

    private var documentPresentation: some View {
        navigationShell
        .task(id: organizationRevision) {
            await model.loadOrganization()
            if UserDefaults.standard.bool(forKey: "search.spotlight") { await SpotlightIndexer.shared.update(model) }
        }
        .task {
            guard !checkedResume else { return }; checkedResume = true
            await Task.yield()
            // SceneStorage may not be flushed before the process is killed.
            // Only a sole window may use the durable last-desk fallback; new
            // windows must not reopen the document owned by an existing scene.
            var candidates = [savedSession]
            if UIApplication.shared.openSessions.count <= 1 { candidates.append(lastSession) }
            for candidate in candidates {
                guard let data = candidate.data(using: .utf8), let stored = try? JSONDecoder().decode(DeskSession.self, from: data) else { continue }
                let valid = stored.available(in: Set(model.notebooks.map(\.id)))
                if let notebook = model.notebooks.first(where: { $0.id == valid.selectedID }) {
                    openImmediately(notebook)
                    break
                }
            }
        }
        .fullScreenCover(item: $presentedDesk, onDismiss: openPendingSpotlight) { desk in
            NotebookDesk(notebook: desk.notebook, model: desk.editor, library: model)
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let value = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, let id = SystemSearchIdentity.documentID(from: value) {
                pendingSpotlight = id; openPendingSpotlight()
            }
        }
    }

    private var importPresentation: some View {
        documentPresentation
        .task {
            await CloudBackupService.shared.prepareAccount()
            if CloudBackupService.shared.accountConnected { await CloudBackupService.shared.refresh() }
        }
        .task {
            while !Task.isCancelled {
                if scenePhase == .active { await CloudBackupService.shared.synchronizeIfEnabled(model) }
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
            }
        }
        .task {
            while !Task.isCancelled {
                if scenePhase == .active { await CloudNotebookSync.shared.synchronizeIfEnabled(model) }
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
            }
        }
        .fileImporter(isPresented: $importingNotebook, allowedContentTypes: [.pdf, .data, .folder, .package]) { result in
            switch result {
            case .success(let url): Task { await model.importNotebook(from: url) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .sheet(item: $sheet, onDismiss: finishSearch) { item in
            switch item {
            case .createNotebook: NotebookForm(model: model)
            case .editNotebook(let notebook): NotebookForm(model: model, notebook: notebook)
            case .createFolder(let parent): FolderForm(model: model, folder: nil, parentID: parent)
            case .renameFolder(let folder): FolderForm(model: model, folder: folder, parentID: nil)
            case .diagnostics: DiagnosticsPanel()
            case .cover(let notebook): PhotoCoverPanel(notebook: notebook, library: model)
            case .storage(let notebook):
                if let workspace = try? model.workspace(notebook) { StoragePanel(workspace: workspace, metadata: notebook) }
            case .recovery: RecoveryPanel(library: model)
            case .cloud: CloudSyncPanel(library: model)
            case .account:
                AccountServicesPanel(library: model)
            case .organization(let book): NotebookOrganizationPanel(library: model, notebook: book)
            case .help: QuickGuidePanel()
            case .search:
                GlobalSearchPanel(library: model) { book, destination in pendingSearch = (book, destination) }
            case .about: AboutNeuralNotes()
            }
        }
    }

    private var notifiedLibrary: some View {
        importPresentation
        .alert("Operazione non riuscita", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) { model.errorMessage = nil }
            } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("Eliminare il quaderno?", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible, presenting: pendingDeletion) { notebook in
                Button("Elimina quaderno", role: .destructive) { model.delete(notebook) }
                Button("Annulla", role: .cancel) { }
            } message: { notebook in
                Text("Puoi ripristinare «\(notebook.title)» dal Cestino in qualsiasi momento.")
            }
        .confirmationDialog("Eliminare la cartella vuota?", isPresented: Binding(
            get: { pendingFolderDeletion != nil }, set: { if !$0 { pendingFolderDeletion = nil } }), titleVisibility: .visible) {
                Button("Elimina cartella", role: .destructive) {
                    if let folder = pendingFolderDeletion { model.deleteFolder(folder) }
                    pendingFolderDeletion = nil
                }
            }
        .alert("Integrità dei documenti", isPresented: $showIntegrityReport) {
            Button("Recupero quaderni") { sheet = .recovery }
            Button("OK", role: .cancel) { }
        } message: { Text(model.integrityIssues.joined(separator: "\n\n")) }
    }

    var body: some View {
        notifiedLibrary
        .onChange(of: model.scope) { _, _ in path = [] }
        .onChange(of: CloudNetworkMonitor.shared.unmeteredWiFi) { _, ready in
            if ready { Task { await CloudBackupService.shared.synchronizeIfEnabled(model) } }
        }
        .onChange(of: CloudNetworkMonitor.shared.available) { _, ready in
            if ready, scenePhase == .active { Task { await CloudNotebookSync.shared.synchronizeIfEnabled(model) } }
        }
        .onChange(of: LibraryRevision.shared.value) { _, _ in model.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refresh(force: true)
                Task { await CloudNotebookSync.shared.synchronizeIfEnabled(model) }
            }
        }
        .onChange(of: model.sort) { _, value in persistedSort = value.rawValue }
        .onAppear { model.sort = LibrarySort(rawValue: persistedSort) ?? .modified }
        .task {
            if !UserDefaults.standard.bool(forKey: "onboarding.completed"), model.notebooks.isEmpty,
               !ProcessInfo.processInfo.arguments.contains("--ui-testing"), sheet == nil { sheet = .help }
        }
    }

    private func openImmediately(_ book: Notebook) {
        do {
            let editor = EditorViewModel(workspace: try model.workspace(book))
            presentedDesk = PresentedDesk(notebook: book, editor: editor)
        } catch { model.errorMessage = error.localizedDescription }
    }
    private func openPendingSpotlight() {
        guard presentedDesk == nil, let id = pendingSpotlight else { return }
        pendingSpotlight = nil
        if let book = model.notebooks.first(where: { $0.documentID == id }) { openImmediately(book) }
        else { model.errorMessage = "Il quaderno trovato da Spotlight non è più in questa libreria." }
    }

    private var sidebar: some View {
        List(selection: $model.scope) {
            Section {
                Label("Tutti i quaderni", systemImage: "books.vertical").tag(LibraryScope.all)
                Label("Preferiti", systemImage: "star").tag(LibraryScope.favorites)
                Label("In primo piano", systemImage: "pin").tag(LibraryScope.pinned)
                Label("Inbox", systemImage: "tray").tag(LibraryScope.inbox)
                Button("Nota rapida", systemImage: "square.and.pencil") { Task { if let book = await model.createQuickNote() { openImmediately(book) } } }
                Label("Cestino", systemImage: "trash").tag(LibraryScope.trash).accessibilityIdentifier("libraryTrash")
            }
            Section {
                ForEach(model.folderTree.rows, id: \.folder.id) { row in
                    Label { Text(row.folder.title) } icon: { Image(systemName: "folder.fill").foregroundStyle(model.folderColor(row.folder.id)?.color ?? Brand.accent) }
                        .padding(.leading, CGFloat(min(row.depth, 6)) * 12)
                        .tag(LibraryScope.folder(row.folder.id))
                        .accessibilityLabel("Cartella \(model.folderTree.path(row.folder.id)), livello \(row.depth + 1)")
                        .accessibilityIdentifier("libraryFolder-\(row.folder.id)")
                        .accessibilityAction(named: "Nuova sottocartella") { sheet = .createFolder(row.folder.id) }
                        .accessibilityAction(named: "Rinomina cartella") { sheet = .renameFolder(row.folder) }
                        .accessibilityAction(named: "Elimina cartella") { pendingFolderDeletion = row.folder }
                        .contextMenu {
                            Button("Nuova sottocartella", systemImage: "folder.badge.plus") { sheet = .createFolder(row.folder.id) }
                            Button("Rinomina", systemImage: "pencil") { sheet = .renameFolder(row.folder) }
                            Menu("Colore cartella", systemImage: "paintpalette") {
                                Button("Predefinito") { model.setFolderColor(nil, id: row.folder.id) }
                                ForEach(NotebookCover.allCases, id: \.self) { color in
                                    Button { model.setFolderColor(color, id: row.folder.id) } label: { Label(color.title, systemImage: model.folderColor(row.folder.id) == color ? "checkmark.circle.fill" : "circle.fill").foregroundStyle(color.color) }
                                }
                            }
                            Button("Elimina", systemImage: "trash", role: .destructive) { pendingFolderDeletion = row.folder }
                        }
                }
                Button { sheet = .createFolder(nil) } label: {
                    Label("Nuova cartella", systemImage: "folder.badge.plus")
                }
                .accessibilityIdentifier("newFolderButton")
            } header: { Text("Cartelle") }
            if !model.allTags.isEmpty {
                Section("Tag") { ForEach(model.allTags, id: \.self) { tag in Label(tag, systemImage: "number").tag(LibraryScope.tag(tag)) } }
            }
            Section("Strumenti") {
                Button { sheet = .search } label: { Label("Cerca negli appunti", systemImage: "magnifyingglass") }
                    .accessibilityIdentifier("libraryGlobalSearch")
                Button { importingNotebook = true } label: { Label("Importa PDF o quaderno", systemImage: "square.and.arrow.down") }
                    .disabled(model.importing)
                if model.importing { ProgressView("Importazione del quaderno…") }
                Button { sheet = .help } label: { Label("Guida completa", systemImage: "questionmark.circle") }.accessibilityIdentifier("libraryGuide")
                Button { sheet = .about } label: { Label("Informazioni su NeuralNotes", systemImage: "info.circle") }.accessibilityIdentifier("libraryAbout")
            }
        }
        .navigationTitle("NeuralNotes")
        .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 340)
    }

    private func finishSearch() {
        guard let (book, destination) = pendingSearch else { return }; pendingSearch = nil
        Task {
            do {
                let editor = EditorViewModel(workspace: try model.workspace(book)); await editor.open()
                guard editor.hasLease, editor.page != nil else { model.errorMessage = editor.error; _ = await editor.close(); return }
                // EditorView consumes this after mounting the selected desk.
                // Audio must not start underneath the library.
                guard presentedDesk == nil else { _ = await editor.close(); return }
                editor.enqueueGlobalSearch(destination)
                presentedDesk = PresentedDesk(notebook: book, editor: editor)
            } catch { model.errorMessage = error.localizedDescription }
        }
    }

    private var collectionContent: some View {
            let visible = model.visibleNotebooks
            return VStack(alignment: .leading, spacing: 24) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.title).font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("libraryCollectionTitle")
                        Text(visible.count == 1 ? "1 quaderno" : "\(visible.count) quaderni")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if !model.integrityIssues.isEmpty {
                    Button { showIntegrityReport = true } label: {
                        Label("Alcuni documenti richiedono attenzione", systemImage: "exclamationmark.triangle")
                    }
                    .buttonStyle(.bordered)
                }
                if model.scope != .trash && model.query.isEmpty {
                    LibraryDashboard(notebooks: visible,
                        recent: model.recentNotebooks(in: visible),
                        library: model, create: { sheet = .createNotebook }, importFile: { importingNotebook = true }, open: { openImmediately($0) })
                }
                if visible.isEmpty {
                    emptyState.frame(maxWidth: .infinity).padding(.vertical, 36)
                } else if usesGrid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 230), spacing: 18)], spacing: 22) {
                        ForEach(visible) { notebook in
                            if model.scope == .trash { restoreButton(notebook) }
                            else { notebookLink(notebook, compact: false) }
                        }
                    }
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(visible) { notebook in
                            if model.scope == .trash { restoreButton(notebook) }
                            else { notebookLink(notebook, compact: true) }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 1400, alignment: .leading).frame(maxWidth: .infinity)
    }

    private var collection: some View {
        ScrollView { collectionContent }
        .background(Brand.background)
        .navigationTitle("Libreria")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $model.query, prompt: "Cerca un quaderno")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { sheet = .account } label: { Label("Account e servizi", systemImage: "person.crop.circle") }.accessibilityIdentifier("libraryAccount")
                Button { importingNotebook = true } label: { Label("Importa PDF o quaderno", systemImage: "square.and.arrow.down") }
                    .disabled(model.importing)
                Menu {
                    Picker("Ordina per", selection: $model.sort) {
                        ForEach(LibrarySort.allCases) { value in Text(value.rawValue).tag(value) }
                    }
                } label: { Label("Ordina", systemImage: "arrow.up.arrow.down") }
                Button { usesGrid.toggle() } label: {
                    Label(usesGrid ? "Vista elenco" : "Vista griglia", systemImage: usesGrid ? "list.bullet" : "square.grid.2x2")
                }
                .accessibilityIdentifier("toggleLibraryLayoutButton")
                Button { sheet = .createNotebook } label: { Label("Nuovo quaderno", systemImage: "plus") }
                    .accessibilityIdentifier("newNotebookButton")
                    .keyboardShortcut("n", modifiers: .command)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let deleted = model.lastDeletedNotebook {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Text("«\(deleted.title)» nel cestino").font(.callout).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.restore(deleted) } label: {
                        Text("Annulla eliminazione").frame(minHeight: 44).contentShape(Rectangle())
                    }
                        .layoutPriority(1)
                        .accessibilityIdentifier("undoNotebookDeletion")
                        .accessibilityHint("Ripristina «\(deleted.title)» nella libreria.")
                }
                .padding(.horizontal).padding(.vertical, 6).background(.regularMaterial)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if !model.query.isEmpty {
            ContentUnavailableView.search(text: model.query)
        } else if model.scope == .trash {
            ContentUnavailableView("Cestino vuoto", systemImage: "trash",
                description: Text("Qui puoi ritrovare e ripristinare i quaderni eliminati."))
                .accessibilityIdentifier("emptyLibraryTrash")
        } else {
            ContentUnavailableView {
                Label(model.scope == .favorites ? "I tuoi preferiti" : "La prossima idea parte da qui", systemImage: "book.closed")
            } description: {
                Text(model.scope == .favorites ? "Aggiungi un quaderno ai preferiti dal suo menu." : "Crea un quaderno e scegli una copertina per iniziare.")
            } actions: {
                Button("Crea un quaderno") { sheet = .createNotebook }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func notebookLink(_ notebook: Notebook, compact: Bool) -> some View {
        let storage = NotebookCloudBadge.current(for: notebook.documentID)
        let pinned = model.organization[notebook.id]?.pinned == true
        let pinAction = pinned ? "Rimuovi da primo piano" : "Metti in primo piano"
        return NavigationLink(value: notebook.id) {
            Group {
                if compact {
                    HStack(spacing: 16) {
                        LibraryNotebookCover(notebook: notebook, library: model, compact: true)
                        notebookCaption(notebook, storage: storage)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .padding(14).background(Brand.surface, in: RoundedRectangle(cornerRadius: 16))
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        LibraryNotebookCover(notebook: notebook, library: model)
                        notebookCaption(notebook, storage: storage).padding(.horizontal, 4)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("notebook-\(notebook.id.uuidString)")
        .accessibilityLabel(notebook.title)
        .accessibilityValue(Text(notebookStatus(notebook, storage: storage.title)))
        .accessibilityHint("Apri il quaderno. Altre azioni nel menu contestuale.")
        .contextMenu {
            Button("Modifica e rinomina", systemImage: "pencil") { sheet = .editNotebook(notebook) }
            Button("Tag e organizzazione", systemImage: "tag") { sheet = .organization(notebook) }
            Button(pinAction, systemImage: pinned ? "pin.slash" : "pin") {
                Task { await model.setPinned(!pinned, for: notebook) }
            }
            Button("Copertina e fogli", systemImage: "paintpalette") { sheet = .cover(notebook) }
            Button("Spazio e recupero", systemImage: "externaldrive") { sheet = .storage(notebook) }
            Button(notebook.isFavorite ? "Rimuovi dai preferiti" : "Aggiungi ai preferiti", systemImage: "star") { model.toggleFavorite(notebook) }
            Button("Duplica", systemImage: "plus.square.on.square") { Task { await model.duplicate(notebook) } }
            Button("Elimina", systemImage: "trash", role: .destructive) { pendingDeletion = notebook }
        }
        .accessibilityAction(named: "Rinomina") { sheet = .editNotebook(notebook) }
        .accessibilityAction(named: "Tag e organizzazione") { sheet = .organization(notebook) }
        .accessibilityAction(named: Text(pinAction)) {
            Task { await model.setPinned(!pinned, for: notebook) }
        }
        .accessibilityAction(named: Text(notebook.isFavorite ? "Rimuovi dai preferiti" : "Aggiungi ai preferiti")) {
            model.toggleFavorite(notebook)
        }
        .accessibilityAction(named: "Sposta nel cestino") { pendingDeletion = notebook }
    }

    private func notebookStatus(_ notebook: Notebook, storage: String) -> String {
        var labels: [String] = []
        if let id = notebook.folderID { labels.append("Cartella \(model.folderTree.path(id))") }
        if notebook.isFavorite { labels.append("Preferito") }
        if let organization = model.organization[notebook.id] {
            if organization.pinned { labels.append("In primo piano") }
            if organization.inbox { labels.append("Inbox") }
            labels.append(contentsOf: organization.tags.prefix(3))
            if organization.tags.count > 3 {
                let more = organization.tags.count - 3
                labels.append(more == 1 ? "Un altro tag" : "Altri \(more) tag")
            }
        }
        labels.append(storage)
        return labels.joined(separator: ", ")
    }

    private func notebookCaption(_ notebook: Notebook, storage: NotebookCloudBadge) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(notebook.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                if model.organization[notebook.id]?.pinned == true { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Brand.accent) }
                if notebook.isFavorite { Image(systemName: "star.fill").font(.caption).foregroundStyle(Brand.accent) }
            }
            if let id = notebook.folderID, model.currentFolderID == nil {
                Label(model.folderTree.path(id), systemImage: "folder")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if let tags = model.organization[notebook.id]?.tags, !tags.isEmpty {
                Text(tags.prefix(3).map { "#" + $0 }.joined(separator: "  ")).font(.caption2).foregroundStyle(Brand.accent).lineLimit(1)
            }
            storage.withModificationDate(notebook.updatedAt)
        }
    }

    private func restoreButton(_ notebook: Notebook) -> some View {
        Button { model.restore(notebook) } label: {
            VStack(alignment: .leading, spacing: 12) {
                NotebookCoverView(notebook: notebook, compact: true)
                Text(notebook.title).font(.headline)
                Label("Ripristina quaderno", systemImage: "arrow.uturn.backward").labelStyle(.titleAndIcon)
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.surface, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
        .accessibilityLabel("Ripristina \(notebook.title)")
        .accessibilityIdentifier("restoreNotebook-\(notebook.id.uuidString)")
    }
}
