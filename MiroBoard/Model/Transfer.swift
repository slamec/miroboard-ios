import Foundation
import PDFKit
import PencilKit
import UIKit

/// Backups (the same file format as MiroBoard on the web), and importing PDFs and pictures.
enum Transfer {

    // MARK: Backup out

    /// Every board in one JSON file that MiroBoard on the web and this app can both restore.
    static func backup(store: LibraryStore) throws -> URL {
        var boardsOut: [String: Any] = [:]
        var metaBoards: [[String: Any]] = []
        for b in store.boards {
            let (file, drawing) = store.loadBoard(b.id)
            var items: [[String: Any]] = file.items.compactMap { webItem($0, boardID: b.id, store: store) }
            items.append(contentsOf: drawing.strokes.compactMap(webInk))
            boardsOut[b.id] = items
            var m: [String: Any] = ["id": b.id, "name": b.name, "created": b.created, "updated": b.updated]
            if let f = b.folder { m["folder"] = f } else { m["folder"] = NSNull() }
            if let bg = b.bg { m["bg"] = bg.rawValue }
            metaBoards.append(m)
        }
        let folders: [[String: Any]] = store.folders.map { f in
            var o: [String: Any] = ["id": f.id, "name": f.name, "created": f.created]
            if let p = f.parent { o["parent"] = p }
            if let c = f.color { o["color"] = c }
            return o
        }
        let root: [String: Any] = ["app": "MiroBoard", "kind": "backup", "v": 1, "at": nowMillis(),
                                   "meta": ["folders": folders, "boards": metaBoards], "boards": boardsOut]
        let data = try JSONSerialization.data(withJSONObject: root)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MiroBoard backup \(f.string(from: Date())).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func webItem(_ it: BoardItem, boardID: String, store: LibraryStore) -> [String: Any]? {
        var o: [String: Any] = ["id": it.id, "t": it.t == .image ? "img" : it.t.rawValue,
                                "x": round1(it.x), "y": round1(it.y), "w": round1(it.w), "h": round1(it.h)]
        if let c = it.c { o["c"] = c }
        if let t = it.text { o["text"] = t }
        if let fs = it.fs { o["fs"] = fs }
        if let ff = it.ff { o["ff"] = ff.rawValue }
        if let s = it.s { o["s"] = s.rawValue }
        if let g = it.g { o["g"] = g }
        if let a = it.a { o["a"] = a }
        if let b = it.b { o["b"] = b }
        if let ae = it.ae { o["ae"] = ae }
        if it.isLocked { o["lk"] = true }
        if it.t == .image {
            guard let file = it.file, let data = try? Data(contentsOf: store.imageURL(boardID, file)) else { return nil }
            let mime = (file as NSString).pathExtension.lowercased() == "png" ? "image/png" : "image/jpeg"
            o["src"] = "data:\(mime);base64," + data.base64EncodedString()
            if it.cut == true { o["cut"] = true }
        }
        return o
    }

    /// A PencilKit stroke as a web "ink" item: points relative to its box, width and pressure.
    private static func webInk(_ stroke: PKStroke) -> [String: Any]? {
        let pts = Array(stroke.path)
        guard !pts.isEmpty else { return nil }
        let t = stroke.transform
        let xs = pts.map { $0.location.applying(t).x - BoardCanvas.origin }
        let ys = pts.map { $0.location.applying(t).y - BoardCanvas.origin }
        let widths = pts.map { Double($0.size.width) }.sorted()
        let sw = max(1, widths[widths.count / 2])
        let pad = sw * 0.6 + 1
        let x0 = Double(xs.min()!) - pad, y0 = Double(ys.min()!) - pad
        let x1 = Double(xs.max()!) + pad, y1 = Double(ys.max()!) + pad
        var p: [Double] = []
        for i in pts.indices { p.append(round1(Double(xs[i]) - x0)); p.append(round1(Double(ys[i]) - y0)) }
        if p.count == 2 { p += p }
        let q = pts.map { Int(max(4, min(100, (Double($0.size.width) / sw * 55).rounded()))) }
        let kind: String
        switch stroke.ink.inkType {
        case .pencil: kind = "pencil"
        case .marker: kind = "marker"
        default:
            if #available(iOS 17.0, *), stroke.ink.inkType == .fountainPen { kind = "fountain" } else { kind = "pen" }
        }
        let w = round1(x1 - x0), h = round1(y1 - y0)
        return ["id": makeID(), "t": "ink", "k": kind, "x": round1(x0), "y": round1(y0), "w": w, "h": h, "vw": w, "vh": h,
                "p": p, "q": q.count == p.count / 2 ? q : Array(repeating: 55, count: p.count / 2),
                "c": stroke.ink.color.hexString, "sw": round1(sw)]
    }

    // MARK: Backup in

    struct RestoreResult { var added = 0, updated = 0, kept = 0 }

    enum TransferError: LocalizedError {
        case notBackup
        var errorDescription: String? { "That file isn't a MiroBoard backup." }
    }

    /// Restores a backup. A board that is newer here than in the backup is kept as it is.
    static func restore(_ url: URL, into store: LibraryStore) throws -> RestoreResult {
        let data = try Data(contentsOf: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["app"] as? String == "MiroBoard", root["kind"] as? String == "backup",
              let meta = root["meta"] as? [String: Any], let boards = root["boards"] as? [String: Any] else {
            throw TransferError.notBackup
        }
        var result = RestoreResult()
        for f in meta["folders"] as? [[String: Any]] ?? [] {
            guard let id = f["id"] as? String else { continue }
            store.addFolderIfMissing(Folder(id: id, name: f["name"] as? String ?? "Folder", created: num(f["created"]) ?? nowMillis(),
                                            parent: f["parent"] as? String, color: f["color"] as? String))
        }
        for b in meta["boards"] as? [[String: Any]] ?? [] {
            guard let id = b["id"] as? String, let raw = boards[id] as? [[String: Any]] else { continue }
            let updated = num(b["updated"]) ?? 0
            if let mine = store.board(id), mine.updated >= updated { result.kept += 1; continue }
            let existed = store.board(id) != nil
            if existed { try? FileManager.default.removeItem(at: store.dir(id)) }
            var file = BoardFile()
            var strokes: [PKStroke] = []
            for item in unpack(raw) {
                if item["t"] as? String == "ink" {
                    if let s = pkStroke(item) { strokes.append(s) }
                } else if let it = nativeItem(item, boardID: id, store: store) {
                    file.items.append(it)
                }
            }
            store.saveBoard(id, file: file, drawing: PKDrawing(strokes: strokes), touch: false)
            var m = BoardMeta(id: id, name: b["name"] as? String ?? "Untitled", folder: b["folder"] as? String)
            if let f = m.folder, store.folder(f) == nil { m.folder = nil }
            m.created = num(b["created"]) ?? nowMillis()
            m.updated = updated > 0 ? updated : nowMillis()
            m.bg = (b["bg"] as? String).flatMap(BoardBackground.init(rawValue:))
            store.insertImported(m)
            if let img = BoardRenderer.thumbnail(boardID: id, file: file, drawing: PKDrawing(strokes: strokes), background: m.background, store: store) {
                store.setThumbnail(id, img)
            }
            if existed { result.updated += 1 } else { result.added += 1 }
        }
        return result
    }

    private static func nativeItem(_ o: [String: Any], boardID: String, store: LibraryStore) -> BoardItem? {
        let kind: ItemKind
        switch o["t"] as? String {
        case "note": kind = .note
        case "text": kind = .text
        case "shape": kind = .shape
        case "img": kind = .image
        case "connector": kind = .connector
        default: return nil
        }
        let frame = CGRect(x: num(o["x"]) ?? 0, y: num(o["y"]) ?? 0, width: num(o["w"]) ?? 200, height: num(o["h"]) ?? 150)
        var it = BoardItem(id: o["id"] as? String ?? makeID(), t: kind, frame: frame, c: o["c"] as? String, text: o["text"] as? String)
        it.fs = num(o["fs"])
        it.ff = (o["ff"] as? String).flatMap(TextFont.init(rawValue:))
        it.s = (o["s"] as? String).flatMap(ShapeKind.init(rawValue:))
        it.g = o["g"] as? String
        it.a = o["a"] as? String
        it.b = o["b"] as? String
        it.ae = o["ae"] as? Bool
        it.lk = (o["lk"] as? Bool) == true ? true : nil
        if kind == .image {
            guard let src = o["src"] as? String, src.hasPrefix("data:"), let comma = src.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(src[src.index(after: comma)...])) else { return nil }
            let ext = src.hasPrefix("data:image/png") ? "png" : "jpg"
            it.file = store.addImage(to: boardID, data: data, ext: ext)
            it.cut = (o["cut"] as? Bool) == true ? true : nil
        }
        return it
    }

    /// A web "ink" item as a PencilKit stroke.
    private static func pkStroke(_ o: [String: Any]) -> PKStroke? {
        guard let p = (o["p"] as? [Any])?.compactMap { num($0) }, p.count >= 2 else { return nil }
        let x = num(o["x"]) ?? 0, y = num(o["y"]) ?? 0
        let w = num(o["w"]) ?? 1, h = num(o["h"]) ?? 1
        let vw = num(o["vw"]) ?? w, vh = num(o["vh"]) ?? h
        let sx = vw > 0 ? w / vw : 1, sy = vh > 0 ? h / vh : 1
        let sw = (num(o["sw"]) ?? 4) * sqrt(max(0.0001, sx * sy))
        let n = p.count / 2
        let q = (o["q"] as? [Any])?.compactMap { num($0) } ?? []
        let kind = o["k"] as? String ?? "pen"
        let inkType: PKInk.InkType
        switch kind {
        case "pencil": inkType = .pencil
        case "marker", "hl": inkType = .marker
        case "fountain":
            if #available(iOS 17.0, *) { inkType = .fountainPen } else { inkType = .pen }
        default: inkType = .pen
        }
        var color = Palette.ink(o["c"] as? String).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        if kind == "hl" { color = color.withAlphaComponent(0.55) }
        var points: [PKStrokePoint] = []
        for i in 0..<n {
            let pressure = (i < q.count ? q[i] : 55) / 100
            let factor: Double
            switch kind {
            case "pen", "fountain": factor = 0.55 + 0.9 * pressure
            default: factor = 1
            }
            let width = CGFloat(max(0.6, sw * factor))
            let loc = CGPoint(x: x + p[2 * i] * sx + Double(BoardCanvas.origin), y: y + p[2 * i + 1] * sy + Double(BoardCanvas.origin))
            points.append(PKStrokePoint(location: loc, timeOffset: TimeInterval(i) * 0.008, size: CGSize(width: width, height: width),
                                        opacity: 1, force: CGFloat(max(0.2, pressure * 1.6)), azimuth: 0, altitude: .pi / 2))
        }
        if points.count == 1, let only = points.first {
            points.append(PKStrokePoint(location: CGPoint(x: only.location.x + 0.5, y: only.location.y + 0.5), timeOffset: 0.008,
                                        size: only.size, opacity: 1, force: only.force, azimuth: 0, altitude: .pi / 2))
        }
        return PKStroke(ink: PKInk(inkType, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()),
                        transform: .identity, mask: nil)
    }

    /// Ink points saved by the web version are packed: deltas, zigzag, varints, base64.
    private static func unpack(_ items: [[String: Any]]) -> [[String: Any]] {
        items.map { it in
            guard let pe = it["pe"] as? String else { return it }
            var o = it
            o["p"] = unpackInts(pe, stride: 2).map { Double($0) / 10 }
            if let qe = it["qe"] as? String { o["q"] = unpackInts(qe, stride: 1).map { Double($0) } }
            else if let qv = num(it["qv"]) { o["q"] = Array(repeating: qv, count: ((o["p"] as? [Double])?.count ?? 0) / 2) }
            if o["vw"] == nil { o["vw"] = o["w"]; o["vh"] = o["h"] }
            o["pe"] = nil; o["qe"] = nil; o["qv"] = nil
            return o
        }
    }

    static func unpackInts(_ s: String, stride: Int) -> [Int] {
        guard let bytes = Data(base64Encoded: s) else { return [] }
        var out: [Int] = []
        var prev = Array(repeating: 0, count: stride)
        var z = 0, mul = 1
        for byte in bytes {
            z += Int(byte & 127) * mul
            if byte & 128 != 0 { mul *= 128; continue }
            let c = out.count % stride
            let d = z % 2 == 1 ? -(z + 1) / 2 : z / 2
            prev[c] += d
            out.append(prev[c])
            z = 0; mul = 1
        }
        return out
    }

    private static func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }

