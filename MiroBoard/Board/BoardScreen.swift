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

struct BoardScreen: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let boardID: String

    @StateObject private var model = BoardModel()
    @State private var title = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var share: SharedFile?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            BoardCanvasView(store: store, boardID: boardID, model: model)
                .ignoresSafeArea()
                .navigationTitle($title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarRole(.editor)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar { toolbar }
                .onAppear { title = store.board(boardID)?.name ?? "Untitled" }
                .onChange(of: title) { newValue in store.rename(boardID, to: newValue) }
                .onChange(of: photos) { items in loadPhotos(items) }
                .sheet(item: $share) { ShareSheet(url: $0.url).ignoresSafeArea() }
                .toast($message)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { dismiss() } label: {
                Label("Boards", systemImage: "chevron.backward")
                    .labelStyle(.titleAndIcon)
            }
            .accessibilityIdentifier("back")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { model.canvas?.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo)
                .accessibilityLabel("Undo")
            Button { model.canvas?.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!model.canRedo)
                .accessibilityLabel("Redo")

            Picker("Mode", selection: Binding(get: { model.mode }, set: { model.canvas?.setMode($0) })) {
                Image(systemName: "pencil.tip").tag(BoardCanvas.Mode.draw).accessibilityLabel("Draw")
                Image(systemName: "hand.point.up.left").tag(BoardCanvas.Mode.select).accessibilityLabel("Select")
            }
            .pickerStyle(.segmented)
            .frame(width: 104)
            .accessibilityIdentifier("mode")

            Menu {
                Button { model.canvas?.addNote() } label: { Label("Sticky Note", systemImage: "note.text") }
                Button { model.canvas?.addText() } label: { Label("Text", systemImage: "textformat") }
                Menu {
                    ForEach(ShapeKind.allCases) { k in
                        Button { model.canvas?.addShape(k) } label: { Label(k.label, systemImage: k.symbol) }
                    }
                } label: { Label("Shape", systemImage: "square.on.circle") }
                Button { model.canvas?.paste(at: nil) } label: { Label("Paste", systemImage: "doc.on.clipboard") }
            } label: {
                Image(systemName: "plus.circle")
            }
            .accessibilityIdentifier("add")

            PhotosPicker(selection: $photos, maxSelectionCount: 10, matching: .images) {
                Image(systemName: "photo")
            }
            .accessibilityLabel("Add photos")

            Menu {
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
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityIdentifier("more")
        }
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
