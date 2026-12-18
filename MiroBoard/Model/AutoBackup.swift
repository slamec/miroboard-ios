import Foundation
import UIKit

/// Automatic backups into a folder the person picks once (usually in iCloud Drive).
/// Writes "MiroBoard backup.json" (always the newest) and one dated copy per day, keeping
/// the last 14 days. Runs when a board is closed and when the app goes to the background,
/// only if something changed since the last backup.
final class AutoBackup: ObservableObject {
    @Published private(set) var folderName: String?
    @Published private(set) var lastBackup: Date?
    @Published private(set) var problem: String?
    @Published private(set) var working = false

    private let defaults = UserDefaults.standard
    private let bookmarkKey = "backupFolderBookmark"
    private let lastKey = "backupLast"
    private let keepDays = 14

    init() {
        lastBackup = defaults.object(forKey: lastKey) as? Date
        if let url = resolveFolder() { folderName = Self.displayName(url) }
    }

    var isOn: Bool { folderName != nil }

    // MARK: Folder

    /// Remembers a folder chosen in the Files picker.
    func setFolder(_ url: URL, store: LibraryStore) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(data, forKey: bookmarkKey)
            folderName = Self.displayName(url)
            problem = nil
        } catch {
            problem = "Couldn't use that folder."
            return
        }
        backup(store: store, force: true)
    }

    func turnOff() {
        defaults.removeObject(forKey: bookmarkKey)
        folderName = nil
        problem = nil
    }

    private func resolveFolder() -> URL? {
        guard let data = defaults.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(fresh, forKey: bookmarkKey)
        }
        return url
    }

    private static func displayName(_ url: URL) -> String {
        let path = url.path
        if path.contains("Mobile Documents") || path.contains("CloudDocs") { return "iCloud Drive › " + url.lastPathComponent }
        return url.lastPathComponent
    }

    // MARK: Backing up

    /// Backs up when something changed since the last backup (or always, when forced).
    func backup(store: LibraryStore, force: Bool = false) {
        guard !working, let folder = resolveFolder() else { return }
        let newest = store.boards.map(\.updated).max() ?? 0
        if !force, let last = lastBackup, newest <= last.timeIntervalSince1970 * 1000 { return }

        working = true
        let app = UIApplication.shared
        var task: UIBackgroundTaskIdentifier = .invalid
        task = app.beginBackgroundTask(withName: "MiroBoard backup") {
            app.endBackgroundTask(task); task = .invalid
        }
        defer {
            working = false
            if task != .invalid { app.endBackgroundTask(task) }
        }

        let temp: URL
        do { temp = try Transfer.backup(store: store) } catch {
            problem = "Couldn't make the backup."
            return
        }
        defer { try? FileManager.default.removeItem(at: temp) }

        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let latest = folder.appendingPathComponent("MiroBoard backup.json")
        let daily = folder.appendingPathComponent("MiroBoard backup \(f.string(from: Date())).json")
        var failed = false
        for target in [latest, daily] {
            if !write(temp, to: target) { failed = true }
        }
        if failed {
            problem = "Couldn't save to \(folderName ?? "the folder"). Choose the folder again."
            return
        }
        prune(folder)
        problem = nil
        lastBackup = Date()
        defaults.set(lastBackup, forKey: lastKey)
    }

    /// Copies through a file coordinator, as iCloud Drive expects.
    private func write(_ source: URL, to target: URL) -> Bool {
        var ok = false
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordError) { url in
            do {
                let data = try Data(contentsOf: source)
                try data.write(to: url, options: .atomic)
                ok = true
            } catch {
                ok = false
            }
        }
        return ok && coordError == nil
    }

    /// Keeps only the newest dated copies.
    private func prune(_ folder: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let dated = names.filter { $0.hasPrefix("MiroBoard backup 2") && $0.hasSuffix(".json") }.sorted()
        guard dated.count > keepDays else { return }
        for name in dated.prefix(dated.count - keepDays) {
            let url = folder.appendingPathComponent(name)
            var err: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &err) { u in
                try? FileManager.default.removeItem(at: u)
            }
        }
    }
}
