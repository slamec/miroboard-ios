import AppIntents
import SwiftUI

/// What a Shortcut or Siri asked the app to do; the library acts on it when it appears.
final class AppRouter: ObservableObject {
    static let shared = AppRouter()
    enum Request: Equatable { case newBoard, openLatest }
    @Published var request: Request?
}

struct NewBoardIntent: AppIntent {
    static var title: LocalizedStringResource = "New Board"
    static var description = IntentDescription("Opens MiroBoard with a new, empty board.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.request = .newBoard
        return .result()
    }
}

struct OpenLatestBoardIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Latest Board"
    static var description = IntentDescription("Opens the board you edited last.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.request = .openLatest
        return .result()
    }
}

struct MiroBoardShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewBoardIntent(),
                    phrases: ["New board in \(.applicationName)", "Start a \(.applicationName) board"],
                    shortTitle: "New Board", systemImageName: "plus.square")
        AppShortcut(intent: OpenLatestBoardIntent(),
                    phrases: ["Open my latest \(.applicationName) board", "Continue in \(.applicationName)"],
                    shortTitle: "Latest Board", systemImageName: "clock.arrow.circlepath")
    }
}
