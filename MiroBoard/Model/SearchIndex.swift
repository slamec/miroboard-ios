import Foundation
import PencilKit
import UIKit
import Vision

/// Makes boards searchable by what is on them: the text of notes, text boxes and shapes, plus
/// handwriting, read from the ink with Apple's on-device text recognition. Nothing leaves the
/// device. The result is stored with the board in the library, so searching is instant.
final class SearchIndex {
    static let shared = SearchIndex()
    private let queue = DispatchQueue(label: "MiroBoard.search", qos: .utility)
    private var pending = Set<String>()

    /// Re-reads one board (after it was edited) in the background.
    func update(_ boardID: String, file: BoardFile, drawing: PKDrawing, store: LibraryStore) {
        guard !pending.contains(boardID) else { return }
        pending.insert(boardID)
        let typed = SearchIndex.typedText(file)
        queue.async { [weak self, weak store] in
            let written = SearchIndex.handwriting(drawing)
            let text = SearchIndex.clean(typed + "\n" + written)
            DispatchQueue.main.async {
                self?.pending.remove(boardID)
                store?.setSearchText(boardID, text)
            }
        }
    }

    /// Indexes boards that have never been read (older boards, restored backups), one at a time.
    func fillIn(store: LibraryStore) {
        for b in store.boards where b.text == nil && !pending.contains(b.id) {
            let (file, drawing) = store.loadBoard(b.id)
            update(b.id, file: file, drawing: drawing, store: store)
        }
    }

    static func typedText(_ file: BoardFile) -> String {
        file.items.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func clean(_ s: String) -> String {
        let collapsed = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return String(collapsed.joined(separator: " · ").prefix(6000))
    }

    /// Handwriting on a board, read in tiles so that small writing on big boards is still legible.
    static func handwriting(_ drawing: PKDrawing) -> String {
        guard !drawing.strokes.isEmpty else { return "" }
        let bounds = drawing.bounds.insetBy(dx: -20, dy: -20)
        let tile: CGFloat = 1100
        var lines: [String] = []
        var y = bounds.minY
        var tiles = 0
        while y < bounds.maxY && tiles < 36 {
            var x = bounds.minX
            while x < bounds.maxX && tiles < 36 {
                let r = CGRect(x: x, y: y, width: min(tile, bounds.maxX - x), height: min(tile, bounds.maxY - y))
                let inTile = drawing.strokes.contains { $0.renderBounds.intersects(r) }
                if inTile, let cg = render(drawing, r) { lines.append(contentsOf: recognise(cg)) }
                tiles += 1
                // Overlap tiles a little so words on a seam are read whole in one of them.
                x += tile - 120
            }
            y += tile - 120
        }
        return lines.joined(separator: "\n")
    }

    /// Ink in dark grey on white: recognition works best with plain contrast.
    private static func render(_ drawing: PKDrawing, _ rect: CGRect) -> CGImage? {
        let scale: CGFloat = 1.6
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let size = CGSize(width: rect.width * scale, height: rect.height * scale)
        let light = UITraitCollection(userInterfaceStyle: .light)
        var ink: UIImage?
        light.performAsCurrent { ink = drawing.image(from: rect, scale: scale) }
        guard let inkImage = ink else { return nil }
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { c in
            UIColor.white.setFill()
            c.fill(CGRect(origin: .zero, size: size))
            inkImage.draw(in: CGRect(origin: .zero, size: size))
        }
        return img.cgImage
    }

    private static func recognise(_ image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let wanted = ["cs-CZ", "en-US", "de-DE", "sk-SK"]
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let langs = wanted.filter { supported.contains($0) }
        if langs.isEmpty { request.automaticallyDetectsLanguage = true } else { request.recognitionLanguages = langs }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first }
            .filter { $0.confidence > 0.3 }
            .map(\.string)
    }
}
