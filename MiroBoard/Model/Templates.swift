import Foundation
import PencilKit
import UIKit

/// Ready-made boards to start from. Everything in them is ordinary notes, text, shapes and
/// connectors, so they can be changed like anything else.
struct BoardTemplate: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let blurb: String
    let background: BoardBackground
    let items: () -> [BoardItem]

    static let all: [BoardTemplate] = [
        BoardTemplate(id: "week", name: "Weekly Planner", symbol: "calendar", blurb: "Seven days and your top three", background: .dots, items: weekly),
        BoardTemplate(id: "kanban", name: "Kanban", symbol: "rectangle.split.3x1", blurb: "To do, doing, done", background: .dots, items: kanban),
        BoardTemplate(id: "mind", name: "Mind Map", symbol: "point.3.connected.trianglepath.dotted", blurb: "One idea, branching out", background: .plain, items: mindMap),
        BoardTemplate(id: "meeting", name: "Meeting Notes", symbol: "person.2", blurb: "Agenda, decisions, actions", background: .lines, items: meeting),
        BoardTemplate(id: "retro", name: "Retrospective", symbol: "arrow.triangle.2.circlepath", blurb: "What went well, what to change", background: .dots, items: retro),
        BoardTemplate(id: "mood", name: "Mood Board", symbol: "photo.on.rectangle.angled", blurb: "Pictures, colours and words", background: .plain, items: mood),
    ]

    // MARK: Building blocks

    private static func text(_ x: Double, _ y: Double, _ w: Double, _ t: String, size: Double = 26, c: String = "graphite") -> BoardItem {
        var it = BoardItem(t: .text, frame: CGRect(x: x, y: y, width: w, height: size * 1.5), c: c, text: t)
        it.fs = size
        return it
    }

    private static func note(_ x: Double, _ y: Double, _ c: String, _ t: String, w: Double = 200, h: Double = 160) -> BoardItem {
        BoardItem(t: .note, frame: CGRect(x: x, y: y, width: w, height: h), c: c, text: t)
    }

    private static func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ c: String, _ t: String = "", kind: ShapeKind = .rounded, id: String? = nil) -> BoardItem {
        var it = BoardItem(t: .shape, frame: CGRect(x: x, y: y, width: w, height: h), c: c, text: t)
        it.s = kind
        if let id = id { it.id = id }
        return it
    }

    private static func link(_ a: String, _ b: String, arrow: Bool = false) -> BoardItem {
        var c = BoardItem(t: .connector, frame: .zero, c: "graphite")
        c.a = a; c.b = b
        c.ae = arrow ? nil : false
        return c
    }

    /// Big column backgrounds sit at the back and are locked, so notes can be dragged onto them.
    private static func column(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ c: String) -> BoardItem {
        var it = box(x, y, w, h, c, kind: .rect)
        it.lk = true
        return it
    }

    // MARK: Templates

    private static func weekly() -> [BoardItem] {
        let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
        var out = [text(-860, -420, 700, "This week", size: 40)]
        for (i, d) in days.enumerated() {
            let x = -860 + Double(i) * 250
            out.append(column(x, -320, 230, 560, i >= 5 ? "green" : "blue"))
            out.append(text(x + 16, -306, 200, d, size: 22))
        }
        out.append(text(-860, 270, 400, "Top 3", size: 28))
        out.append(note(-860, 320, "yellow", "1.", w: 230, h: 120))
        out.append(note(-610, 320, "yellow", "2.", w: 230, h: 120))
        out.append(note(-360, 320, "yellow", "3.", w: 230, h: 120))
        return out
    }

    private static func kanban() -> [BoardItem] {
        let cols = [("To do", "graphite"), ("Doing", "orange"), ("Done", "green")]
        var out = [text(-540, -420, 600, "Project board", size: 40)]
        for (i, c) in cols.enumerated() {
            let x = -540 + Double(i) * 370
            out.append(column(x, -330, 350, 720, c.1))
            out.append(text(x + 20, -312, 300, c.0, size: 26))
        }
        out.append(note(-520, -250, "yellow", "First task"))
        out.append(note(-520, -70, "pink", "Another task"))
        out.append(note(-150, -250, "blue", "In progress"))
        out.append(note(220, -250, "green", "Finished"))
        return out
    }

    private static func mindMap() -> [BoardItem] {
        var out: [BoardItem] = [box(-150, -80, 300, 160, "purple", "Main idea", kind: .ellipse, id: "center")]
        let spots: [(Double, Double, String)] = [(-560, -330, "blue"), (300, -330, "green"), (-620, 40, "orange"),
                                                 (380, 40, "red"), (-110, 300, "purple")]
        for (i, s) in spots.enumerated() {
            let id = "idea\(i)"
            out.append(box(s.0, s.1, 240, 110, s.2, "Idea \(i + 1)", id: id))
            out.insert(link("center", id), at: 0)
        }
        return out
    }

    private static func meeting() -> [BoardItem] {
        let df = DateFormatter()
        df.dateStyle = .long
        return [
            text(-460, -420, 800, "Meeting", size: 40),
            text(-460, -350, 800, df.string(from: Date()), size: 20, c: "graphite"),
            text(-460, -280, 300, "People", size: 24, c: "blue"),
            note(-460, -230, "gray", "", w: 280, h: 140),
            text(-140, -280, 300, "Agenda", size: 24, c: "blue"),
            note(-140, -230, "blue", "1.\n2.\n3.", w: 280, h: 140),
            text(180, -280, 300, "Notes", size: 24, c: "blue"),
            box(180, -230, 340, 380, "graphite", kind: .rect),
            text(-460, -50, 300, "Decisions", size: 24, c: "green"),
            note(-460, 0, "green", "", w: 600, h: 150),
            text(-460, 190, 300, "Actions", size: 24, c: "orange"),
            note(-460, 240, "orange", "Who — what — by when", w: 600, h: 150),
        ]
    }

    private static func retro() -> [BoardItem] {
        let cols = [("Went well", "green"), ("To improve", "orange"), ("Actions", "blue")]
        var out = [text(-540, -420, 600, "Retrospective", size: 40)]
        for (i, c) in cols.enumerated() {
            let x = -540 + Double(i) * 370
            out.append(column(x, -330, 350, 640, c.1))
            out.append(text(x + 20, -312, 300, c.0, size: 26, c: c.1))
        }
        return out
    }

    private static func mood() -> [BoardItem] {
        [
            text(-520, -420, 700, "Mood board", size: 40),
            box(-520, -330, 340, 260, "graphite", "Photo", kind: .rect),
            box(-160, -330, 260, 340, "graphite", "Photo", kind: .rect),
            box(120, -330, 380, 240, "graphite", "Photo", kind: .rect),
            note(-520, -40, "pink", "Colours", w: 160, h: 160),
            note(-340, -40, "purple", "Words", w: 160, h: 160),
            box(120, -60, 380, 220, "graphite", "Photo", kind: .rect),
        ]
    }

    /// A board made from this template, ready to open.
    func make(in store: LibraryStore, folder: String?) -> BoardMeta {
        let made = items()
        // Fresh ids, kept consistent for connectors.
        var ids: [String: String] = [:]
        for it in made { ids[it.id] = makeID() }
        let list: [BoardItem] = made.map { it in
            var c = it
            c.id = ids[it.id]!
            if let a = it.a { c.a = ids[a] }
            if let b = it.b { c.b = ids[b] }
            return c
        }
        let file = BoardFile(items: list)
        let meta = store.createBoard(name: name, folder: folder, file: file)
        store.setBackground(meta.id, background)
        if let t = BoardRenderer.thumbnail(boardID: meta.id, file: file, drawing: PKDrawing(), background: background, store: store) {
            store.setThumbnail(meta.id, t)
        }
        return store.board(meta.id) ?? meta
    }

    /// A preview picture for the gallery.
    func preview(store: LibraryStore) -> UIImage? {
        BoardRenderer.thumbnail(boardID: "template-\(id)", file: BoardFile(items: items()), drawing: PKDrawing(),
                                background: background, store: store)
    }
}
