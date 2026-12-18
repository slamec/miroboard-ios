import SwiftUI
import PhotosUI

/// Mirrors the board's state for the toolbar.
final class BoardModel: ObservableObject {
    weak var canvas: BoardCanvas?
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var mode: BoardCanvas.Mode = .draw
    @Published var fingerDraws = false
    @Published var background: BoardBackground = .dots

    func refresh() {
        guard let c = canvas else { return }
        canUndo = c.canUndo
        canRedo = c.canRedo
        mode = c.mode
        fingerDraws = c.fingerDraws
        background = c.currentBackground
    }
}

struct BoardCanvasView: UIViewControllerRepresentable {
    let store: LibraryStore
    let boardID: String
    let model: BoardModel

    func makeUIViewController(context: Context) -> BoardCanvas {
        let vc = BoardCanvas(store: store, boardID: boardID)
        vc.onStateChange = { [weak model] in model?.refresh() }
        model.canvas = vc
        DispatchQueue.main.async { model.refresh() }
        return vc
    }

    func updateUIViewController(_ vc: BoardCanvas, context: Context) {}
}

/// A board, full screen, with a floating glass toolbar on top.
struct BoardScreen: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    let boardID: String

    @StateObject private var model = BoardModel()
    @State private var title = ""
    @State private var renaming = false
    @State private var nameField = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickingPhotos = false
    private var compact: Bool { sizeClass == .compact }
    @State private var share: SharedFile?
    @State private var message: String?

    var body: some View {
        ZStack(alignment: .top) {
            Color(uiColor: Palette.canvas).ignoresSafeArea()
            BoardCanvasView(store: store, boardID: boardID, model: model)
                .ignoresSafeArea()
            toolbar
                .padding(.horizontal, 16)
                .padding(.top, 8)
        }
        .onAppear { title = store.board(boardID)?.name ?? "Untitled" }
        .onChange(of: photos) { items in loadPhotos(items) }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 10, matching: .images)
        .sheet(item: $share) { ShareSheet(url: $0.url).ignoresSafeArea() }
        .alert("Rename Board", isPresented: $renaming) {
            TextField("Name", text: $nameField)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                store.rename(boardID, to: nameField)
                title = store.board(boardID)?.name ?? nameField
            }
        }
        .toast($message)
        .statusBarHidden(false)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                Button { dismiss() } label: {
                    Label("Boards", systemImage: "chevron.backward")
                        .labelStyle(.iconOnly)
                        .frame(width: 40, height: 40)
                }
                .accessibilityIdentifier("back")
                .accessibilityLabel("Boards")
                Button { nameField = title; renaming = true } label: {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .padding(.trailing, 14)
                        .frame(maxWidth: compact ? 120 : 320, alignment: .leading)
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("title")
            }
            .glassPill()

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                iconButton("arrow.uturn.backward", "Undo", enabled: model.canUndo) { model.canvas?.undo() }
                if compact {
                    // One button that switches between drawing and selecting.
                    let drawing = model.mode == .draw
                    Button { model.canvas?.setMode(drawing ? .select : .draw) } label: {
                        Image(systemName: drawing ? "pencil.tip" : "hand.point.up.left")
                            .frame(width: 40, height: 34)
                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    .accessibilityLabel(drawing ? "Drawing. Switch to Select" : "Selecting. Switch to Draw")
                    .accessibilityIdentifier("tb-Mode")
                } else {
                    iconButton("arrow.uturn.forward", "Redo", enabled: model.canRedo) { model.canvas?.redo() }
                    divider
                    modeButton(.draw, "pencil.tip", "Draw")
                    modeButton(.select, "hand.point.up.left", "Select")
                    divider
                }
                Menu {
                    Button { model.canvas?.addNote() } label: { Label("Sticky Note", systemImage: "note.text") }
                    Button { model.canvas?.addText() } label: { Label("Text", systemImage: "textformat") }
                    Menu {
                        ForEach(ShapeKind.allCases) { k in
                            Button { model.canvas?.addShape(k) } label: { Label(k.label, systemImage: k.symbol) }
                        }
                    } label: { Label("Shape", systemImage: "square.on.circle") }
                    Button { pickingPhotos = true } label: { Label("Photo", systemImage: "photo") }
                    Button { model.canvas?.paste(at: nil) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                } label: {
                    Image(systemName: "plus").frame(width: 40, height: 40)
                }
                .accessibilityIdentifier("add")
                .accessibilityLabel("Add")
                Menu {
                    if compact {
                        Button { model.canvas?.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                            .disabled(!model.canRedo)
                    }
                    Picker("Background", selection: Binding(get: { model.background }, set: { model.canvas?.setBackground($0) })) {
                        ForEach(BoardBackground.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle(isOn: Binding(get: { model.fingerDraws }, set: { model.canvas?.setFingerDraws($0) })) {
                        Label("Draw with Finger", systemImage: "hand.draw")
                    }
                    Button { model.canvas?.zoomToFit() } label: { Label("Show Everything", systemImage: "arrow.up.left.and.arrow.down.right") }
                    Divider()
                    Button {
                        if let url = model.canvas?.exportPDF() { share = SharedFile(url: url) } else { message = "Couldn't make the PDF." }
                    } label: { Label("Export PDF", systemImage: "square.and.arrow.up") }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 40, height: 40)
                }
                .accessibilityIdentifier("more")
                .accessibilityLabel("More")
            }
            .padding(.horizontal, 4)
            .glassPill()
        }
        .font(.system(size: 17, weight: .medium))
    }

    private var divider: some View {
        Rectangle().fill(.separator).frame(width: 1, height: 22).padding(.horizontal, 4)
    }

    private func iconButton(_ symbol: String, _ label: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 40, height: 40)
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier("tb-" + label)
    }

    private func modeButton(_ m: BoardCanvas.Mode, _ symbol: String, _ label: String) -> some View {
        let on = model.mode == m
        return Button { model.canvas?.setMode(m) } label: {
            Image(systemName: symbol)
                .frame(width: 40, height: 34)
                .background(on ? Color.accentColor.opacity(0.18) : .clear, in: Capsule())
                .foregroundStyle(on ? Color.accentColor : Color.primary)
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier("tb-" + label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var images: [UIImage] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    images.append(img)
                }
            }
            await MainActor.run {
                model.canvas?.addImages(images)
                photos = []
            }
        }
    }
}

extension View {
    /// A floating glass capsule for toolbar groups.
    func glassPill() -> some View {
        self
            .frame(height: 48)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
    }
}
