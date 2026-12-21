import Foundation
import UIKit

// MARK: - Library

struct Folder: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var created: Double
    var parent: String?     // the folder this one sits in (nil = top level)
    var color: String?      // ink colour name for the folder icon

    init(id: String = makeID(), name: String, created: Double = nowMillis(), parent: String? = nil, color: String? = nil) {
        self.id = id; self.name = name; self.created = created; self.parent = parent; self.color = color
    }

    var tint: UIColor { color.map { Palette.ink($0) } ?? Palette.accent }
}

/// A folder with its subfolders, for the sidebar tree.
struct FolderNode: Identifiable, Hashable {
    let folder: Folder
    let children: [FolderNode]?
    var id: String { folder.id }
}

enum BoardBackground: String, Codable, CaseIterable, Identifiable {
    case dots, lines, plain
    var id: String { rawValue }
    var label: String {
        switch self {
        case .dots: return "Dots"
        case .lines: return "Lines"
        case .plain: return "Plain"
        }
    }
}

struct BoardMeta: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var folder: String?
    var created: Double          // milliseconds since 1970, same as the web version
    var updated: Double
    var bg: BoardBackground?
    var text: String?            // what is written on the board, for search (typed and handwritten)

    init(id: String = makeID(), name: String = "Untitled", folder: String? = nil) {
        self.id = id; self.name = name; self.folder = folder
        created = nowMillis(); updated = created
    }

    var background: BoardBackground { bg ?? .dots }
    var updatedDate: Date { Date(timeIntervalSince1970: updated / 1000) }

    /// A few words around where `query` appears on the board, when it isn't in the name.
    func snippet(for query: String) -> String? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) == nil,
              let t = text, let r = t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = t.index(r.lowerBound, offsetBy: -24, limitedBy: t.startIndex) ?? t.startIndex
        let end = t.index(r.upperBound, offsetBy: 36, limitedBy: t.endIndex) ?? t.endIndex
        return (start > t.startIndex ? "…" : "") + t[start..<end].trimmingCharacters(in: .whitespaces) + (end < t.endIndex ? "…" : "")
    }
}

struct LibraryFile: Codable {
    var folders: [Folder] = []
    var boards: [BoardMeta] = []
}

// MARK: - Things placed on a board (everything except ink, which PencilKit keeps)

enum ItemKind: String, Codable {
    case note, text, shape, image, connector
}

enum ShapeKind: String, Codable, CaseIterable, Identifiable {
    case rect, rounded, ellipse, triangle, diamond, hexagon, star, heart, bubble, arrow, line
    var id: String { rawValue }
    var label: String {
        switch self {
        case .rect: return "Rectangle"
        case .rounded: return "Rounded"
        case .ellipse: return "Circle"
        case .triangle: return "Triangle"
        case .diamond: return "Diamond"
        case .hexagon: return "Hexagon"
        case .star: return "Star"
        case .heart: return "Heart"
        case .bubble: return "Speech bubble"
        case .arrow: return "Arrow"
        case .line: return "Line"
        }
    }
    var isOpen: Bool { self == .arrow || self == .line }
    var defaultSize: CGSize {
        if isOpen { return CGSize(width: 220, height: 40) }
        if self == .bubble { return CGSize(width: 220, height: 150) }
        if [.ellipse, .star, .heart, .hexagon, .triangle, .diamond].contains(self) { return CGSize(width: 160, height: 150) }
        return CGSize(width: 200, height: 140)
    }
    var symbol: String {
        switch self {
        case .rect: return "rectangle"
        case .rounded: return "app"
        case .ellipse: return "circle"
        case .triangle: return "triangle"
        case .diamond: return "diamond"
        case .hexagon: return "hexagon"
        case .star: return "star"
        case .heart: return "heart"
        case .bubble: return "bubble.left"
        case .arrow: return "arrow.right"
        case .line: return "line.diagonal"
        }
    }
}

enum TextFont: String, Codable, CaseIterable, Identifiable {
    case sans, serif, hand, mono
    var id: String { rawValue }
    var label: String {
        switch self {
        case .sans: return "Sans"
        case .serif: return "Serif"
        case .hand: return "Handwriting"
        case .mono: return "Mono"
        }
    }
    func font(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        switch self {
        case .sans:
            if let d = base.fontDescriptor.withDesign(.rounded) { return UIFont(descriptor: d, size: size) }
            return base
        case .serif:
            if let d = base.fontDescriptor.withDesign(.serif) { return UIFont(descriptor: d, size: size) }
            return base
        case .mono:
            return UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        case .hand:
            return UIFont(name: "MarkerFelt-Thin", size: size) ?? UIFont(name: "ChalkboardSE-Regular", size: size) ?? base
        }
    }
}

