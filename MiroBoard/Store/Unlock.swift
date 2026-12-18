import StoreKit
import SwiftUI

/// The free version holds a few boards; one purchase unlocks the rest for good.
///
/// The limit applies only to the App Store build (compiled with STORE). The Swift Playground
/// copy has no limit, so the developer's own app never asks him to pay.
@MainActor
final class Unlock: ObservableObject {
    static let productID = "cz.kopecky.miroboard.unlock"
    static let freeBoards = 3

    @Published private(set) var unlocked: Bool
    @Published private(set) var product: Product?
    @Published private(set) var busy = false
    @Published var problem: String?

    private var updates: Task<Void, Never>?

    init() {
        #if STORE
        unlocked = UserDefaults.standard.bool(forKey: "unlocked")
        #else
        unlocked = true
        #endif
        #if STORE
        if ProcessInfo.processInfo.arguments.contains("-unlocked") { unlocked = true }
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result {
                    await t.finish()
                    await self?.refresh()
                }
            }
        }
        Task { await load() }
        #endif
    }

    deinit { updates?.cancel() }

    /// Whether one more board may be made, given how many there are.
    func allowsBoard(count: Int) -> Bool { unlocked || count < Self.freeBoards }

    var price: String { product?.displayPrice ?? "" }

    func load() async {
        do {
            product = try await Product.products(for: [Self.productID]).first
        } catch {
            product = nil
        }
        await refresh()
    }

    /// Reads what was bought, even offline (StoreKit keeps it on the device).
    func refresh() async {
        var owned = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let t) = result, t.productID == Self.productID, t.revocationDate == nil { owned = true }
        }
        if owned || ProcessInfo.processInfo.arguments.contains("-unlocked") {
            unlocked = true
        } else if product != nil {
            // Only take the unlock away when the store answered.
            unlocked = false
        }
        UserDefaults.standard.set(unlocked, forKey: "unlocked")
    }

    func buy() async {
        guard let product = product else {
            problem = "The App Store can't be reached right now. Try again later."
            await load()
            return
        }
        busy = true
        defer { busy = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                if case .verified(let t) = verification {
                    await t.finish()
                    unlocked = true
                    UserDefaults.standard.set(true, forKey: "unlocked")
                } else {
                    problem = "The purchase couldn't be verified."
                }
            case .pending:
                problem = "The purchase is waiting for approval."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            problem = "The purchase didn't go through. Try again."
        }
    }

    func restore() async {
        busy = true
        defer { busy = false }
        try? await AppStore.sync()
        await refresh()
        if !unlocked { problem = "No earlier purchase was found for this Apple Account." }
    }
}

/// Shown when the free boards are used up.
struct UnlockSheet: View {
    @EnvironmentObject private var unlock: Unlock
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "square.grid.2x2.fill")
                .font(.system(size: 54))
                .foregroundStyle(Color.accentColor)
                .padding(.top, 34)
            VStack(spacing: 8) {
                Text("Unlock unlimited boards")
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                Text("The free version holds \(Unlock.freeBoards) boards. One purchase unlocks as many boards and folders as you like, on all your devices. No subscription.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                feature("infinity", "Unlimited boards and folders")
                feature("pencil.tip", "Every pen, shape and note")
                feature("icloud.and.arrow.up", "Backups and sync through iCloud Drive")
                feature("heart", "Supports an independent developer")
            }
            .padding(.vertical, 4)

            Button {
                Task { await unlock.buy(); if unlock.unlocked { dismiss() } }
            } label: {
                Group {
                    if unlock.busy { ProgressView() }
                    else { Text(unlock.price.isEmpty ? "Unlock" : "Unlock for \(unlock.price)") }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(unlock.busy)
            .accessibilityIdentifier("buy")

            HStack(spacing: 24) {
                Button("Restore Purchase") { Task { await unlock.restore(); if unlock.unlocked { dismiss() } } }
                Button("Not Now") { dismiss() }
            }
            .font(.subheadline)
            .disabled(unlock.busy)

            if let p = unlock.problem {
                Text(p).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: 460)
        .presentationDetents([.large])
        .task { if unlock.product == nil { await unlock.load() } }
        .onDisappear { unlock.problem = nil }
    }

    private func feature(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 26)
        }
    }
}