    private static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    // MARK: PDFs and pictures

    /// A new board with each PDF page as a picture, one under another.
    static func importPDF(_ url: URL, into store: LibraryStore, folder: String?) -> BoardMeta? {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        let board = store.createBoard(name: name, folder: folder)
        var file = BoardFile()
        var y: Double = -300
        for i in 0..<min(doc.pageCount, 60) {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let longest = max(box.width, box.height)
            let target = CGSize(width: box.width / longest * 2400, height: box.height / longest * 2400)
            let img = page.thumbnail(of: target, for: .mediaBox)
            guard let data = img.jpegData(compressionQuality: 0.86) else { continue }
            let fileName = store.addImage(to: board.id, data: data, ext: "jpg")
            let w: Double = 900, h = Double(box.height / max(1, box.width)) * w
            var it = BoardItem(t: .image, frame: CGRect(x: -450, y: y, width: w, height: h))
            it.file = fileName
            file.items.append(it)
            y += h + 40
        }
        store.saveBoard(board.id, file: file, drawing: PKDrawing())
        if let t = BoardRenderer.thumbnail(boardID: board.id, file: file, drawing: PKDrawing(), background: board.background, store: store) {
            store.setThumbnail(board.id, t)
        }
        return board
    }

    static func importImage(_ url: URL, into store: LibraryStore, folder: String?) -> BoardMeta? {
        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data),
              let encoded = ImageTools.encode(img) else { return nil }
        let (enc, ext, cut) = encoded
        let board = store.createBoard(name: url.deletingPathExtension().lastPathComponent, folder: folder)
        let fileName = store.addImage(to: board.id, data: enc, ext: ext)
        let fit = ImageTools.fitSize(img.size, max: 900)
        var it = BoardItem(t: .image, frame: CGRect(x: -fit.width / 2, y: -fit.height / 2, width: fit.width, height: fit.height))
        it.file = fileName
        it.cut = cut ? true : nil
        let file = BoardFile(items: [it])
        store.saveBoard(board.id, file: file, drawing: PKDrawing())
        if let t = BoardRenderer.thumbnail(boardID: board.id, file: file, drawing: PKDrawing(), background: board.background, store: store) {
            store.setThumbnail(board.id, t)
        }
        return board
    }
}