struct BoardItem: Codable, Identifiable, Equatable {
    var id: String
    var t: ItemKind
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var c: String?          // colour name ("yellow", "blue"…) or "#rrggbb"
    var text: String?
    var fs: Double?         // text size
    var ff: TextFont?       // text font
    var s: ShapeKind?       // shape kind
    var file: String?       // photo file name inside the board folder
    var cut: Bool?          // photo with transparent background
    var g: String?          // group: items with the same value are selected and moved together
    var lk: Bool?           // locked: can't be moved, resized or deleted until unlocked
    var a: String?          // connector: the item it starts at
    var b: String?          // connector: the item it points to
    var ae: Bool?           // connector: arrowhead at the end (nil = yes)

    init(id: String = makeID(), t: ItemKind, frame: CGRect, c: String? = nil, text: String? = nil) {
        self.id = id; self.t = t
        x = Double(frame.minX); y = Double(frame.minY); w = Double(frame.width); h = Double(frame.height)
        self.c = c; self.text = text
    }

    var frame: CGRect {
        get { CGRect(x: x, y: y, width: w, height: h) }
        set { x = Double(newValue.minX); y = Double(newValue.minY); w = Double(newValue.width); h = Double(newValue.height) }
    }
    var fontSize: CGFloat { CGFloat(fs ?? 26) }
    var isLocked: Bool { lk == true }
    var hasArrow: Bool { ae ?? true }
    var textFont: TextFont { ff ?? .sans }
}

struct BoardViewState: Codable, Equatable {
    var x: Double = 0      // content offset, in canvas points
    var y: Double = 0
    var zoom: Double = 1
}

/// What is stored for one board, next to PencilKit's drawing file.
struct BoardFile: Codable {
    var items: [BoardItem] = []
    var view: BoardViewState?
}

// MARK: - Colours (match the web version)

enum Palette {
    static let noteNames = ["yellow", "orange", "pink", "purple", "blue", "green", "gray"]
    static let inkNames = ["graphite", "red", "orange", "green", "blue", "purple"]

    static func note(_ name: String?) -> UIColor {
        switch name ?? "yellow" {
        case "orange": return dyn(0xffc48a, 0xe8a86a)
        case "pink": return dyn(0xffbccc, 0xe79fb2)
        case "purple": return dyn(0xd9ccff, 0xb8a8ec)
        case "blue": return dyn(0xb6d8ff, 0x8fbbeb)
        case "green": return dyn(0xbfecb4, 0x9cd291)
        case "gray": return dyn(0xe2e1dd, 0xbdbbb6)
        default: return dyn(0xffe37a, 0xe9cd5e)
        }
    }

    static func ink(_ name: String?) -> UIColor {
        guard let name = name else { return ink("graphite") }
        if name.hasPrefix("#"), let v = UInt32(name.dropFirst(), radix: 16) { return UIColor(hex: v) }
        switch name {
        case "red": return dyn(0xd7263d, 0xff5d6c)
        case "orange": return dyn(0xe8780c, 0xff9a3d)
        case "green": return dyn(0x2a9d4b, 0x53cf78)
        case "blue": return dyn(0x2563d9, 0x6ea0ff)
        case "purple": return dyn(0x7c3aed, 0xb28bff)
        default: return dyn(0x22201d, 0xefece6)
        }
    }

    static let canvas = dyn(0xfbfaf8, 0x191816)
    static let grid = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.13) : UIColor(white: 0, alpha: 0.12) }
    static let noteText = UIColor(hex: 0x2a2620)
    static let accent = UIColor(hex: 0xe8601c)

    static func dyn(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) }
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
    /// "#rrggbb" of the colour as it looks in light mode.
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
        let v = (Int(round(max(0, min(1, r)) * 255)) << 16) | (Int(round(max(0, min(1, g)) * 255)) << 8) | Int(round(max(0, min(1, b)) * 255))
        return String(format: "#%06x", v)
    }
}

// MARK: - Helpers

func nowMillis() -> Double { (Date().timeIntervalSince1970 * 1000).rounded() }

func makeID() -> String {
    let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    return String((0..<11).map { _ in chars[Int.random(in: 0..<chars.count)] })
}
