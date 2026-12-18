import SwiftUI

@main
struct MiroBoardApp: App {
    @StateObject private var store: LibraryStore = {
        // UI tests start from an empty library each time.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uitest") {
            let s = LibraryStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("uitest-" + UUID().uuidString))
            if args.contains("-demo") { DemoContent.create(in: s) }
            return s
        }
        return LibraryStore()
    }()

    @StateObject private var backup = AutoBackup()
    @StateObject private var unlock = Unlock()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(store)
                .environmentObject(backup)
                .environmentObject(unlock)
                .tint(Color(uiColor: Palette.accent))
        }
        .onChange(of: phase) { p in
            if p == .background { backup.backup(store: store) }
            if p == .active { backup.pull(store: store) }
        }
    }
}

/// A file to hand to the share sheet (Save to Files, AirDrop, Mail…).
struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A short message that fades away at the bottom of the screen.
struct ToastModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let m = message {
                Text(m)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                    .padding(.bottom, 28)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: m) {
                        try? await Task.sleep(nanoseconds: 2_800_000_000)
                        withAnimation { message = nil }
                    }
            }
        }
        .animation(.spring(duration: 0.3), value: message)
    }
}

extension View {
    func toast(_ message: Binding<String?>) -> some View { modifier(ToastModifier(message: message)) }
}
