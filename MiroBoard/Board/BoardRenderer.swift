import UIKit
import PencilKit

/// Draws boards off screen: library previews and PDF pages. Always in light colours, on paper.
enum BoardRenderer {
    private static let light = UITraitCollection(userInterfaceStyle: .light)

    /// Everything on a board, in canvas coordinates (null when empty).
    static func contentBounds(_ file: BoardFile, _ drawing: PKDrawing) -> CGRect {
        var r = drawing.strokes.isEmpty ? CGRect.null : drawing.bounds
        for it in file.items { r = r.union(it.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin)) }
        return r
    }

    /// Draws the part `rect` (canvas coordinates) of a board into the current context,
    /// which is already scaled so that `rect` fills it.
    static func draw(boardID: String, file: BoardFile, drawing: PKDrawing, rect: CGRect, inkScale: CGFloat,
                     store: LibraryStore, in ctx: CGContext) {
        light.performAsCurrent {
            ctx.saveGState()
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            let ends = ConnectorPath.allEnds(file.items)
            for it in file.items {
                if it.t == .connector {
                    guard let e = ends[it.id] else { continue }
                    let o = BoardCanvas.origin
                    let path = ConnectorPath.path(from: CGPoint(x: e.0.x + o, y: e.0.y + o), to: CGPoint(x: e.1.x + o, y: e.1.y + o), arrow: it.hasArrow)
                    path.lineWidth = 2.5
                    path.lineCapStyle = .round
                    path.lineJoinStyle = .round
                    Palette.ink(it.c).setStroke()
                    path.stroke()
                    continue
                }
                let f = it.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin)
                guard f.intersects(rect.insetBy(dx: -20, dy: -20)) else { continue }
                drawItem(it, frame: f, boardID: boardID, store: store, ctx: ctx)
            }
            ctx.restoreGState()
            if !drawing.strokes.isEmpty {
                let ink = drawing.image(from: rect, scale: inkScale)
                ink.draw(in: CGRect(origin: .zero, size: rect.size))
            }
        }
    }

    private static func drawItem(_ it: BoardItem, frame f: CGRect, boardID: String, store: LibraryStore, ctx: CGContext) {
        switch it.t {
        case .note:
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 8, color: UIColor(white: 0, alpha: 0.14).cgColor)
            Palette.note(it.c).setFill()
            UIBezierPath(roundedRect: f, cornerRadius: 6).fill()
            ctx.restoreGState()
            drawText(it.text, font: it.textFont.font(size: 19), color: Palette.noteText,
                     in: f.inset(by: UIEdgeInsets(top: 14, left: 12, bottom: 12, right: 12)), center: false)
        case .text:
            drawText(it.text, font: it.textFont.font(size: it.fontSize, weight: it.fontSize >= 30 ? .semibold : .regular),
                     color: Palette.ink(it.c), in: f.inset(by: UIEdgeInsets(top: 4, left: 0, bottom: 0, right: 0)), center: false)
        case .shape:
            let kind = it.s ?? .rect
            let col = Palette.ink(it.c)
            let path = ShapePath.path(kind, size: f.size)
            path.apply(CGAffineTransform(translationX: f.minX, y: f.minY))
            path.lineWidth = 3
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            if !kind.isOpen { ShapePath.fill(for: col).setFill(); path.fill() }
            col.setStroke(); path.stroke()
            if !kind.isOpen {
                drawText(it.text, font: it.textFont.font(size: 18, weight: .medium), color: Palette.ink("graphite"),
                         in: f.insetBy(dx: 14, dy: 8), center: true)
            }
        case .connector:
            return
        case .image:
            guard let img = store.image(boardID, it.file) else { return }
            ctx.saveGState()
            if it.cut != true { UIBezierPath(roundedRect: f, cornerRadius: 6).addClip() }
            let s = img.size, k = max(f.width / max(1, s.width), f.height / max(1, s.height))
            let size = CGSize(width: s.width * k, height: s.height * k)
            img.draw(in: CGRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height))
            ctx.restoreGState()
        }
    }

    private static func drawText(_ text: String?, font: UIFont, color: UIColor, in r: CGRect, center: Bool) {
        guard let text = text, !text.isEmpty else { return }
        let para = NSMutableParagraphStyle()
        para.alignment = center ? .center : .natural
        para.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        let s = NSAttributedString(string: text, attributes: attrs)
        var box = r
        if center {
            let h = s.boundingRect(with: CGSize(width: r.width, height: .greatestFiniteMagnitude),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
            box = CGRect(x: r.minX, y: r.midY - min(h, r.height) / 2, width: r.width, height: min(h, r.height) + 2)
        }
        s.draw(with: box, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }

    /// A library preview, 4:3.
    static func thumbnail(boardID: String, file: BoardFile, drawing: PKDrawing, background: BoardBackground, store: LibraryStore) -> UIImage? {
        let size = CGSize(width: 480, height: 360)
        var content = contentBounds(file, drawing)
        if content.isNull {
            let o = BoardCanvas.origin
            content = CGRect(x: o - 240, y: o - 180, width: 480, height: 360)
        }
        var r = content.insetBy(dx: -30, dy: -30)
        // Fit the content into 4:3, centred; very large boards are shown from their top-left.
        let aspect = size.width / size.height
        if r.width / r.height > aspect { let h = r.width / aspect; r = CGRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h) }
        else { let w = r.height * aspect; r = CGRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height) }
        if r.width < 480 { r = CGRect(x: r.midX - 240, y: r.midY - 180, width: 480, height: 360) }
        let scale = size.width / r.width
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 2
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { c in
            Palette.canvas.resolvedColor(with: light).setFill()
            c.fill(CGRect(origin: .zero, size: size))
            c.cgContext.scaleBy(x: scale, y: scale)
            draw(boardID: boardID, file: file, drawing: drawing, rect: r, inkScale: scale * 2, store: store, in: c.cgContext)
        }
    }

    /// One page per board, sized to its content. Returns the file in the temporary folder.
    static func pdf(boards: [(id: String, name: String, file: BoardFile, drawing: PKDrawing)], store: LibraryStore, fileName: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safeName(fileName) + ".pdf")
        let meta: [String: Any] = [kCGPDFContextCreator as String: "MiroBoard", kCGPDFContextTitle as String: fileName]
        let fmt = UIGraphicsPDFRendererFormat()
        fmt.documentInfo = meta
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 842, height: 595), format: fmt)
        do {
            try renderer.writePDF(to: url) { c in
                for b in boards {
                    var content = contentBounds(b.file, b.drawing)
                    if content.isNull {
                        let o = BoardCanvas.origin
                        content = CGRect(x: o, y: o, width: 842, height: 595)
                    }
                    let r = content.insetBy(dx: -40, dy: -40)
                    // Pages stay a printable size: large boards are scaled down to fit 1684 pt.
                    let k = min(1, 1684 / max(r.width, r.height))
                    let page = CGRect(x: 0, y: 0, width: r.width * k, height: r.height * k)
                    c.beginPage(withBounds: page, pageInfo: [:])
                    let ctx = c.cgContext
                    Palette.canvas.resolvedColor(with: light).setFill()
                    ctx.fill(page)
                    ctx.scaleBy(x: k, y: k)
                    draw(boardID: b.id, file: b.file, drawing: b.drawing, rect: r, inkScale: max(2, 3 * k), store: store, in: ctx)
                }
            }
            return url
        } catch {
            return nil
        }
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let clean = s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? "MiroBoard" : String(clean.prefix(80))
    }
}
