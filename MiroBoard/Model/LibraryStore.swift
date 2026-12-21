import Foundation
import PencilKit
import SwiftUI

enum LibraryFilter: Hashable {
    case all, unfiled, folder(String)
}

enum BoardSort: String, CaseIterable, Identifiable {
    case recent, name, created
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recent: return "Last edited"
        case .name: return "Name"
        case .created: return "Date created"
        }
    }
}

/// Folders, boards and their files. Everything lives in the app's Documents folder:
///   MiroBoard/library.json                 folders and the board list
///   MiroBoard/Boards/<id>/board.json       notes, text, shapes, photos, last view
///   MiroBoard/Boards/<id>/drawing.pkd      the ink (PencilKit)
///   MiroBoard/Boards/<id>/images/…         photos
///   MiroBoard/Boards/<id>/thumb.png        library preview
final class LibraryStore: ObservableObject {
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var boards: [BoardMeta] = []
    @Published private(set) var thumbVersion: [String: Int] = [:]

    let root: URL
    private let fm = FileManager.default
    private var thumbCache: [String: UIImage] = [:]

    init(root: URL? = nil) {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.root = root ?? docs.appendingPathComponent("MiroBoard", isDirectory: true)
        try? fm.createDirectory(at: boardsDir, withIntermediateDirectories: true)
        load()
        if boards.isEmpty && folders.isEmpty && !fm.fileExists(atPath: libraryURL.path) {
            SampleBoard.create(in: self)
        }
    }

    private var libraryURL: URL { root.appendingPathComponent("library.json") }
    private var boardsDir: URL { root.appendingPathComponent("Boards", isDirectory: true) }
    func dir(_ id: String) -> URL { boardsDir.appendingPathComponent(id, isDirectory: true) }
    func imagesDir(_ id: String) -> URL { dir(id).appendingPathComponent("images", isDirectory: true) }

    // MARK: Library file

    private func load() {
        guard let data = try? Data(contentsOf: libraryURL),
              let lib = try? JSONDecoder().decode(LibraryFile.self, from: data) else { return }
        folders = lib.folders
        boards = lib.boards
    }

    private func saveLibrary() {
        let lib = LibraryFile(folders: folders, boards: boards)
        if let data = try? JSONEncoder().encode(lib) {
            try? data.write(to: libraryURL, options: .atomic)
        }
    }

    // MARK: Queries

    func board(_ id: String) -> BoardMeta? { boards.first { $0.id == id } }
    func folder(_ id: String?) -> Folder? { folders.first { $0.id == id } }

    func boards(for filter: LibraryFilter, search: String = "", sort: BoardSort = .recent) -> [BoardMeta] {
        var list = boards.filter { b in
            switch filter {
            case .all: return true
            case .unfiled: return b.folder == nil || folder(b.folder) == nil
            case .folder(let f): return b.folder == f
            }
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            list = list.filter { $0.name.range(of: q, options: opts) != nil || ($0.text?.range(of: q, options: opts) != nil) }
        }
        switch sort {
        case .recent: list.sort { $0.updated > $1.updated }
        case .created: list.sort { $0.created > $1.created }
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return list
    }

    func count(_ filter: LibraryFilter) -> Int { boards(for: filter).count }

    // MARK: Boards

    @discardableResult
    func createBoard(name: String = "Untitled", folder: String? = nil, file: BoardFile = BoardFile(), drawing: PKDrawing = PKDrawing()) -> BoardMeta {
        var meta = BoardMeta(name: name, folder: folder)
        meta.updated = nowMillis()
        try? fm.createDirectory(at: imagesDir(meta.id), withIntermediateDirectories: true)
        saveBoard(meta.id, file: file, drawing: drawing, touch: false)
        boards.append(meta)
        saveLibrary()
        return meta
    }

    /// Adds a board as it was saved elsewhere (a backup), keeping its id and dates.
    func insertImported(_ meta: BoardMeta) {
        if let i = boards.firstIndex(where: { $0.id == meta.id }) { boards[i] = meta } else { boards.append(meta) }
        saveLibrary()
    }

    func rename(_ id: String, to name: String) {
        update(id) { $0.name = name.isEmpty ? "Untitled" : name }
    }

    func move(_ id: String, to folder: String?) {
        update(id, touch: false) { $0.folder = folder }
    }

    func setBackground(_ id: String, _ bg: BoardBackground) {
        update(id) { $0.bg = bg }
    }

    func touch(_ id: String) { update(id) { _ in } }

    /// Stores what was read from a board, without counting as an edit.
    func setSearchText(_ id: String, _ text: String) {
        guard let i = boards.firstIndex(where: { $0.id == id }), boards[i].text != text else { return }
        boards[i].text = text
        saveLibrary()
    }

    private func update(_ id: String, touch: Bool = true, _ change: (inout BoardMeta) -> Void) {
        guard let i = boards.firstIndex(where: { $0.id == id }) else { return }
        change(&boards[i])
        if touch { boards[i].updated = nowMillis() }
        saveLibrary()
    }

    func delete(_ id: String) {
        boards.removeAll { $0.id == id }
        try? fm.removeItem(at: dir(id))
        thumbCache[id] = nil
        saveLibrary()
    }

    @discardableResult
    func duplicate(_ id: String) -> BoardMeta? {
        guard let src = board(id) else { return nil }
        var copy = BoardMeta(name: src.name + " copy", folder: src.folder)
        copy.bg = src.bg
        do { try fm.copyItem(at: dir(id), to: dir(copy.id)) } catch { return nil }
        boards.append(copy)
        saveLibrary()
        thumbVersion[copy.id, default: 0] += 1
        return copy
    }

    // MARK: Folders

    @discardableResult
    func createFolder(_ name: String, in parent: String? = nil) -> Folder {
        let f = Folder(name: name.isEmpty ? "New folder" : name, parent: parent, color: folder(parent)?.color)
        folders.append(f)
        saveLibrary()
        return f
    }

    /// Folders directly inside `parent` (nil = top level), by name.
    func subfolders(of parent: String?) -> [Folder] {
        folders.filter { $0.parent == parent || (parent == nil && $0.parent != nil && folder($0.parent) == nil) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The folder tree for the sidebar.
    func folderTree(_ parent: String? = nil) -> [FolderNode] {
        subfolders(of: parent).map { f in
            let kids = folderTree(f.id)
            return FolderNode(folder: f, children: kids.isEmpty ? nil : kids)
        }
    }

    /// The folder and everything inside it, at any depth.
    func descendants(of id: String) -> Set<String> {
        var out: Set<String> = [id]
        var frontier = [id]
        while let next = frontier.popLast() {
            for f in folders where f.parent == next && !out.contains(f.id) { out.insert(f.id); frontier.append(f.id) }
        }
        return out
    }

    /// "Work › Clients" for a folder.
    func path(_ id: String?) -> String {
        var names: [String] = []
        var cur = folder(id)
        var guardCount = 0
        while let f = cur, guardCount < 20 { names.insert(f.name, at: 0); cur = folder(f.parent); guardCount += 1 }
        return names.joined(separator: " › ")
    }

    /// Every folder with its depth, in tree order (for "Move to" menus).
    struct FlatFolder: Identifiable {
        let folder: Folder
        let depth: Int
        var id: String { folder.id }
        var indentedName: String { String(repeating: "   ", count: depth) + folder.name }
    }

    func flatFolders() -> [FlatFolder] {
        var out: [FlatFolder] = []
        func walk(_ parent: String?, _ depth: Int) {
            for f in subfolders(of: parent) { out.append(FlatFolder(folder: f, depth: depth)); walk(f.id, depth + 1) }
        }
        walk(nil, 0)
        return out
    }

    func moveFolder(_ id: String, into parent: String?) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        if let p = parent, descendants(of: id).contains(p) { return }   // never into itself
        folders[i].parent = parent
        saveLibrary()
    }

    func setFolderColor(_ id: String, _ color: String?) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].color = color
        saveLibrary()
    }

