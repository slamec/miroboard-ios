import UIKit
import PencilKit
import UniformTypeIdentifiers

/// A board: PencilKit ink on top of notes, text, shapes and photos, on a large zoomable canvas.
///
/// Layers inside the PKCanvasView (a scroll view), bottom to top:
///   grid        dots / lines for the visible area
///   itemsLayer  notes, text, shapes, photos (canvas coordinates, scaled with the zoom)
///   PencilKit   the ink
/// Gestures for items sit on the canvas itself and find the item under the finger, so ink on
/// top never blocks them.
final class BoardCanvas: UIViewController, PKCanvasViewDelegate, PKToolPickerObserver,
                         UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate, UIDropInteractionDelegate {

    static let size: CGFloat = 12_000
    /// World point (0, 0) (the web version's origin) sits here on the canvas.
    static let origin: CGFloat = 6_000

    enum Mode { case draw, select }

    let store: LibraryStore
    let boardID: String
    /// Called when undo state, selection or mode change, so the toolbar can update.
    var onStateChange: (() -> Void)?

    let canvas = PKCanvasView()
    let toolPicker = PKToolPicker()
    private let itemsLayer = ItemsLayer()
    private let grid = GridView()
    private let boardUndo = UndoManager()

    private(set) var items: [BoardItem] = []
    private var views: [String: ItemView] = [:]
    /// Selected items, in board order. One item, a group, or anything picked with the rectangle.
    private(set) var selection: [String] = []
    var selectedID: String? { selection.count == 1 ? selection[0] : nil }
    private var editingID: String?
    private var textBefore: [BoardItem]?

    private(set) var mode: Mode = .draw
    private(set) var fingerDraws = UserDefaults.standard.bool(forKey: "fingerDraws")
    private var background: BoardBackground = .dots

    private var tapGR: UITapGestureRecognizer!
    private var panGR: UIPanGestureRecognizer!
    private var pressGR: UILongPressGestureRecognizer!
    private var editMenu: UIEditMenuInteraction!
    private var menuPoint: CGPoint = .zero          // canvas coordinates of the last menu

    /// An item drag in progress: what moves, where it started, and the ink riding along.
    private struct Drag {
        var ids: [String]
        var starts: [String: CGRect]
        var before: [BoardItem]
        var resize: Bool
        var inkBefore: PKDrawing
        var riders: [Int]
    }
    private var drag: Drag?
    private var marqueeStart: CGPoint?
    private let marquee = UIView()
    /// Set after "Connect to…": the next item tapped gets an arrow from this one.
    private var connectFrom: String?
    private let hint = UILabel()
    private var saveTimer: Timer?
    private var dirty = false
    private var didPlaceView = false
    private var savedView: BoardViewState?

    init(store: LibraryStore, boardID: String) {
        self.store = store
        self.boardID = boardID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var undoManager: UndoManager? { boardUndo }
    var canUndo: Bool { boardUndo.canUndo }
    var canRedo: Bool { boardUndo.canRedo }
    var selectedItem: BoardItem? { items.first { $0.id == selectedID } }
    var selectedItems: [BoardItem] { items.filter { selection.contains($0.id) } }

    // MARK: Setup

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.canvas

        let (file, drawing) = store.loadBoard(boardID)
        items = file.items
        savedView = file.view
        background = store.board(boardID)?.background ?? .dots

        canvas.frame = view.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Transparent, so the notes and photos placed under the ink show through.
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = self
        canvas.drawing = drawing
        canvas.alwaysBounceVertical = true
        canvas.alwaysBounceHorizontal = true
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.minimumZoomScale = 0.2
        canvas.maximumZoomScale = 4
        canvas.isScrollEnabled = true
        canvas.drawingPolicy = fingerDraws ? .anyInput : .pencilOnly
        canvas.contentSize = CGSize(width: BoardCanvas.size, height: BoardCanvas.size)
        view.addSubview(canvas)
        marquee.isHidden = true
        marquee.isUserInteractionEnabled = false
        marquee.backgroundColor = Palette.accent.withAlphaComponent(0.08)
        marquee.layer.borderColor = Palette.accent.cgColor
        marquee.layer.borderWidth = 1.5
        marquee.layer.cornerRadius = 4
        view.addSubview(marquee)
        hint.text = "  Tap the item to connect to  "
        hint.font = .preferredFont(forTextStyle: .subheadline)
        hint.textColor = .white
        hint.backgroundColor = Palette.accent
        hint.layer.cornerRadius = 16
        hint.layer.masksToBounds = true
        hint.textAlignment = .center
        hint.isHidden = true
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hint.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 72),
            hint.heightAnchor.constraint(equalToConstant: 32),
        ])

        itemsLayer.layer.anchorPoint = .zero
        itemsLayer.frame = CGRect(x: 0, y: 0, width: BoardCanvas.size, height: BoardCanvas.size)
        itemsLayer.isUserInteractionEnabled = true
        itemsLayer.backgroundColor = .clear
        canvas.insertSubview(itemsLayer, at: 0)
        grid.style = background
        canvas.insertSubview(grid, at: 0)

        for it in items { addView(for: it) }
        updateConnectors()

        toolPicker.stateAutosaveName = "MiroBoard"
        toolPicker.addObserver(self)
        toolPicker.addObserver(canvas)

        tapGR = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
        tapGR.delegate = self
        panGR = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        panGR.delegate = self
        panGR.maximumNumberOfTouches = 1
        pressGR = UILongPressGestureRecognizer(target: self, action: #selector(onPress(_:)))
        pressGR.delegate = self
        pressGR.minimumPressDuration = 0.45
        let gestures: [UIGestureRecognizer] = [tapGR, panGR, pressGR]
        for g in gestures { canvas.addGestureRecognizer(g) }
        canvas.panGestureRecognizer.require(toFail: panGR)

        editMenu = UIEditMenuInteraction(delegate: self)
        canvas.addInteraction(editMenu)
        canvas.addInteraction(UIDropInteraction(delegate: self))

        let nc = NotificationCenter.default
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            nc.addObserver(self, selector: #selector(undoChanged), name: name, object: boardUndo)
        }
        nc.addObserver(self, selector: #selector(saveNow), name: UIApplication.willResignActiveNotification, object: nil)
        applyMode()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !didPlaceView && canvas.bounds.width > 0 {
            didPlaceView = true
            placeInitialView()
            keepCanvasSize()
        }
        layoutLayers()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyMode()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        finishEditing()
        toolPicker.setVisible(false, forFirstResponder: canvas)
        saveNow()
        makeThumbnail()
        SearchIndex.shared.update(boardID, file: BoardFile(items: items, view: nil), drawing: canvas.drawing, store: store)
    }

    private func placeInitialView() {
        let o = BoardCanvas.origin
        if let v = savedView {
            canvas.zoomScale = CGFloat(min(max(v.zoom, 0.2), 4))
            canvas.contentOffset = CGPoint(x: v.x, y: v.y)
        } else {
            let content = contentBounds()
            if content.isNull {
                canvas.contentOffset = CGPoint(x: o - canvas.bounds.width / 2, y: o - canvas.bounds.height / 2)
            } else {
                zoomToFit(animated: false)
            }
        }
    }

    private func layoutLayers() {
        let z = canvas.zoomScale
        let t = CGAffineTransform(scaleX: z, y: z)
        if itemsLayer.transform != t { itemsLayer.transform = t }
        if itemsLayer.layer.position != .zero { itemsLayer.layer.position = .zero }
        grid.zoom = z
        let s = grid.step
        let off = canvas.contentOffset
        let frame = CGRect(x: floor(off.x / s) * s, y: floor(off.y / s) * s,
                           width: canvas.bounds.width + 2 * s, height: canvas.bounds.height + 2 * s)
        if grid.frame != frame {
            let resized = grid.frame.size != frame.size
            grid.frame = frame
            if resized { grid.setNeedsDisplay() }
        }
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { layoutLayers() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { layoutLayers() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        layoutLayers()
        keepCanvasSize()
        markDirty()
    }

    /// The canvas stays 12 000 points square at every zoom.
    private func keepCanvasSize() {
        let expected = BoardCanvas.size * canvas.zoomScale
        if abs(canvas.contentSize.width - expected) > 1 || abs(canvas.contentSize.height - expected) > 1 {
            canvas.contentSize = CGSize(width: expected, height: expected)
        }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { markDirty() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { markDirty() } }

    // MARK: Mode and tools

    func setMode(_ m: Mode) {
        guard m != mode else { return }
        finishEditing()
        mode = m
        if m == .draw { select(nil) }
        applyMode()
        onStateChange?()
    }

    func setFingerDraws(_ on: Bool) {
        fingerDraws = on
        UserDefaults.standard.set(on, forKey: "fingerDraws")
        canvas.drawingPolicy = on ? .anyInput : .pencilOnly
        applyMode()
        onStateChange?()
    }

    private func applyMode() {
        let drawing = mode == .draw
        canvas.drawingGestureRecognizer.isEnabled = drawing
        // While drawing, fingers can still pick up and move items, unless fingers draw too.
        let touchTypes: [NSNumber] = drawing
            ? (fingerDraws ? [] : [NSNumber(value: UITouch.TouchType.direct.rawValue)])
            : [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        let gestures: [UIGestureRecognizer] = [tapGR, panGR, pressGR]
        for g in gestures {
            g.allowedTouchTypes = touchTypes
            g.isEnabled = !touchTypes.isEmpty
        }
        if view.window != nil {
            toolPicker.setVisible(drawing, forFirstResponder: canvas)
            if drawing { canvas.becomeFirstResponder() }
        }
    }

    func setBackground(_ bg: BoardBackground) {
        background = bg
        grid.style = bg
        store.setBackground(boardID, bg)
        onStateChange?()
    }

    var currentBackground: BoardBackground { background }

    // MARK: PencilKit

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { markDirty() }

    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) { onStateChange?() }

    // MARK: Undo

    func undo() { finishEditing(); boardUndo.undo(); onStateChange?() }
    func redo() { finishEditing(); boardUndo.redo(); onStateChange?() }

    @objc private func undoChanged() { onStateChange?() }

    /// Records an undo step that puts the items (and, when given, the ink) back as they were.
    private func recordUndo(_ before: [BoardItem], name: String, inkBefore: PKDrawing? = nil) {
        let after = items
        let inkAfter = inkBefore == nil ? nil : canvas.drawing
        guard before != after || inkBefore != nil else { return }
        boardUndo.registerUndo(withTarget: self) { target in
            target.restore(before, inkBefore, redoTo: after, inkAfter, name: name)
        }
        boardUndo.setActionName(name)
        markDirty()
        onStateChange?()
    }

    private func restore(_ list: [BoardItem], _ ink: PKDrawing?, redoTo: [BoardItem], _ redoInk: PKDrawing?, name: String) {
        boardUndo.registerUndo(withTarget: self) { target in
            target.restore(redoTo, redoInk, redoTo: list, ink, name: name)
        }
        boardUndo.setActionName(name)
        if let ink = ink { canvas.drawing = ink }
        setItems(list)
        markDirty()
    }

    private func setItems(_ list: [BoardItem]) {
        let keep = Set(list.map(\.id))
        for (id, v) in views where !keep.contains(id) { v.removeFromSuperview(); views[id] = nil }
        items = list
        for it in list {
            if let v = views[it.id] { v.apply(it) } else { addView(for: it) }
        }
        reorderViews()
        updateConnectors()
        setSelection(selection.filter { keep.contains($0) })
    }

    // MARK: Item views

    private func addView(for it: BoardItem) {
        let v = ItemView(item: it, image: it.t == .image ? store.image(boardID, it.file) : nil)
        v.onTextChange = { [weak self] text, height in self?.textChanged(it.id, text, height) }
        v.onEndEditing = { [weak self] in self?.finishEditing() }
        itemsLayer.addSubview(v)
        views[it.id] = v
    }

    private func reorderViews() {
        for it in items { if let v = views[it.id] { itemsLayer.bringSubviewToFront(v) } }
    }

    private func change(_ id: String, _ f: (inout BoardItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        f(&items[i])
        views[id]?.apply(items[i])
        if items[i].t != .connector { updateConnectors(touching: id) }
    }

    /// Re-routes connectors (all of them, or those attached to one item).
    private func updateConnectors(touching id: String? = nil) {
        var frames: [String: CGRect] = [:]
        for it in items where it.t != .connector { frames[it.id] = it.frame }
        for i in items.indices where items[i].t == .connector {
            let c = items[i]
            if let id = id, c.a != id && c.b != id { continue }
            guard let a = c.a.flatMap({ frames[$0] }), let b = c.b.flatMap({ frames[$0] }) else { continue }
            let e = ConnectorPath.ends(a, b)
            let box = CGRect(x: min(e.0.x, e.1.x), y: min(e.0.y, e.1.y), width: abs(e.1.x - e.0.x), height: abs(e.1.y - e.0.y)).insetBy(dx: -14, dy: -14)
            items[i].frame = box
            views[c.id]?.ends = e
            views[c.id]?.apply(items[i])
        }
    }

    /// Items under a canvas point, top first.
    private func item(at p: CGPoint, skipLocked: Bool = false) -> BoardItem? {
        let z = canvas.zoomScale
        let slop = 8 / z
        for it in items.reversed() {
            if skipLocked && it.isLocked { continue }
            if it.t == .connector {
                guard let e = views[it.id]?.ends else { continue }
                let o = BoardCanvas.origin
                let d = ConnectorPath.distance(p, CGPoint(x: e.0.x + o, y: e.0.y + o), CGPoint(x: e.1.x + o, y: e.1.y + o))
                if d < 16 / z { return it }
                continue
            }
            let f = it.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin)
            let hit = (it.t == .shape && (it.s ?? .rect).isOpen) ? f.insetBy(dx: -slop, dy: -max(slop, 18 / z)) : f.insetBy(dx: -slop, dy: -slop)
            if hit.contains(p) { return it }
        }
        return nil
    }

    private func onResizeHandle(_ p: CGPoint) -> Bool {
        guard let id = selectedID, let v = views[id], let it = selectedItem, it.t != .text, !it.isLocked else { return false }
        let c = v.convert(v.handleCenter, to: itemsLayer)
        return hypot(p.x - c.x, p.y - c.y) < 30 / canvas.zoomScale
    }

    /// Selects an item, or its whole group.
    func select(_ id: String?) {
        setSelection(id.map(groupMembers) ?? [])
    }

    func setSelection(_ ids: [String]) {
        if let e = editingID, ids != [e] { finishEditing() }
        let set = Set(ids)
        selection = items.map(\.id).filter { set.contains($0) }
        let single = selection.count == 1
        for v in views.values {
            v.isSelected = set.contains(v.item.id)
            v.showsHandle = single
        }
        onStateChange?()
    }

    func selectAll() {
        setSelection(items.filter { !$0.isLocked }.map(\.id))
    }

    private func groupMembers(of id: String) -> [String] {
        guard let g = items.first(where: { $0.id == id })?.g else { return [id] }
        return items.filter { $0.g == g }.map(\.id)
    }

    // MARK: Gestures

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        let p = g.location(in: itemsLayer)
        if g === panGR {
            guard editingID == nil else { return false }
            if onResizeHandle(p) { return true }
            if item(at: p, skipLocked: true) != nil { return true }
            // On empty space in Select mode, one finger draws a selection rectangle.
            return mode == .select
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Taps and long presses never block pinching and scrolling.
        return g !== panGR && other !== canvas.drawingGestureRecognizer
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: itemsLayer)
        if let from = connectFrom {
            endConnecting()
            if let it = item(at: p), it.t != .connector, it.id != from { connect(from, it.id) }
            return
        }
        if let it = item(at: p) {
            if editingID == it.id { return }
            if selectedID == it.id, views[it.id]?.hasText == true, !it.isLocked {
                startEditing(it.id)
            } else if selection.count > 1, selection.contains(it.id) {
                showMenu(at: p)
            } else {
                finishEditing()
                select(it.id)
                showMenu(at: p)
            }
        } else {
            finishEditing()
            select(nil)
            editMenu.dismissMenu()
        }
    }

    @objc private func onPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        let p = g.location(in: itemsLayer)
        finishEditing()
        if let it = item(at: p) { select(it.id) } else { select(nil) }
        showMenu(at: p)
    }

    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: itemsLayer)
        switch g.state {
        case .began:
            editMenu.dismissMenu()
            if onResizeHandle(p), let it = selectedItem {
                drag = Drag(ids: [it.id], starts: [it.id: it.frame], before: items, resize: true, inkBefore: canvas.drawing, riders: [])
            } else if let it = item(at: p, skipLocked: true) {
                if !selection.contains(it.id) { select(it.id) }
                let moving = selectedItems.filter { !$0.isLocked && $0.t != .connector }
                guard !moving.isEmpty else { drag = nil; return }
                let frames = moving.map { $0.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin) }
                drag = Drag(ids: moving.map(\.id), starts: Dictionary(uniqueKeysWithValues: moving.map { ($0.id, $0.frame) }),
                            before: items, resize: false, inkBefore: canvas.drawing, riders: inkRiding(on: frames))
            } else if mode == .select {
                finishEditing()
                marqueeStart = p
                updateMarquee(to: p)
            }
        case .changed:
            if marqueeStart != nil { updateMarquee(to: p); return }
            guard let d = drag else { return }
            let t = g.translation(in: itemsLayer)
            for id in d.ids {
                guard let start = d.starts[id] else { continue }
                change(id) { it in
                    var f = start
                    if d.resize {
                        f.size.width = max(40, start.width + t.x)
                        f.size.height = max(30, start.height + t.y)
                        if it.t == .image, start.width > 0 { f.size.height = f.width * start.height / start.width }
                    } else {
                        f.origin.x += t.x
                        f.origin.y += t.y
                    }
                    it.frame = f.integral
                }
            }
            if !d.riders.isEmpty {
                let dx = round(t.x), dy = round(t.y)
                var strokes = d.inkBefore.strokes
                for i in d.riders where i < strokes.count {
                    strokes[i].transform = strokes[i].transform.concatenating(CGAffineTransform(translationX: dx, y: dy))
                }
                canvas.drawing = PKDrawing(strokes: strokes)
            }
        case .ended, .cancelled, .failed:
            if let start = marqueeStart {
                marqueeStart = nil
                marquee.isHidden = true
                let r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
                var ids: [String] = []
                for it in items where !it.isLocked && it.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin).intersects(r) {
                    ids.append(contentsOf: groupMembers(of: it.id))
                }
                setSelection(ids)
                if !ids.isEmpty { showMenu(at: CGPoint(x: r.midX, y: r.minY)) }
                return
            }
            guard let d = drag else { return }
            drag = nil
            recordUndo(d.before, name: d.resize ? "Resize" : "Move", inkBefore: d.riders.isEmpty ? nil : d.inkBefore)
        default:
            break
        }
    }

    /// Strokes drawn on top of these items (at least three quarters inside one of them).
    private func inkRiding(on frames: [CGRect]) -> [Int] {
        var out: [Int] = []
        for (i, stroke) in canvas.drawing.strokes.enumerated() {
            let b = stroke.renderBounds
            let area = max(1, b.width * b.height)
            for f in frames {
                let x = b.intersection(f)
                if !x.isNull, x.width * x.height >= area * 0.75 { out.append(i); break }
            }
        }
        return out
    }

    private func updateMarquee(to p: CGPoint) {
        guard let s = marqueeStart else { return }
        let r = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
        marquee.frame = itemsLayer.convert(r, to: view)
        marquee.isHidden = false
    }

    // MARK: Typing

    func startEditing(_ id: String) {
        guard let v = views[id], v.hasText else { return }
        if mode == .draw { toolPicker.setVisible(false, forFirstResponder: canvas) }
        select(id)
        editingID = id
        textBefore = items
        v.beginEditing()
        editMenu.dismissMenu()
    }

    func finishEditing() {
        guard let id = editingID else { return }
        editingID = nil
        views[id]?.endEditing()
        if let before = textBefore { recordUndo(before, name: "Typing") }
        textBefore = nil
        if mode == .draw && view.window != nil {
            toolPicker.setVisible(true, forFirstResponder: canvas)
            canvas.becomeFirstResponder()
        }
        onStateChange?()
    }

    private func textChanged(_ id: String, _ text: String, _ height: CGFloat?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].text = text
        if let h = height { items[i].h = Double(h); views[id]?.apply(items[i]) }
        markDirty()
    }

    // MARK: Adding things

    /// Centre of what is on screen, in world coordinates.
    private var visibleCenterWorld: CGPoint {
        let z = canvas.zoomScale
        let c = CGPoint(x: (canvas.contentOffset.x + canvas.bounds.width / 2) / z,
                        y: (canvas.contentOffset.y + canvas.bounds.height / 2) / z)
        return CGPoint(x: c.x - BoardCanvas.origin, y: c.y - BoardCanvas.origin)
    }

    private func worldPoint(_ canvasPoint: CGPoint) -> CGPoint {
        CGPoint(x: canvasPoint.x - BoardCanvas.origin, y: canvasPoint.y - BoardCanvas.origin)
    }

    /// Moves a new item down and right until it no longer sits exactly on another one.
    private func nudged(_ it: BoardItem) -> BoardItem {
        var it = it
        var tries = 0
        while tries < 20, items.contains(where: { abs($0.x - it.x) < 24 && abs($0.y - it.y) < 24 }) ||
                items.contains(where: { $0.frame.intersection(it.frame).width * $0.frame.intersection(it.frame).height > it.w * it.h * 0.5 }) {
            it.x += 36; it.y += 36
            tries += 1
        }
        return it
    }

    private func insert(_ newItems: [BoardItem], name: String, edit: Bool = false, nudge: Bool = true) {
        let new = nudge && newItems.count == 1 ? newItems.map(nudged) : newItems
        let before = items
        items.append(contentsOf: new)
        new.forEach { addView(for: $0) }
        updateConnectors()
        recordUndo(before, name: name)
        if new.count == 1, let it = new.first {
            if mode == .draw && !edit { setMode(.select) }
            select(it.id)
            if edit { startEditing(it.id) }
        } else if new.count > 1 {
            if mode == .draw { setMode(.select) }
            setSelection(new.map(\.id))
        }
    }

    func addNote(at world: CGPoint? = nil) {
        let c = world ?? visibleCenterWorld
        insert([BoardItem(t: .note, frame: CGRect(x: c.x - 110, y: c.y - 110, width: 220, height: 220), c: "yellow", text: "")], name: "Add Note", edit: true)
    }

    func addText(at world: CGPoint? = nil) {
        let c = world ?? visibleCenterWorld
        var it = BoardItem(t: .text, frame: CGRect(x: c.x - 160, y: c.y - 22, width: 320, height: 44), c: "graphite", text: "")
        it.fs = 26
        insert([it], name: "Add Text", edit: true)
    }

    func addShape(_ kind: ShapeKind, at world: CGPoint? = nil) {
        let c = world ?? visibleCenterWorld
        let s = kind.defaultSize
        var it = BoardItem(t: .shape, frame: CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height), c: "blue", text: "")
        it.s = kind
        insert([it], name: "Add Shape")
    }

    /// Adds photos (from the picker, paste or drag and drop).
    func addImages(_ images: [UIImage], at world: CGPoint? = nil) {
        var c = world ?? visibleCenterWorld
        var new: [BoardItem] = []
        for img in images {
            guard let encoded = ImageTools.encode(img) else { continue }
            let (data, ext, cut) = encoded
            let file = store.addImage(to: boardID, data: data, ext: ext)
            let fit = ImageTools.fitSize(img.size, max: 420)
            var it = BoardItem(t: .image, frame: CGRect(x: c.x - fit.width / 2, y: c.y - fit.height / 2, width: fit.width, height: fit.height))
            it.file = file
            it.cut = cut ? true : nil
            new.append(it)
            c.x += 30; c.y += 30
        }
        if !new.isEmpty { insert(new, name: "Add Photo") }
    }

    func addImageData(_ data: Data) {
        if let img = UIImage(data: data) { addImages([img]) }
    }

    // MARK: Item actions (on the selection)

    private var movableSelection: [BoardItem] { selectedItems.filter { !$0.isLocked && $0.t != .connector } }

    func deleteSelected() {
        var gone = Set(selectedItems.filter { !$0.isLocked }.map(\.id))
        guard !gone.isEmpty else { return }
        // Connectors go with the items they join.
        for c in items where c.t == .connector && (gone.contains(c.a ?? "") || gone.contains(c.b ?? "")) { gone.insert(c.id) }
        finishEditing()
        let before = items
        items.removeAll { gone.contains($0.id) }
        for id in gone { views[id]?.removeFromSuperview(); views[id] = nil }
        setSelection([])
        recordUndo(before, name: "Delete")
    }

    func duplicateSelected() {
        let src = selectedItems
        guard !src.isEmpty else { return }
        var groups: [String: String] = [:]
        let newIDs = Dictionary(uniqueKeysWithValues: src.map { ($0.id, makeID()) })
        let copies: [BoardItem] = src.compactMap { it in
            var copy = it
            copy.id = newIDs[it.id]!
            if it.t == .connector {
                guard let a = it.a.flatMap({ newIDs[$0] }), let b = it.b.flatMap({ newIDs[$0] }) else { return nil }
                copy.a = a; copy.b = b
            }
            copy.x += 30; copy.y += 30
            copy.lk = nil
            if let g = it.g { copy.g = groups[g] ?? { let n = makeID(); groups[g] = n; return n }() }
            if it.t == .image, let f = it.file, let data = try? Data(contentsOf: store.imageURL(boardID, f)) {
                copy.file = store.addImage(to: boardID, data: data, ext: (f as NSString).pathExtension)
            }
            return copy
        }
        insert(copies, name: "Duplicate", nudge: false)
    }

    func setColor(_ c: String) {
        let ids = selectedItems.filter { $0.t != .image }.map(\.id)
        guard !ids.isEmpty else { return }
        let before = items
        for id in ids { change(id) { $0.c = c } }
        recordUndo(before, name: "Colour")
    }

    func setFont(_ f: TextFont) {
        let ids = selectedItems.filter { $0.t != .image }.map(\.id)
        guard !ids.isEmpty else { return }
        let before = items
        for id in ids {
            change(id) { $0.ff = f }
            if let h = views[id]?.fittingTextHeight() { change(id) { $0.h = Double(h) } }
        }
        recordUndo(before, name: "Font")
    }

    func changeTextSize(by step: Double) {
        guard let id = selectedID else { return }
        let before = items
        change(id) { $0.fs = min(96, max(12, ($0.fs ?? 26) + step)) }
        if let h = views[id]?.fittingTextHeight() { change(id) { $0.h = Double(h) } }
        recordUndo(before, name: "Text Size")
    }

    func bringToFront() { reorderSelected(toFront: true) }
    func sendToBack() { reorderSelected(toFront: false) }

    private func reorderSelected(toFront: Bool) {
        let ids = Set(selection)
        guard !ids.isEmpty else { return }
        let before = items
        let picked = items.filter { ids.contains($0.id) }
        let rest = items.filter { !ids.contains($0.id) }
        items = toFront ? rest + picked : picked + rest
        reorderViews()
        recordUndo(before, name: toFront ? "Bring to Front" : "Send to Back")
    }

    // MARK: Groups, locking, aligning

    var selectionIsGrouped: Bool {
        let gs = Set(selectedItems.map(\.g))
        return selection.count > 1 && gs.count == 1 && gs.first! != nil
    }

    func groupSelected() {
        guard selection.count > 1 else { return }
        let before = items
        let g = makeID()
        for id in selection { change(id) { $0.g = g } }
        recordUndo(before, name: "Group")
    }

    func ungroupSelected() {
        let before = items
        for id in selection { change(id) { $0.g = nil } }
        recordUndo(before, name: "Ungroup")
    }

    func setLocked(_ on: Bool) {
        let before = items
        for id in selection { change(id) { $0.lk = on ? true : nil } }
        recordUndo(before, name: on ? "Lock" : "Unlock")
        setSelection(selection)
    }

    enum Align { case left, centre, right, top, middle, bottom, spreadAcross, spreadDown }

    func align(_ how: Align) {
        let sel = movableSelection
        guard sel.count > 1 else { return }
        let before = items
        let box = sel.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        switch how {
        case .left: for it in sel { change(it.id) { $0.x = Double(box.minX) } }
        case .centre: for it in sel { change(it.id) { $0.x = Double(box.midX) - $0.w / 2 } }
        case .right: for it in sel { change(it.id) { $0.x = Double(box.maxX) - $0.w } }
        case .top: for it in sel { change(it.id) { $0.y = Double(box.minY) } }
        case .middle: for it in sel { change(it.id) { $0.y = Double(box.midY) - $0.h / 2 } }
        case .bottom: for it in sel { change(it.id) { $0.y = Double(box.maxY) - $0.h } }
        case .spreadAcross, .spreadDown:
            let across = how == .spreadAcross
            let sorted = sel.sorted { across ? $0.x < $1.x : $0.y < $1.y }
            let total = sorted.reduce(0.0) { $0 + (across ? $1.w : $1.h) }
            let span = across ? Double(box.width) : Double(box.height)
            let gap = max(0, (span - total) / Double(sorted.count - 1))
            var pos = across ? Double(box.minX) : Double(box.minY)
            for it in sorted {
                change(it.id) { if across { $0.x = pos } else { $0.y = pos } }
                pos += (across ? it.w : it.h) + gap
            }
        }
        recordUndo(before, name: "Align")
    }

    // MARK: Connectors

    func startConnecting(from id: String) {
        connectFrom = id
        hint.isHidden = false
        editMenu.dismissMenu()
    }

    private func endConnecting() {
        connectFrom = nil
        hint.isHidden = true
    }

    func connect(_ a: String, _ b: String) {
        guard a != b, !items.contains(where: { $0.t == .connector && $0.a == a && $0.b == b }) else { return }
        var c = BoardItem(t: .connector, frame: .zero, c: "graphite")
        c.a = a; c.b = b
        let before = items
        // Connectors sit under the items they join.
        let firstIndex = items.firstIndex { $0.id == a || $0.id == b } ?? 0
        items.insert(c, at: firstIndex)
        addView(for: c)
        reorderViews()
        updateConnectors()
        recordUndo(before, name: "Connect")
        select(c.id)
    }

    func setArrow(_ on: Bool) {
        guard let id = selectedID else { return }
        let before = items
        change(id) { $0.ae = on ? nil : false }
        recordUndo(before, name: on ? "Show Arrow" : "Hide Arrow")
    }

    func reverseConnector() {
        guard let id = selectedID else { return }
        let before = items
        change(id) { c in let a = c.a; c.a = c.b; c.b = a }
        updateConnectors(touching: nil)
        recordUndo(before, name: "Reverse")
    }

    // MARK: Copy and paste

    func copySelected() {
        let sel = selectedItems
        guard !sel.isEmpty else { return }
        var pasteItems: [String: Any] = [:]
        let payload: [ClipItem] = sel.map { it in
            var clip = ClipItem(item: it, image: nil)
            if it.t == .image, let f = it.file, let data = try? Data(contentsOf: store.imageURL(boardID, f)) {
                clip.image = data
                if sel.count == 1, let img = UIImage(data: data) { pasteItems[UTType.png.identifier] = img.pngData() ?? data }
            }
            return clip
        }
        let texts = sel.compactMap(\.text).filter { !$0.isEmpty }
        if !texts.isEmpty { pasteItems[UTType.utf8PlainText.identifier] = texts.joined(separator: "\n\n") }
        if let data = try? JSONEncoder().encode(payload) { pasteItems[ClipItem.type] = data }
        UIPasteboard.general.setItems([pasteItems])
    }

    func cutSelected() { copySelected(); deleteSelected() }

    var canPaste: Bool {
        let pb = UIPasteboard.general
        return pb.contains(pasteboardTypes: [ClipItem.type]) || pb.hasImages || pb.hasStrings
    }

    func paste(at world: CGPoint? = nil) {
        let pb = UIPasteboard.general
        let c = world ?? visibleCenterWorld
        if let data = pb.data(forPasteboardType: ClipItem.type), let clips = try? JSONDecoder().decode([ClipItem].self, from: data) {
            // Keep the pieces where they were relative to each other, centred on the spot.
            let box = clips.map(\.item.frame).reduce(CGRect.null) { $0.union($1) }
            let dx = Double(c.x - box.midX), dy = Double(c.y - box.midY)
            var groups: [String: String] = [:]
            let newIDs = Dictionary(clips.map { ($0.item.id, makeID()) }, uniquingKeysWith: { a, _ in a })
            var new: [BoardItem] = []
            for clip in clips {
                var it = clip.item
                it.id = newIDs[it.id] ?? makeID()
                if it.t == .connector {
                    guard let a = it.a.flatMap({ newIDs[$0] }), let b = it.b.flatMap({ newIDs[$0] }) else { continue }
                    it.a = a; it.b = b
                }
                it.x += dx; it.y += dy
                it.lk = nil
                if let g = it.g { it.g = groups[g] ?? { let n = makeID(); groups[g] = n; return n }() }
                if it.t == .image {
                    guard let d = clip.image else { continue }
                    it.file = store.addImage(to: boardID, data: d, ext: (it.file.map { ($0 as NSString).pathExtension }) ?? "png")
                }
                new.append(it)
            }
            insert(new, name: "Paste")
        } else if let imgs = pb.images, !imgs.isEmpty {
            addImages(imgs, at: c)
        } else if let s = pb.string, !s.isEmpty {
            let it = BoardItem(t: .note, frame: CGRect(x: c.x - 110, y: c.y - 110, width: 220, height: 220), c: "yellow", text: s)
            insert([it], name: "Paste")
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) { return editingID == nil && canPaste }
        if action == #selector(copy(_:)) || action == #selector(cut(_:)) || action == #selector(delete(_:)) {
            return editingID == nil && !selection.isEmpty
        }
        if action == #selector(selectAll(_:)) { return editingID == nil && !items.isEmpty }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) { paste(at: nil) }
    override func copy(_ sender: Any?) { copySelected() }
    override func cut(_ sender: Any?) { cutSelected() }
    override func delete(_ sender: Any?) { deleteSelected() }
    override func selectAll(_ sender: Any?) { if mode == .draw { setMode(.select) }; selectAll() }

    // MARK: Edit menu

    private func showMenu(at canvasPoint: CGPoint) {
        menuPoint = canvasPoint
        let z = canvas.zoomScale
        let p = CGPoint(x: canvasPoint.x * z, y: canvasPoint.y * z)
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: p))
    }

    private func action(_ title: String, _ symbol: String, destructive: Bool = false, state: UIMenuElement.State = .off,
                        _ run: @escaping (BoardCanvas) -> Void) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol), attributes: destructive ? .destructive : [], state: state) { [weak self] _ in
            if let self = self { run(self) }
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        let world = worldPoint(menuPoint)
        let sel = selectedItems
        guard !sel.isEmpty else {
            var acts: [UIMenuElement] = []
            if canPaste { acts.append(action("Paste", "doc.on.clipboard") { $0.paste(at: world) }) }
            acts.append(action("Note", "note.text") { $0.addNote(at: world) })
            acts.append(action("Text", "textformat") { $0.addText(at: world) })
            if !items.isEmpty { acts.append(action("Select All", "checkmark.circle") { c in if c.mode == .draw { c.setMode(.select) }; c.selectAll() }) }
            return UIMenu(children: acts)
        }
        let allLocked = sel.allSatisfy(\.isLocked)
        var acts: [UIMenuElement] = []
        if allLocked {
            acts.append(action("Unlock", "lock.open") { $0.setLocked(false) })
            acts.append(action("Copy", "doc.on.doc") { $0.copySelected() })
            acts.append(action("Duplicate", "plus.square.on.square") { $0.duplicateSelected() })
            return UIMenu(children: acts)
        }
        if sel.count == 1, let c = sel.first, c.t == .connector {
            let colours = Palette.inkNames.map { name in
                UIAction(title: name.capitalized, image: swatch(Palette.ink(name)), state: c.c == name ? .on : .off) { [weak self] _ in self?.setColor(name) }
            }
            acts.append(UIMenu(title: "Colour", image: UIImage(systemName: "paintpalette"), children: colours))
            acts.append(c.hasArrow ? action("Hide Arrow", "line.diagonal") { $0.setArrow(false) }
                                   : action("Show Arrow", "arrow.right") { $0.setArrow(true) })
            acts.append(action("Reverse", "arrow.left.arrow.right") { $0.reverseConnector() })
            acts.append(action("Delete", "trash", destructive: true) { $0.deleteSelected() })
            return UIMenu(children: acts)
        }
        if sel.count == 1, let it = sel.first, views[it.id]?.hasText == true {
            acts.append(action("Edit", "character.cursor.ibeam") { $0.startEditing(it.id) })
        }
        if sel.count == 1, let it = sel.first {
            acts.append(action("Connect to…", "arrow.up.right") { $0.startConnecting(from: it.id) })
        }
        let joinable = sel.filter { $0.t != .connector }
        if sel.count == 2, joinable.count == 2 {
            acts.append(action("Connect", "arrow.up.right") { $0.connect(joinable[0].id, joinable[1].id) })
        }
        acts.append(action("Copy", "doc.on.doc") { $0.copySelected() })
        acts.append(action("Cut", "scissors") { $0.cutSelected() })
        acts.append(action("Duplicate", "plus.square.on.square") { $0.duplicateSelected() })
        if sel.count > 1 {
            if selectionIsGrouped { acts.append(action("Ungroup", "rectangle.3.group.bubble") { $0.ungroupSelected() }) }
            else { acts.append(action("Group", "rectangle.3.group") { $0.groupSelected() }) }
            var aligns: [UIMenuElement] = [
                action("Left", "align.horizontal.left") { $0.align(.left) },
                action("Centre", "align.horizontal.center") { $0.align(.centre) },
                action("Right", "align.horizontal.right") { $0.align(.right) },
                action("Top", "align.vertical.top") { $0.align(.top) },
                action("Middle", "align.vertical.center") { $0.align(.middle) },
                action("Bottom", "align.vertical.bottom") { $0.align(.bottom) },
            ]
            if sel.count > 2 {
                aligns.append(action("Spread Across", "distribute.horizontal.center") { $0.align(.spreadAcross) })
                aligns.append(action("Spread Down", "distribute.vertical.center") { $0.align(.spreadDown) })
            }
            acts.append(UIMenu(title: "Align", image: UIImage(systemName: "align.horizontal.left"), children: aligns))
        }
        let kinds = Set(sel.map(\.t))
        if kinds.count == 1, let kind = kinds.first, kind != .image {
            let names = kind == .note ? Palette.noteNames : Palette.inkNames
            let current = sel.count == 1 ? sel[0].c : nil
            let colours = names.map { name in
                UIAction(title: name.capitalized, image: swatch(kind == .note ? Palette.note(name) : Palette.ink(name)),
                         state: current == name ? .on : .off) { [weak self] _ in self?.setColor(name) }
            }
            acts.append(UIMenu(title: "Colour", image: UIImage(systemName: "paintpalette"), children: colours))
            let fonts = TextFont.allCases.map { f in
                UIAction(title: f.label, state: sel.count == 1 && sel[0].textFont == f ? .on : .off) { [weak self] _ in self?.setFont(f) }
            }
            acts.append(UIMenu(title: "Font", image: UIImage(systemName: "textformat"), children: fonts))
        }
        if sel.count == 1, sel[0].t == .text {
            acts.append(action("Bigger", "textformat.size.larger") { $0.changeTextSize(by: 6) })
            acts.append(action("Smaller", "textformat.size.smaller") { $0.changeTextSize(by: -6) })
        }
        acts.append(action("Bring to Front", "square.3.layers.3d.top.filled") { $0.bringToFront() })
        acts.append(action("Send to Back", "square.3.layers.3d.bottom.filled") { $0.sendToBack() })
        acts.append(action("Lock", "lock") { $0.setLocked(true) })
        acts.append(action("Delete", "trash", destructive: true) { $0.deleteSelected() })
        return UIMenu(children: acts)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        let box = selectedItems.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        guard !box.isNull else {
            let z = canvas.zoomScale
            return CGRect(x: menuPoint.x * z, y: menuPoint.y * z, width: 1, height: 1)
        }
        let f = box.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin)
        let z = canvas.zoomScale
        return CGRect(x: f.minX * z, y: f.minY * z, width: f.width * z, height: f.height * z)
    }

    private func swatch(_ c: UIColor) -> UIImage {
        let size = CGSize(width: 20, height: 20)
        return UIGraphicsImageRenderer(size: size).image { _ in
            c.setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)).fill()
        }.withRenderingMode(.alwaysOriginal)
    }

    // MARK: Drag and drop from other apps

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.canLoadObjects(ofClass: UIImage.self) || session.canLoadObjects(ofClass: NSString.self)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        let world = worldPoint(session.location(in: itemsLayer))
        if session.canLoadObjects(ofClass: UIImage.self) {
            _ = session.loadObjects(ofClass: UIImage.self) { [weak self] objs in
                let imgs = objs.compactMap { $0 as? UIImage }
                DispatchQueue.main.async { self?.addImages(imgs, at: world) }
            }
        } else {
            _ = session.loadObjects(ofClass: NSString.self) { [weak self] objs in
                guard let s = objs.first as? String, !s.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    let it = BoardItem(t: .note, frame: CGRect(x: world.x - 110, y: world.y - 110, width: 220, height: 220), c: "yellow", text: s)
                    self.insert([it], name: "Drop")
                }
            }
        }
    }

    // MARK: View

    /// Everything on the board, in canvas coordinates.
    func contentBounds() -> CGRect {
        var r = canvas.drawing.strokes.isEmpty ? CGRect.null : canvas.drawing.bounds
        for it in items { r = r.union(it.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin)) }
        return r
    }

    func zoomToFit(animated: Bool = true) {
        let content = contentBounds()
        guard !content.isNull, canvas.bounds.width > 0 else {
            let o = BoardCanvas.origin
            canvas.setZoomScale(1, animated: animated)
            canvas.setContentOffset(CGPoint(x: o - canvas.bounds.width / 2, y: o - canvas.bounds.height / 2), animated: animated)
            return
        }
        let pad: CGFloat = 60
        let r = content.insetBy(dx: -pad, dy: -pad)
        let top: CGFloat = 70, bottom: CGFloat = 110
        let availW = canvas.bounds.width, availH = canvas.bounds.height - top - bottom
        let z = min(1.5, max(canvas.minimumZoomScale, min(availW / r.width, availH / r.height)))
        canvas.setZoomScale(z, animated: false)
        let off = CGPoint(x: r.midX * z - availW / 2, y: r.midY * z - availH / 2 - top)
        canvas.setContentOffset(off, animated: animated)
        layoutLayers()
    }

    // MARK: Saving

    private func markDirty() {
        dirty = true
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in self?.saveNow() }
    }

    @objc func saveNow() {
        saveTimer?.invalidate()
        guard dirty else { return }
        dirty = false
        let view = BoardViewState(x: Double(canvas.contentOffset.x), y: Double(canvas.contentOffset.y), zoom: Double(canvas.zoomScale))
        store.saveBoard(boardID, file: BoardFile(items: items, view: view), drawing: canvas.drawing)
    }

    private func makeThumbnail() {
        let file = BoardFile(items: items, view: nil)
        if let img = BoardRenderer.thumbnail(boardID: boardID, file: file, drawing: canvas.drawing, background: background, store: store) {
            store.setThumbnail(boardID, img)
        }
    }

    /// The current board as a PDF file.
    func exportPDF() -> URL? {
        saveNow()
        let name = store.board(boardID)?.name ?? "Board"
        return BoardRenderer.pdf(boards: [(boardID, name, BoardFile(items: items, view: nil), canvas.drawing)], store: store, fileName: name)
    }
}

