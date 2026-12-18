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
    private(set) var selectedID: String?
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

    private var drag: (id: String, start: CGRect, before: [BoardItem], resize: Bool)?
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

        itemsLayer.layer.anchorPoint = .zero
        itemsLayer.frame = CGRect(x: 0, y: 0, width: BoardCanvas.size, height: BoardCanvas.size)
        itemsLayer.isUserInteractionEnabled = true
        itemsLayer.backgroundColor = .clear
        canvas.insertSubview(itemsLayer, at: 0)
        grid.style = background
        canvas.insertSubview(grid, at: 0)

        for it in items { addView(for: it) }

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

    /// Records an undo step that puts the items back to `before`.
    private func recordUndo(_ before: [BoardItem], name: String) {
        let after = items
        guard before != after else { return }
        boardUndo.registerUndo(withTarget: self) { target in
            target.restore(before, redoTo: after, name: name)
        }
        boardUndo.setActionName(name)
        markDirty()
        onStateChange?()
    }

    private func restore(_ list: [BoardItem], redoTo: [BoardItem], name: String) {
        boardUndo.registerUndo(withTarget: self) { target in
            target.restore(redoTo, redoTo: list, name: name)
        }
        boardUndo.setActionName(name)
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
        if let s = selectedID, !keep.contains(s) { selectedID = nil }
        views.values.forEach { $0.isSelected = $0.item.id == selectedID }
        onStateChange?()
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
    }

    /// Items under a canvas point, top first.
    private func item(at p: CGPoint) -> BoardItem? {
        let z = canvas.zoomScale
        let slop = 8 / z
        for it in items.reversed() {
            let f = it.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin)
            let hit = (it.t == .shape && (it.s ?? .rect).isOpen) ? f.insetBy(dx: -slop, dy: -max(slop, 18 / z)) : f.insetBy(dx: -slop, dy: -slop)
            if hit.contains(p) { return it }
        }
        return nil
    }

    private func onResizeHandle(_ p: CGPoint) -> Bool {
        guard let id = selectedID, let v = views[id], let it = selectedItem, it.t != .text else { return false }
        let c = v.convert(v.handleCenter, to: itemsLayer)
        return hypot(p.x - c.x, p.y - c.y) < 30 / canvas.zoomScale
    }

    func select(_ id: String?) {
        if editingID != nil && editingID != id { finishEditing() }
        selectedID = id
        views.values.forEach { $0.isSelected = $0.item.id == id }
        onStateChange?()
    }

    // MARK: Gestures

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        let p = g.location(in: itemsLayer)
        if g === panGR {
            if onResizeHandle(p) { return true }
            return item(at: p) != nil && editingID == nil
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Taps and long presses never block pinching and scrolling.
        return g !== panGR && other !== canvas.drawingGestureRecognizer
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: itemsLayer)
        if let it = item(at: p) {
            if editingID == it.id { return }
            if selectedID == it.id, views[it.id]?.hasText == true {
                startEditing(it.id)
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
                drag = (it.id, it.frame, items, true)
            } else if let it = item(at: p) {
                select(it.id)
                drag = (it.id, it.frame, items, false)
            }
        case .changed:
            guard let d = drag else { return }
            let t = g.translation(in: itemsLayer)
            change(d.id) { it in
                var f = d.start
                if d.resize {
                    f.size.width = max(40, d.start.width + t.x)
                    f.size.height = max(30, d.start.height + t.y)
                    if it.t == .image, d.start.width > 0 {
                        f.size.height = f.width * d.start.height / d.start.width
                    }
                } else {
                    f.origin.x += t.x
                    f.origin.y += t.y
                }
                it.frame = f.integral
            }
        case .ended, .cancelled, .failed:
            guard let d = drag else { return }
            drag = nil
            recordUndo(d.before, name: d.resize ? "Resize" : "Move")
        default:
            break
        }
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

    private func insert(_ newItems: [BoardItem], name: String, edit: Bool = false) {
        let new = newItems.count == 1 ? newItems.map(nudged) : newItems
        let before = items
        items.append(contentsOf: new)
        new.forEach { addView(for: $0) }
        recordUndo(before, name: name)
        if new.count == 1, let it = new.first {
            if mode == .draw && !edit { setMode(.select) }
            select(it.id)
            if edit { startEditing(it.id) }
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

    // MARK: Item actions

    func deleteSelected() {
        guard let id = selectedID else { return }
        finishEditing()
        let before = items
        items.removeAll { $0.id == id }
        views[id]?.removeFromSuperview(); views[id] = nil
        selectedID = nil
        recordUndo(before, name: "Delete")
    }

    func duplicateSelected() {
        guard let it = selectedItem else { return }
        var copy = it
        copy.id = makeID()
        copy.x += 30; copy.y += 30
        if it.t == .image, let f = it.file, let data = try? Data(contentsOf: store.imageURL(boardID, f)) {
            copy.file = store.addImage(to: boardID, data: data, ext: (f as NSString).pathExtension)
        }
        insert([copy], name: "Duplicate")
    }

    func setColor(_ c: String) {
        guard let id = selectedID else { return }
        let before = items
        change(id) { $0.c = c }
        recordUndo(before, name: "Colour")
    }

    func setFont(_ f: TextFont) {
        guard let id = selectedID else { return }
        let before = items
        change(id) { $0.ff = f }
        if let h = views[id]?.fittingTextHeight() { change(id) { $0.h = Double(h) } }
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
        guard let i = items.firstIndex(where: { $0.id == selectedID }) else { return }
        let before = items
        let it = items.remove(at: i)
        if toFront { items.append(it) } else { items.insert(it, at: 0) }
        reorderViews()
        recordUndo(before, name: toFront ? "Bring to Front" : "Send to Back")
    }

    // MARK: Copy and paste

    func copySelected() {
        guard let it = selectedItem else { return }
        var pasteItems: [String: Any] = [:]
        var payload = ClipItem(item: it, image: nil)
        if it.t == .image, let f = it.file, let data = try? Data(contentsOf: store.imageURL(boardID, f)) {
            payload.image = data
            if let img = UIImage(data: data) { pasteItems[UTType.png.identifier] = img.pngData() ?? data }
        }
        if let text = it.text, !text.isEmpty { pasteItems[UTType.utf8PlainText.identifier] = text }
        if let data = try? JSONEncoder().encode([payload]) { pasteItems[ClipItem.type] = data }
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
            var new: [BoardItem] = []
            for clip in clips {
                var it = clip.item
                it.id = makeID()
                it.x = Double(c.x) - it.w / 2
                it.y = Double(c.y) - it.h / 2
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
            return editingID == nil && selectedID != nil
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) { paste(at: nil) }
    override func copy(_ sender: Any?) { copySelected() }
    override func cut(_ sender: Any?) { cutSelected() }
    override func delete(_ sender: Any?) { deleteSelected() }

    // MARK: Edit menu

    private func showMenu(at canvasPoint: CGPoint) {
        menuPoint = canvasPoint
        let z = canvas.zoomScale
        let p = CGPoint(x: canvasPoint.x * z, y: canvasPoint.y * z)
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: p))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        let world = worldPoint(menuPoint)
        guard let it = selectedItem else {
            var acts: [UIMenuElement] = []
            if canPaste {
                acts.append(UIAction(title: "Paste", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in self?.paste(at: world) })
            }
            acts.append(UIAction(title: "Note", image: UIImage(systemName: "note.text")) { [weak self] _ in self?.addNote(at: world) })
            acts.append(UIAction(title: "Text", image: UIImage(systemName: "textformat")) { [weak self] _ in self?.addText(at: world) })
            return UIMenu(children: acts)
        }
        var acts: [UIMenuElement] = []
        if views[it.id]?.hasText == true {
            acts.append(UIAction(title: "Edit", image: UIImage(systemName: "character.cursor.ibeam")) { [weak self] _ in self?.startEditing(it.id) })
        }
        acts.append(UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copySelected() })
        acts.append(UIAction(title: "Cut", image: UIImage(systemName: "scissors")) { [weak self] _ in self?.cutSelected() })
        acts.append(UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in self?.duplicateSelected() })
        if it.t != .image {
            let names = it.t == .note ? Palette.noteNames : Palette.inkNames
            let colours = names.map { name in
                UIAction(title: name.capitalized, image: swatch(it.t == .note ? Palette.note(name) : Palette.ink(name)),
                         state: it.c == name ? .on : .off) { [weak self] _ in self?.setColor(name) }
            }
            acts.append(UIMenu(title: "Colour", image: UIImage(systemName: "paintpalette"), children: colours))
        }
        if it.t == .note || it.t == .text || it.t == .shape {
            let fonts = TextFont.allCases.map { f in
                UIAction(title: f.label, state: it.textFont == f ? .on : .off) { [weak self] _ in self?.setFont(f) }
            }
            acts.append(UIMenu(title: "Font", image: UIImage(systemName: "textformat"), children: fonts))
        }
        if it.t == .text {
            acts.append(UIAction(title: "Bigger", image: UIImage(systemName: "textformat.size.larger")) { [weak self] _ in self?.changeTextSize(by: 6) })
            acts.append(UIAction(title: "Smaller", image: UIImage(systemName: "textformat.size.smaller")) { [weak self] _ in self?.changeTextSize(by: -6) })
        }
        acts.append(UIAction(title: "Bring to Front", image: UIImage(systemName: "square.3.layers.3d.top.filled")) { [weak self] _ in self?.bringToFront() })
        acts.append(UIAction(title: "Send to Back", image: UIImage(systemName: "square.3.layers.3d.bottom.filled")) { [weak self] _ in self?.sendToBack() })
        acts.append(UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.deleteSelected() })
        return UIMenu(children: acts)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        guard let it = selectedItem else {
            let z = canvas.zoomScale
            return CGRect(x: menuPoint.x * z, y: menuPoint.y * z, width: 1, height: 1)
        }
        let f = it.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin)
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
