import SwiftUI
import PencilKit
import UniformTypeIdentifiers

struct OpenBoard: Identifiable { let id: String }

struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var autoBackup: AutoBackup
    @EnvironmentObject private var unlock: Unlock
    @ObservedObject private var router = AppRouter.shared
    @State private var showUnlock = false
    @State private var showTemplates = false
    @State private var showBackups = false
    @State private var filter: LibraryFilter? = .all
    @State private var compactColumn: NavigationSplitViewColumn = .detail
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var search = ""
    @AppStorage("sort") private var sort: BoardSort = .recent
    @State private var open: OpenBoard?
    @State private var importing = false
    @State private var share: SharedFile?
    @State private var message: String?

    @State private var renamingBoard: BoardMeta?
    @State private var renamingFolder: Folder?
    @State private var creatingFolder = false
    @State private var newFolderParent: String?
    @State private var nameField = ""
    @State private var deletingBoard: BoardMeta?
    @State private var deletingFolder: Folder?
    @State private var busy = false

    private var current: LibraryFilter { filter ?? .all }
    private var currentFolderID: String? { if case .folder(let f) = current { return f } else { return nil } }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            sidebar
        } detail: {
            NavigationStack {
                grid
                    .navigationTitle(title)
                    .searchable(text: $search, placement: .toolbar, prompt: "Search boards and writing")
                    .toolbar { libraryToolbar }
            }
        }
        .fullScreenCover(item: $open, onDismiss: { autoBackup.boardOpen = false; autoBackup.backup(store: store) }) { b in
            BoardScreen(boardID: b.id).environmentObject(store)
        }
        .sheet(isPresented: $showUnlock) { UnlockSheet().environmentObject(unlock) }
        .sheet(isPresented: $showTemplates) {
            TemplateGallery(folder: currentFolderID) { b in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { open = OpenBoard(id: b.id) }
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showBackups) {
            BackupSettings().environmentObject(store).environmentObject(autoBackup)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image, .json], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importFiles(urls) }
        }
        .sheet(item: $share) { ShareSheet(url: $0.url).ignoresSafeArea() }
        .alert("Rename Board", isPresented: Binding(get: { renamingBoard != nil }, set: { if !$0 { renamingBoard = nil } })) {
            TextField("Name", text: $nameField)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let b = renamingBoard { store.rename(b.id, to: nameField) } }
        }
        .alert(renamingFolder == nil ? "New Folder" : "Rename Folder",
               isPresented: Binding(get: { creatingFolder || renamingFolder != nil }, set: { if !$0 { creatingFolder = false; renamingFolder = nil } })) {
            TextField("Name", text: $nameField)
            Button("Cancel", role: .cancel) {}
            Button(renamingFolder == nil ? "Create" : "Rename") {
                if let f = renamingFolder { store.renameFolder(f.id, to: nameField) }
                else { let f = store.createFolder(nameField, in: newFolderParent); filter = .folder(f.id) }
            }
        }
        .confirmationDialog("Delete this board?", isPresented: Binding(get: { deletingBoard != nil }, set: { if !$0 { deletingBoard = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Board", role: .destructive) { if let b = deletingBoard { store.delete(b.id) } }
        } message: { Text("“\(deletingBoard?.name ?? "")” will be deleted. This can't be undone.") }
        .confirmationDialog("Delete this folder?", isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Folder", role: .destructive) {
                if let f = deletingFolder { store.deleteFolder(f.id); if currentFolderID == f.id { filter = .all } }
            }
        } message: { Text("Its boards stay, under Unfiled.") }
        .toast($message)
        .onAppear {
            store.ensureThumbnails()
            autoBackup.pull(store: store)
            SearchIndex.shared.fillIn(store: store)
        }
        .onChange(of: open?.id) { id in if id != nil { autoBackup.boardOpen = true } }
        .onChange(of: router.request) { r in handle(r) }
        .onAppear { handle(router.request) }
        .refreshable { autoBackup.sync(store: store) }
    }

    private var title: String {
        switch current {
        case .all: return "All Boards"
        case .unfiled: return "Unfiled"
        case .folder(let id): return store.folder(id)?.name ?? "Folder"
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $filter) {
            Section {
                Label("All Boards", systemImage: "square.grid.2x2")
                    .badge(store.count(.all))
                    .tag(LibraryFilter.all)
                Label("Unfiled", systemImage: "tray")
                    .badge(store.count(.unfiled))
                    .tag(LibraryFilter.unfiled)
                    .dropDestination(for: String.self) { ids, _ in moveBoards(ids, to: nil) }
            }
            Section("Folders") {
                OutlineGroup(store.folderTree(), children: \.children) { node in
                    folderRow(node.folder)
                }
                Button { nameField = ""; newFolderParent = nil; creatingFolder = true } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .accessibilityIdentifier("newFolder")
            }
        }
        .navigationTitle("MiroBoard")
        .safeAreaInset(edge: .bottom) {
          VStack(spacing: 0) {
            if !unlock.unlocked {
                Button { showUnlock = true } label: {
                    HStack {
                        Label("Free version", systemImage: "sparkles")
                        Spacer()
                        Text("\(min(store.boards.count, Unlock.freeBoards)) of \(Unlock.freeBoards) boards").foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 20).padding(.top, 12)
                .accessibilityIdentifier("freeVersion")
            }
            Button { showBackups = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Backups", systemImage: autoBackup.isOn ? "icloud.and.arrow.up" : "arrow.down.doc")
                    Group {
                        if autoBackup.problem != nil { Text("Needs attention").foregroundStyle(.red) }
                        else if autoBackup.working { Text("Backing up…") }
                        else if autoBackup.isOn, let d = autoBackup.lastBackup { Text("Backed up ") + Text(d, format: .relative(presentation: .named)) }
                        else if autoBackup.isOn { Text("On") }
                        else { Text("Off. Tap to back up to iCloud Drive") }
                    }
                    .font(.caption)
                    .padding(.leading, 30)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(busy)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .accessibilityIdentifier("backup")
          }
          .background(.bar)
        }
    }

    private func folderRow(_ f: Folder) -> some View {
        Label {
            Text(f.name)
        } icon: {
            Image(systemName: "folder.fill").foregroundStyle(Color(uiColor: f.tint))
        }
        .badge(store.count(.folder(f.id)))
        .tag(LibraryFilter.folder(f.id))
        .dropDestination(for: String.self) { ids, _ in moveBoards(ids, to: f.id) }
        .contextMenu { folderMenu(f) }
    }

    @ViewBuilder private func folderMenu(_ f: Folder) -> some View {
        Button { nameField = ""; newFolderParent = f.id; creatingFolder = true } label: { Label("New Folder Inside", systemImage: "folder.badge.plus") }
        Button { nameField = f.name; renamingFolder = f } label: { Label("Rename", systemImage: "pencil") }
        Menu {
            Button { store.setFolderColor(f.id, nil) } label: { Label("Default", systemImage: f.color == nil ? "checkmark" : "circle") }
            ForEach(Palette.inkNames, id: \.self) { c in
                Button { store.setFolderColor(f.id, c) } label: { Label(c.capitalized, systemImage: f.color == c ? "checkmark" : "circle.fill") }
            }
        } label: { Label("Colour", systemImage: "paintpalette") }
        Menu {
            Button { store.moveFolder(f.id, into: nil) } label: { Label("Top Level", systemImage: f.parent == nil ? "checkmark" : "tray.full") }
            let blocked = store.descendants(of: f.id)
            ForEach(store.flatFolders().filter { !blocked.contains($0.id) }) { item in
                Button { store.moveFolder(f.id, into: item.id) } label: {
                    Label(item.indentedName, systemImage: f.parent == item.id ? "checkmark" : "folder")
                }
            }
        } label: { Label("Move to", systemImage: "folder") }
        Button(role: .destructive) { deletingFolder = f } label: { Label("Delete Folder", systemImage: "trash") }
    }

    private func moveBoards(_ ids: [String], to folder: String?) -> Bool {
        for id in ids where store.board(id) != nil { store.move(id, to: folder) }
        return !ids.isEmpty
    }

    // MARK: Boards

    @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("Sort by", selection: $sort) {
                    ForEach(BoardSort.allCases) { Text($0.label).tag($0) }
                }
            } label: { Image(systemName: "arrow.up.arrow.down") }
            .accessibilityLabel("Sort")
            Button { importing = true } label: { Label("Import", systemImage: "square.and.arrow.down") }
                .accessibilityIdentifier("import")
            Button {
                if unlock.allowsBoard(count: store.boards.count) { showTemplates = true } else { showUnlock = true }
            } label: { Label("Templates", systemImage: "rectangle.on.rectangle.angled") }
                .accessibilityIdentifier("templates")
            Button { newBoard() } label: { Label("New Board", systemImage: "plus") }
                .accessibilityIdentifier("newBoard")
        }
    }

    private var grid: some View {
        let list = store.boards(for: current, search: search, sort: sort)
        let subs = search.isEmpty ? store.subfolders(of: currentFolderID).filter { _ in current != .unfiled } : []
        return ScrollView {
            if !subs.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .compact ? 150 : 180), spacing: 12)], spacing: 12) {
                    ForEach(subs) { f in
                        Button { filter = .folder(f.id) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill").font(.title2).foregroundStyle(Color(uiColor: f.tint))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(f.name).font(.headline).lineLimit(1)
                                    Text("\(store.count(.folder(f.id))) boards").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .dropDestination(for: String.self) { ids, _ in moveBoards(ids, to: f.id) }
                        .contextMenu { folderMenu(f) }
                        .accessibilityIdentifier("folder-\(f.name)")
                    }
                }
                .padding(.horizontal, sizeClass == .compact ? 16 : 24)
                .padding(.top, 16)
            }
            if list.isEmpty && subs.isEmpty {
                emptyState.padding(.top, 80)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .compact ? 150 : 210, maximum: 300), spacing: sizeClass == .compact ? 16 : 22)],
                          spacing: sizeClass == .compact ? 20 : 26) {
                    ForEach(list) { b in
                        BoardCard(board: b, thumb: store.thumbnail(b.id), version: store.thumbVersion[b.id] ?? 0, match: b.snippet(for: search))
                            .onTapGesture { open = OpenBoard(id: b.id) }
                            .draggable(b.id)
                            .contextMenu { boardMenu(b) }
                            .accessibilityIdentifier("card-\(b.name)")
                    }
                }
                .padding(sizeClass == .compact ? 16 : 24)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    @ViewBuilder private var emptyState: some View {
        if search.isEmpty {
            ContentUnavailableView {
                Label("No boards here yet", systemImage: "rectangle.and.pencil.and.ellipsis")
            } description: {
                Text("Make a board, or import a PDF, a picture or a MiroBoard backup.")
            } actions: {
                HStack {
                    Button("New Board") { newBoard() }.buttonStyle(.borderedProminent)
                    Button("Start from a Template") {
                        if unlock.allowsBoard(count: store.boards.count) { showTemplates = true } else { showUnlock = true }
                    }.buttonStyle(.bordered)
                }
            }
        } else {
            ContentUnavailableView.search(text: search)
        }
    }

    @ViewBuilder private func boardMenu(_ b: BoardMeta) -> some View {
        Button { open = OpenBoard(id: b.id) } label: { Label("Open", systemImage: "arrow.up.forward.square") }
        Button { nameField = b.name; renamingBoard = b } label: { Label("Rename", systemImage: "pencil") }
        Menu {
            Button { store.move(b.id, to: nil) } label: { Label("Unfiled", systemImage: b.folder == nil ? "checkmark" : "tray") }
            ForEach(store.flatFolders()) { item in
                Button { store.move(b.id, to: item.id) } label: {
                    Label(item.indentedName, systemImage: b.folder == item.id ? "checkmark" : "folder")
                }
            }
        } label: { Label("Move to", systemImage: "folder") }
        Button {
            guard unlock.allowsBoard(count: store.boards.count) else { showUnlock = true; return }
            if store.duplicate(b.id) != nil { message = "Duplicated" }
        } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { exportPDF(b) } label: { Label("Export PDF", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { deletingBoard = b } label: { Label("Delete", systemImage: "trash") }
    }

    // MARK: Actions

    /// A request from Siri or the Shortcuts app.
    private func handle(_ r: AppRouter.Request?) {
        guard let r = r else { return }
        router.request = nil
        switch r {
        case .newBoard:
            if open != nil { open = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { newBoard() } } else { newBoard() }
        case .openLatest:
            if let b = store.boards.max(by: { $0.updated < $1.updated }) {
                if open?.id != b.id { open = OpenBoard(id: b.id) }
            }
        }
    }

    private func newBoard() {
        guard unlock.allowsBoard(count: store.boards.count) else { showUnlock = true; return }
        let b = store.createBoard(folder: currentFolderID)
        open = OpenBoard(id: b.id)
    }

    private func exportPDF(_ b: BoardMeta) {
        let (file, drawing) = store.loadBoard(b.id)
        if let url = BoardRenderer.pdf(boards: [(b.id, b.name, file, drawing)], store: store, fileName: b.name) {
            share = SharedFile(url: url)
        } else {
            message = "Couldn't make the PDF."
        }
    }

    private func backup() {
        busy = true
        DispatchQueue.main.async {
            defer { busy = false }
            do { share = SharedFile(url: try Transfer.backup(store: store)) }
            catch { message = "Couldn't make the backup." }
        }
    }

    private func importFiles(_ urls: [URL]) {
        var made: [BoardMeta] = []
        var notes: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let type = UTType(filenameExtension: url.pathExtension.lowercased())
            if type?.conforms(to: .json) == true {
                do {
                    let r = try Transfer.restore(url, into: store)
                    var parts: [String] = []
                    if r.added > 0 { parts.append("\(r.added) board\(r.added == 1 ? "" : "s") added") }
                    if r.updated > 0 { parts.append("\(r.updated) updated") }
                    if r.kept > 0 { parts.append("\(r.kept) already up to date") }
                    notes.append(parts.isEmpty ? "The backup has no boards." : "Restored: " + parts.joined(separator: ", "))
                } catch {
                    notes.append(error.localizedDescription)
                }
            } else if !unlock.allowsBoard(count: store.boards.count) {
                showUnlock = true
            } else if type?.conforms(to: .pdf) == true {
                if let b = Transfer.importPDF(url, into: store, folder: currentFolderID) { made.append(b) }
                else { notes.append("Couldn't open “\(url.lastPathComponent)”.") }
            } else {
                if let b = Transfer.importImage(url, into: store, folder: currentFolderID) { made.append(b) }
                else { notes.append("Couldn't open “\(url.lastPathComponent)”.") }
            }
        }
        if made.count == 1, notes.isEmpty { open = OpenBoard(id: made[0].id) }
        else if !made.isEmpty { notes.insert("Imported \(made.count) boards", at: 0) }
        if !notes.isEmpty { message = notes.joined(separator: " · ") }
        SearchIndex.shared.fillIn(store: store)
    }
}

struct BoardCard: View {
    let board: BoardMeta
    let thumb: UIImage?
    let version: Int
    var match: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                Color(uiColor: Palette.canvas.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)))
                if let t = thumb {
                    Image(uiImage: t).resizable().scaledToFill()
                } else {
                    Image(systemName: "scribble.variable").font(.largeTitle).foregroundStyle(.tertiary)
                }
            }
            .aspectRatio(4 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.black.opacity(0.08)))
            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
            .id(version)
            VStack(alignment: .leading, spacing: 2) {
                Text(board.name).font(.headline).lineLimit(1)
                if let m = match {
                    Label(m, systemImage: "text.magnifyingglass")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text(board.updatedDate, format: .relative(presentation: .named))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
    }
}
