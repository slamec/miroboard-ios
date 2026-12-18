import Foundation
import UIKit

/// Automatic backups into a folder the person picks once (usually in iCloud Drive).
/// The same folder keeps several devices in step: when the app opens or comes back to the
/// front, it reads "MiroBoard backup.json" and takes every board that was changed later on
/// another device. Each board keeps whichever copy was edited last.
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
    private let pulledKey = "backupPulled"
    @Published private(set) var lastPull: Date?
    /// Set while a board is open, so its file isn't replaced under it.
    var boardOpen = false
    private let keepDays = 14

    init() {
        lastBackup = defaults.object(forKey: lastKey) as? Date
        lastPull = defaults.object(forKey: pulledKey) as? Date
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

    // MARK: Taking in changes from other devices

    /// Restores boards from the shared backup when it changed since the last look.
    /// Returns how many boards came in.
    @discardableResult
    func pull(store: LibraryStore) -> Int {
        guard !working, !boardOpen, let folder = resolveFolder() else { return 0 }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        // The newest backup in the folder: this app's own, or one saved there from MiroBoard on
        // the web (on an iPhone, Share → Save to Files).
        guard let file = newestBackup(in: folder) else { return 0 }
        // iCloud may only have a placeholder here: ask for the file and look again next time.
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        var modified: Date?
        var err: NSError?
        var copy: URL?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &err) { url in
            modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let m = modified, let last = lastPull, m <= last { return }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pull-\(UUID().uuidString).json")
            if (try? FileManager.default.copyItem(at: url, to: tmp)) != nil { copy = tmp }
        }
        guard let tmp = copy, let m = modified else { return 0 }
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let r = try? Transfer.restore(tmp, into: store) else { return 0 }
        lastPull = m
        defaults.set(m, forKey: pulledKey)
        return r.added + r.updated
    }

    private func newestBackup(in folder: URL) -> URL? {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let all = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: []) else { return nil }
        let backups = all.filter {
            let n = $0.lastPathComponent
            // iCloud placeholders are named ".<name>.icloud".
            let plain = n.hasPrefix(".") && n.hasSuffix(".icloud") ? String(n.dropFirst().dropLast(7)) : n
            return plain.hasPrefix("MiroBoard backup") && plain.hasSuffix(".json")
        }
        let dated = backups.map { u -> (URL, Date) in
            (u, (try? u.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast)
        }
        guard let best = dated.max(by: { $0.1 < $1.1 })?.0 else { return nil }
        let n = best.lastPathComponent
        if n.hasPrefix("."), n.hasSuffix(".icloud") {
            return best.deletingLastPathComponent().appendingPathComponent(String(n.dropFirst().dropLast(7)))
        }
        return best
    }

    /// Takes in other devices' changes, then saves this device's.
    func sync(store: LibraryStore) {
        pull(store: store)
        backup(store: store)
    }

    // MARK: Backing up

    /// Backs up when something changed since the last backup (or always, when forced).
    func backup(store: LibraryStore, force: Bool = false) {
        guard !working, let folder = resolveFolder() else { return }
        let newest = store.boards.map(\.updated).max() ?? 0
        if !force, let last = lastBackup, newest <= last.timeIntervalSince1970 * 1000 { return }
        // Never write over boards another device saved since we last looked.
        if !boardOpen { pull(store: store) }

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
        // Our own write is not news from another device.
        if let m = [latest, daily].compactMap({ (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }).max() {
            lastPull = m
            defaults.set(m, forKey: pulledKey)
        }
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