/// What goes on the clipboard when an item is copied.
struct ClipItem: Codable {
    static let type = "cz.kopecky.miroboard.items"
    var item: BoardItem
    var image: Data?
}

enum ImageTools {
    /// Encodes a photo for storage: PNG when it has see-through parts, JPEG otherwise; at most 2400 px.
    static func encode(_ image: UIImage) -> (Data, String, Bool)? {
        let img = downscale(image, max: 2400)
        let cut = hasAlpha(img)
        if cut, let png = img.pngData() { return (png, "png", true) }
        if let jpg = img.jpegData(compressionQuality: 0.88) { return (jpg, "jpg", false) }
        return nil
    }

    static func hasAlpha(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        // An alpha channel is often present but unused: look at the corners.
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        for i in stride(from: 3, to: 8 * 8 * 4, by: 4) where data[i] < 250 { return true }
        return false
    }

    static func downscale(_ image: UIImage, max side: CGFloat) -> UIImage {
        let s = image.size
        let scale = min(1, side / max(s.width * image.scale, s.height * image.scale))
        if scale >= 1 && image.imageOrientation == .up { return image }
        let size = CGSize(width: floor(s.width * image.scale * scale), height: floor(s.height * image.scale * scale))
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = !hasAlphaChannel(image)
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    private static func hasAlphaChannel(_ image: UIImage) -> Bool {
        guard let info = image.cgImage?.alphaInfo else { return false }
        return !(info == .none || info == .noneSkipFirst || info == .noneSkipLast)
    }

    static func fitSize(_ s: CGSize, max m: CGFloat) -> CGSize {
        guard s.width > 0, s.height > 0 else { return CGSize(width: m, height: m) }
        let k = min(1, m / max(s.width, s.height))
        return CGSize(width: (s.width * k).rounded(), height: (s.height * k).rounded())
    }
}
