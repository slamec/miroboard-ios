import Foundation
import PencilKit
import UIKit

/// Sample boards for App Store screenshots (launched with -demo). Never used otherwise.
enum DemoContent {
    static func create(in store: LibraryStore) {
        let work = store.createFolder("Work")
        let home = store.createFolder("Home")
        let travel = store.createFolder("Travel")
        store.setFolderColor(work.id, "blue")
        store.setFolderColor(home.id, "green")
        store.setFolderColor(travel.id, "orange")
        let clients = store.createFolder("Clients", in: work.id)
        store.createFolder("Team", in: work.id)
        make(store, "Client workshop", folder: clients.id, items: [
            text(-300, -200, 600, "Client workshop", size: 34),
            note(-300, -120, "purple", "Agenda\n1. Goals\n2. Ideas\n3. Next steps"),
        ], ink: [])

        // Created oldest first, so the library shows them newest first.
        make(store, "Sketchbook", folder: nil, items: [
            text(-300, -260, 600, "Morning sketches", size: 34)
        ], ink: sketchInk())

        make(store, "Lisbon weekend", folder: travel.id, items: [
            text(-420, -300, 700, "Lisbon weekend", size: 38),
            note(-420, -220, "green", "Fri\nAlfama walk\nFado at night"),
            note(-170, -220, "blue", "Sat\nBelém, pastéis\nLX Factory"),
            note(80, -220, "pink", "Sun\nSintra day trip\nTrain 9:41"),
            shape(-400, 60, 300, 120, .bubble, "orange", "Book the tram 28 early!"),
        ], ink: [
            circle(center: CGPoint(x: 160, y: -110), rx: 135, ry: 125, color: "red", width: 3),
            arrow(from: CGPoint(x: -80, y: 120), to: CGPoint(x: 80, y: 0), color: "red"),
        ])

        make(store, "Kitchen renovation", folder: home.id, items: [
            text(-420, -320, 700, "Kitchen renovation", size: 38),
            note(220, -230, "yellow", "Ask for 3 quotes before March"),
            note(220, 20, "orange", "Tiles: matte, warm grey"),
            shape(-420, 160, 220, 80, .rounded, "green", "Budget ✓"),
        ], ink: floorPlan())

        make(store, "Q1 planning", folder: work.id, items: [
            text(-460, -330, 760, "Q1 planning", size: 40),
            note(-460, -240, "yellow", "Goals\n• Launch the new onboarding\n• Fewer support tickets"),
            note(-200, -240, "blue", "Team\n• Hire 2 engineers\n• Offsite in Brno"),
            note(60, -240, "pink", "Risks\n• Vendor contract ends\n• Holidays in Feb"),
            withID("jan", shape(-460, 40, 200, 110, .rounded, "purple", "January")),
            withID("feb", shape(-200, 40, 200, 110, .rounded, "blue", "February")),
            withID("mar", shape(60, 40, 200, 110, .rounded, "green", "March")),
            connector("jan", "feb"),
            connector("feb", "mar"),
        ], ink: [
            underline(x: -460, y: -272, width: 330, color: "orange"),
            circle(center: CGPoint(x: 160, y: -150), rx: 150, ry: 120, color: "red", width: 3.5),
            check(at: CGPoint(x: -430, y: 190), color: "green"),
            check(at: CGPoint(x: -170, y: 190), color: "green"),
        ])
    }

    // MARK: Building blocks

    private static func make(_ store: LibraryStore, _ name: String, folder: String?, items: [BoardItem], ink: [PKStroke]) {
        var file = BoardFile(items: items)
        file.view = nil
        let drawing = PKDrawing(strokes: ink)
        let meta = store.createBoard(name: name, folder: folder, file: file, drawing: drawing)
        if let t = BoardRenderer.thumbnail(boardID: meta.id, file: file, drawing: drawing, background: .dots, store: store) {
            store.setThumbnail(meta.id, t)
        }
        Thread.sleep(forTimeInterval: 0.01)   // distinct edit times
    }

    private static func withID(_ id: String, _ it: BoardItem) -> BoardItem {
        var it = it
        it.id = id
        return it
    }

