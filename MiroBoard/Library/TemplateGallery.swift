import SwiftUI

/// Pick a template to start a new board from.
struct TemplateGallery: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let folder: String?
    let onMade: (BoardMeta) -> Void
    @State private var previews: [String: UIImage] = [:]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 280), spacing: 18)], spacing: 22) {
                    ForEach(BoardTemplate.all) { t in
                        Button {
                            let b = t.make(in: store, folder: folder)
                            dismiss()
                            onMade(b)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack {
                                    Color(uiColor: Palette.canvas.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)))
                                    if let img = previews[t.id] {
                                        Image(uiImage: img).resizable().scaledToFill()
                                    } else {
                                        Image(systemName: t.symbol).font(.largeTitle).foregroundStyle(.tertiary)
                                    }
                                }
                                .aspectRatio(4 / 3, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.black.opacity(0.08)))
                                Label(t.name, systemImage: t.symbol).font(.headline)
                                Text(t.blurb).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("template-\(t.id)")
                    }
                }
                .padding(20)
            }
            .navigationTitle("Templates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task {
                for t in BoardTemplate.all where previews[t.id] == nil {
                    previews[t.id] = t.preview(store: store)
                }
            }
        }
    }
}
