import SwiftUI
import UniformTypeIdentifiers

/// Where automatic backups go, when the last one ran, and a manual "Back Up Now".
struct BackupSettings: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var backup: AutoBackup
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var share: SharedFile?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let name = backup.folderName {
                        LabeledContent("Folder", value: name)
                        LabeledContent("Last backup") {
                            if backup.working { ProgressView() }
                            else if let d = backup.lastBackup { Text(d, format: .relative(presentation: .named)) }
                            else { Text("Not yet") }
                        }
                        Button("Sync Now") { backup.pull(store: store); backup.backup(store: store, force: true) }
                            .disabled(backup.working)
                        Button("Choose Another Folder…") { choosing = true }
                        Button("Turn Off Automatic Backups", role: .destructive) { backup.turnOff() }
                    } else {
                        Button { choosing = true } label: {
                            Label("Choose a Folder in iCloud Drive…", systemImage: "icloud.and.arrow.up")
                        }
                        .accessibilityIdentifier("chooseBackupFolder")
                    }
                    if let p = backup.problem {
                        Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                } header: {
                    Text("iCloud Drive backup and sync")
                } footer: {
                    Text("MiroBoard saves all your boards into this folder whenever you close a board or leave the app, keeping “MiroBoard backup.json” up to date plus one copy a day for the last 14 days. Choose the same folder in MiroBoard on your Mac and each copy takes in the other's changes when it opens. Each board keeps whichever copy was edited last; deleting a board on one device doesn't delete it on the other.")
                }
                Section {
                    Button { if let url = try? Transfer.backup(store: store) { share = SharedFile(url: url) } } label: {
                        Label("Share a Backup File…", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text("A backup file also opens in MiroBoard on the web, and the other way round.")
                }
            }
            .navigationTitle("Backups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { backup.setFolder(url, store: store) }
            }
            .sheet(item: $share) { ShareSheet(url: $0.url).ignoresSafeArea() }
        }
    }
}