    private static func connector(_ a: String, _ b: String) -> BoardItem {
        var c = BoardItem(t: .connector, frame: .zero, c: "graphite")
        c.a = a; c.b = b
        return c
    }

    private static func note(_ x: Double, _ y: Double, _ c: String, _ t: String) -> BoardItem {
        BoardItem(t: .note, frame: CGRect(x: x, y: y, width: 230, height: 230), c: c, text: t)
    }

    private static func text(_ x: Double, _ y: Double, _ w: Double, _ t: String, size: Double) -> BoardItem {
        var it = BoardItem(t: .text, frame: CGRect(x: x, y: y, width: w, height: size * 1.5), c: "graphite", text: t)
        it.fs = size
        return it
    }

    private static func shape(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ k: ShapeKind, _ c: String, _ t: String) -> BoardItem {
        var it = BoardItem(t: .shape, frame: CGRect(x: x, y: y, width: w, height: h), c: c, text: t)
        it.s = k
        return it
    }

    /// A stroke through world points, with a little pressure variation like a real pen.
    private static func stroke(_ world: [CGPoint], color: String, width: CGFloat, ink: PKInk.InkType = .pen) -> PKStroke {
        let o = BoardCanvas.origin
        let col = Palette.ink(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let n = max(1, world.count - 1)
        let pts = world.enumerated().map { i, p -> PKStrokePoint in
            let t = CGFloat(i) / CGFloat(n)
            let w = width * (0.75 + 0.45 * sin(t * .pi))
            return PKStrokePoint(location: CGPoint(x: p.x + o, y: p.y + o), timeOffset: TimeInterval(i) * 0.01,
                                 size: CGSize(width: w, height: w), opacity: 1, force: 0.6 + 0.4 * sin(t * .pi),
                                 azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(ink, color: col), path: PKStrokePath(controlPoints: pts, creationDate: Date()),
                        transform: .identity, mask: nil)
    }

    private static func circle(center c: CGPoint, rx: CGFloat, ry: CGFloat, color: String, width: CGFloat) -> PKStroke {
        // A hand-drawn loop: a little more than one turn, slightly uneven.
        let pts = (0...70).map { i -> CGPoint in
            let a = -0.4 + CGFloat(i) / 70 * (2 * .pi + 0.5)
            let wobble = 1 + 0.03 * sin(a * 3)
            return CGPoint(x: c.x + cos(a) * rx * wobble, y: c.y + sin(a) * ry * wobble)
        }
        return stroke(pts, color: color, width: width)
    }

    private static func underline(x: CGFloat, y: CGFloat, width: CGFloat, color: String) -> PKStroke {
        let pts = (0...30).map { i -> CGPoint in
            let t = CGFloat(i) / 30
            return CGPoint(x: x + t * width, y: y + sin(t * 3) * 3 + t * 4)
        }
        return stroke(pts, color: color, width: 6, ink: .marker)
    }

    private static func check(at p: CGPoint, color: String) -> PKStroke {
        stroke([p, CGPoint(x: p.x + 10, y: p.y + 12), CGPoint(x: p.x + 18, y: p.y + 22),
                CGPoint(x: p.x + 32, y: p.y - 4), CGPoint(x: p.x + 48, y: p.y - 26)], color: color, width: 5)
    }

    private static func arrow(from a: CGPoint, to b: CGPoint, color: String) -> PKStroke {
        let mid = CGPoint(x: (a.x + b.x) / 2 - 30, y: (a.y + b.y) / 2 - 20)
        var pts: [CGPoint] = []
        for i in 0...24 {
            let t = CGFloat(i) / 24
            let x = (1 - t) * (1 - t) * a.x + 2 * (1 - t) * t * mid.x + t * t * b.x
            let y = (1 - t) * (1 - t) * a.y + 2 * (1 - t) * t * mid.y + t * t * b.y
            pts.append(CGPoint(x: x, y: y))
        }
        let ang = atan2(b.y - mid.y, b.x - mid.x)
        pts.append(CGPoint(x: b.x - cos(ang - 0.5) * 22, y: b.y - sin(ang - 0.5) * 22))
        pts.append(b)
        pts.append(CGPoint(x: b.x - cos(ang + 0.5) * 22, y: b.y - sin(ang + 0.5) * 22))
        return stroke(pts, color: color, width: 3.5)
    }

    private static func star(center c: CGPoint, r: CGFloat, color: String) -> PKStroke {
        let pts = (0...10).map { k -> CGPoint in
            let a = -CGFloat.pi / 2 + CGFloat(k) * 4 * .pi / 5
            return CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
        }
        return stroke(pts, color: color, width: 4)
    }

    private static func floorPlan() -> [PKStroke] {
        func line(_ a: CGPoint, _ b: CGPoint) -> PKStroke {
            let pts = (0...12).map { i -> CGPoint in
                let t = CGFloat(i) / 12
                return CGPoint(x: a.x + (b.x - a.x) * t + sin(t * 9) * 1.2, y: a.y + (b.y - a.y) * t + cos(t * 7) * 1.2)
            }
            return stroke(pts, color: "graphite", width: 3.2, ink: .pencil)
        }
        let x0: CGFloat = -420, y0: CGFloat = -230, w: CGFloat = 560, h: CGFloat = 360
        return [
            line(CGPoint(x: x0, y: y0), CGPoint(x: x0 + w, y: y0)),
            line(CGPoint(x: x0 + w, y: y0), CGPoint(x: x0 + w, y: y0 + h)),
            line(CGPoint(x: x0 + w, y: y0 + h), CGPoint(x: x0, y: y0 + h)),
            line(CGPoint(x: x0, y: y0 + h), CGPoint(x: x0, y: y0)),
            // Counter along two walls, the island and the window.
            line(CGPoint(x: x0 + 20, y: y0 + 20), CGPoint(x: x0 + w - 20, y: y0 + 20)),
            line(CGPoint(x: x0 + 20, y: y0 + 80), CGPoint(x: x0 + w - 20, y: y0 + 80)),
            line(CGPoint(x: x0 + 20, y: y0 + 20), CGPoint(x: x0 + 20, y: y0 + h - 20)),
            line(CGPoint(x: x0 + 80, y: y0 + 80), CGPoint(x: x0 + 80, y: y0 + h - 20)),
            line(CGPoint(x: x0 + 200, y: y0 + 170), CGPoint(x: x0 + 400, y: y0 + 170)),
            line(CGPoint(x: x0 + 400, y: y0 + 170), CGPoint(x: x0 + 400, y: y0 + 260)),
            line(CGPoint(x: x0 + 400, y: y0 + 260), CGPoint(x: x0 + 200, y: y0 + 260)),
            line(CGPoint(x: x0 + 200, y: y0 + 260), CGPoint(x: x0 + 200, y: y0 + 170)),
            stroke([CGPoint(x: x0 + 180, y: y0 - 8), CGPoint(x: x0 + 380, y: y0 - 8)], color: "blue", width: 8, ink: .marker),
        ]
    }

    private static func sketchInk() -> [PKStroke] {
        var s: [PKStroke] = []
        // Sun
        s.append(circle(center: CGPoint(x: 180, y: -120), rx: 60, ry: 60, color: "orange", width: 5))
        for k in 0..<10 {
            let a = CGFloat(k) / 10 * 2 * .pi
            s.append(stroke([CGPoint(x: 180 + cos(a) * 80, y: -120 + sin(a) * 80),
                             CGPoint(x: 180 + cos(a) * 112, y: -120 + sin(a) * 112)], color: "orange", width: 4))
        }
        // Hills and a path
        s.append(stroke((0...40).map { i in
            let t = CGFloat(i) / 40
            return CGPoint(x: -320 + t * 640, y: 120 - sin(t * .pi) * 90 - sin(t * 9) * 8)
        }, color: "green", width: 5, ink: .pencil))
        s.append(stroke((0...30).map { i in
            let t = CGFloat(i) / 30
            return CGPoint(x: -40 + sin(t * 5) * 40 * (1 - t), y: 230 - t * 160)
        }, color: "graphite", width: 3, ink: .pencil))
        // Spiral
        s.append(stroke((0...90).map { i in
            let t = CGFloat(i) / 90 * 5 * .pi
            return CGPoint(x: -200 + cos(t) * t * 6, y: -120 + sin(t) * t * 6)
        }, color: "blue", width: 4))
        return s
    }
}