    func renameFolder(_ id: String, to name: String) {
        guard let i = folders.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        folders[i].name = name
        saveLibrary()
    }

    /// Removes the folder; its boards and subfolders move up to the folder it was in.
    func deleteFolder(_ id: String) {
        let parent = folder(id)?.parent
        folders.removeAll { $0.id == id }
        for i in folders.indices where folders[i].parent == id { folders[i].parent = parent }
        for i in boards.indices where boards[i].folder == id { boards[i].folder = parent }
        saveLibrary()
    }

    func addFolderIfMissing(_ f: Folder) {
        if !folders.contains(where: { $0.id == f.id }) { folders.append(f); saveLibrary() }
    }

    // MARK: Board files

    func loadBoard(_ id: String) -> (BoardFile, PKDrawing) {
        let d = dir(id)
        var file = BoardFile()
        if let data = try? Data(contentsOf: d.appendingPathComponent("board.json")),
           let f = try? JSONDecoder().decode(BoardFile.self, from: data) { file = f }
        var drawing = PKDrawing()
        if let data = try? Data(contentsOf: d.appendingPathComponent("drawing.pkd")),
           let dr = try? PKDrawing(data: data) { drawing = dr }
        return (file, drawing)
    }

    func saveBoard(_ id: String, file: BoardFile, drawing: PKDrawing, touch: Bool = true) {
        let d = dir(id)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: d.appendingPathComponent("board.json"), options: .atomic)
        }
        try? drawing.dataRepresentation().write(to: d.appendingPathComponent("drawing.pkd"), options: .atomic)
        if touch { self.touch(id) }
    }

    /// Stores a photo for a board and returns its file name.
    func addImage(to board: String, data: Data, ext: String) -> String {
        try? fm.createDirectory(at: imagesDir(board), withIntermediateDirectories: true)
        let name = makeID() + "." + ext
        try? data.write(to: imagesDir(board).appendingPathComponent(name), options: .atomic)
        return name
    }

    func imageURL(_ board: String, _ file: String) -> URL { imagesDir(board).appendingPathComponent(file) }

    func image(_ board: String, _ file: String?) -> UIImage? {
        guard let file = file else { return nil }
        return UIImage(contentsOfFile: imageURL(board, file).path)
    }

    // MARK: Thumbnails

    func thumbnail(_ id: String) -> UIImage? {
        if let t = thumbCache[id] { return t }
        let t = UIImage(contentsOfFile: dir(id).appendingPathComponent("thumb.png").path)
        thumbCache[id] = t
        return t
    }

    func setThumbnail(_ id: String, _ image: UIImage) {
        thumbCache[id] = image
        try? image.pngData()?.write(to: dir(id).appendingPathComponent("thumb.png"), options: .atomic)
        thumbVersion[id, default: 0] += 1
    }

    /// Draws previews for boards that have none (after an import or restore).
    func ensureThumbnails() {
        for b in boards where thumbnail(b.id) == nil {
            let (file, drawing) = loadBoard(b.id)
            if let img = BoardRenderer.thumbnail(boardID: b.id, file: file, drawing: drawing, background: b.background, store: self) {
                setThumbnail(b.id, img)
            }
        }
    }
}
