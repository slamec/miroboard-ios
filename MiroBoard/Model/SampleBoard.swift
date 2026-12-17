import Foundation
import PencilKit

/// The first board someone sees: a few notes that explain how things work.
enum SampleBoard {
    static func create(in store: LibraryStore) {
        let o = BoardCanvas.origin
        func r(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        var title = BoardItem(t: .text, frame: r(-330, -250, 560, 56), c: "graphite", text: "Getting started")
        title.fs = 36
        var shape = BoardItem(t: .shape, frame: r(-80, 110, 240, 130), c: "orange", text: "Long-press a board in the library for more")
        shape.s = .ellipse
        let items = [
            title,
            BoardItem(t: .note, frame: r(-330, -150, 220, 200), c: "yellow", text: "Tap a note to select it. Tap it again to type."),
            BoardItem(t: .note, frame: r(-80, -130, 220, 200), c: "blue", text: "Draw with Apple Pencil. Fingers move and zoom the board."),
            BoardItem(t: .note, frame: r(170, -150, 220, 200), c: "pink", text: "Drag notes with a finger, even while the pen is picked."),
            shape
        ]
        var file = BoardFile(items: items)
        file.view = BoardViewState(x: o - 480, y: o - 360, zoom: 1)
        store.createBoard(name: "Getting started", file: file)
    }
}
