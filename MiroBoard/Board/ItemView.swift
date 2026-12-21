import UIKit

/// One note, text box, shape or photo on the board. Lives in canvas coordinates inside the
/// items layer, which scales with the board's zoom.
final class ItemView: UIView, UITextViewDelegate {
    private(set) var item: BoardItem
    private let image: UIImage?
    var onTextChange: ((String, CGFloat?) -> Void)?   // new text, new height for text boxes
    var onEndEditing: (() -> Void)?

    private let shapeLayer = CAShapeLayer()
    private let selectionLayer = CAShapeLayer()
    private let handle = UIView()
    private var textView: UITextView?
    private var imageView: UIImageView?

    var isSelected = false { didSet { updateSelection() } }
    /// For a connector: where it starts and ends, in world coordinates.
    var ends: (CGPoint, CGPoint)? { didSet { setNeedsLayout() } }
    /// The resize handle shows only when this item is selected on its own.
    var showsHandle = true { didSet { updateSelection() } }
    private(set) var isEditing = false

    static let handleSize: CGFloat = 26

    init(item: BoardItem, image: UIImage?) {
        self.item = item
        self.image = image
        super.init(frame: .zero)
        isUserInteractionEnabled = false     // gestures are handled by the board
        clipsToBounds = false
        build()
        apply(item)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var hasText: Bool {
        switch item.t {
        case .note, .text: return true
        case .shape: return !(item.s ?? .rect).isOpen
        case .image, .connector: return false
        }
    }

    private func build() {
        switch item.t {
        case .note:
            layer.cornerRadius = 6
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.16
            layer.shadowRadius = 8
            layer.shadowOffset = CGSize(width: 0, height: 4)
            addTextView(inset: UIEdgeInsets(top: 14, left: 12, bottom: 12, right: 12))
        case .text:
            addTextView(inset: UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
        case .shape:
            shapeLayer.lineWidth = 3
            shapeLayer.lineJoin = .round
            shapeLayer.lineCap = .round
            layer.addSublayer(shapeLayer)
            if hasText { addTextView(inset: UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)) }
        case .connector:
            shapeLayer.lineWidth = 2.5
            shapeLayer.lineJoin = .round
            shapeLayer.lineCap = .round
            shapeLayer.fillColor = UIColor.clear.cgColor
            layer.addSublayer(shapeLayer)
        case .image:
            let iv = UIImageView(image: image)
            iv.contentMode = .scaleAspectFill
            iv.clipsToBounds = true
            iv.layer.cornerRadius = item.cut == true ? 0 : 6
            iv.backgroundColor = image == nil ? UIColor.secondarySystemFill : .clear
            addSubview(iv)
            imageView = iv
        }
        selectionLayer.fillColor = UIColor.clear.cgColor
        selectionLayer.strokeColor = Palette.accent.cgColor
        selectionLayer.lineWidth = 2
        selectionLayer.lineDashPattern = nil
        selectionLayer.isHidden = true
        layer.addSublayer(selectionLayer)
        handle.backgroundColor = .white
        handle.layer.borderColor = Palette.accent.cgColor
        handle.layer.borderWidth = 2.5
        handle.layer.cornerRadius = ItemView.handleSize / 2
        handle.isHidden = true
        addSubview(handle)
    }

    private func addTextView(inset: UIEdgeInsets) {
        let tv = UITextView()
        tv.backgroundColor = .clear
        tv.isScrollEnabled = false
        tv.isEditable = false
        tv.isSelectable = false
        tv.textContainerInset = inset
        tv.textContainer.lineFragmentPadding = 0
        tv.delegate = self
        tv.autocorrectionType = .default
        addSubview(tv)
        textView = tv
    }

    /// Shows the item's current state.
    func apply(_ newItem: BoardItem) {
        item = newItem
        frame = item.frame.offsetBy(dx: BoardCanvas.origin, dy: BoardCanvas.origin)
        switch item.t {
        case .note:
            backgroundColor = Palette.note(item.c)
            textView?.font = item.textFont.font(size: 19)
            textView?.textColor = Palette.noteText
        case .text:
            textView?.font = item.textFont.font(size: item.fontSize, weight: item.fontSize >= 30 ? .semibold : .regular)
            textView?.textColor = Palette.ink(item.c)
        case .shape:
            let col = Palette.ink(item.c)
            shapeLayer.strokeColor = col.resolvedColor(with: traitCollection).cgColor
            shapeLayer.fillColor = (item.s ?? .rect).isOpen ? UIColor.clear.cgColor : ShapePath.fill(for: col).resolvedColor(with: traitCollection).cgColor
            textView?.font = item.textFont.font(size: 18, weight: .medium)
            textView?.textColor = Palette.ink("graphite")
            textView?.textAlignment = .center
        case .connector:
            shapeLayer.strokeColor = Palette.ink(item.c).resolvedColor(with: traitCollection).cgColor
        case .image:
            break
        }
        if let tv = textView, !isEditing, tv.text != (item.text ?? "") { tv.text = item.text ?? "" }
        selectionLayer.lineDashPattern = item.isLocked ? [6, 5] : nil
        updateSelection()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        if item.t == .shape {
            shapeLayer.frame = b
            shapeLayer.path = ShapePath.path(item.s ?? .rect, size: b.size).cgPath
        }
        imageView?.frame = b
        if item.t == .connector, let e = ends {
            let o = CGPoint(x: item.frame.minX, y: item.frame.minY)
            shapeLayer.frame = b
            shapeLayer.path = ConnectorPath.path(from: CGPoint(x: e.0.x - o.x, y: e.0.y - o.y),
                                                 to: CGPoint(x: e.1.x - o.x, y: e.1.y - o.y), arrow: item.hasArrow).cgPath
        }
        if let tv = textView {
            if item.t == .shape {
                let fit = tv.sizeThatFits(CGSize(width: b.width, height: .greatestFiniteMagnitude))
                let hgt = min(b.height, fit.height)
                tv.frame = CGRect(x: 0, y: (b.height - hgt) / 2, width: b.width, height: hgt)
            } else {
                tv.frame = b
            }
        }
        if item.t == .note { layer.shadowPath = UIBezierPath(roundedRect: b, cornerRadius: 6).cgPath }
        selectionLayer.frame = b
        selectionLayer.path = UIBezierPath(roundedRect: b.insetBy(dx: -5, dy: -5), cornerRadius: 8).cgPath
        let s = ItemView.handleSize
        handle.frame = CGRect(x: b.maxX - s / 2 + 5, y: b.maxY - s / 2 + 5, width: s, height: s)
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.userInterfaceStyle != traitCollection.userInterfaceStyle { apply(item) }
    }

    private func updateSelection() {
        if item.t == .connector {
            selectionLayer.isHidden = true
            handle.isHidden = true
            shapeLayer.lineWidth = isSelected ? 5 : 2.5
            shapeLayer.shadowColor = Palette.accent.cgColor
            shapeLayer.shadowOpacity = isSelected ? 0.6 : 0
            shapeLayer.shadowRadius = 4
            shapeLayer.shadowOffset = .zero
            return
        }
        selectionLayer.isHidden = !isSelected
        handle.isHidden = !isSelected || !showsHandle || isEditing || item.t == .text || item.isLocked
    }

    /// Where the resize handle sits, in the item's own coordinates.
    var handleCenter: CGPoint { CGPoint(x: bounds.maxX + 5, y: bounds.maxY + 5) }

    // MARK: Typing

    func beginEditing() {
        guard let tv = textView else { return }
        isEditing = true
        isUserInteractionEnabled = true
        updateSelection()
        tv.isEditable = true
        tv.isSelectable = true
        focus(tv, tries: 6)
    }

    /// Asks for the keyboard. A menu that is still closing (the + menu) takes focus back,
    /// so this waits a moment and tries again until the text box has it.
    private func focus(_ tv: UITextView, tries: Int) {
        guard isEditing else { return }
        if tv.isFirstResponder || tv.becomeFirstResponder() {
            tv.selectedRange = NSRange(location: (tv.text as NSString).length, length: 0)
        }
        guard tries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak tv] in
            guard let self = self, let tv = tv, self.isEditing, !tv.isFirstResponder else { return }
            self.focus(tv, tries: tries - 1)
        }
    }

    func endEditing() {
        guard isEditing, let tv = textView else { return }
        isEditing = false
        isUserInteractionEnabled = false
        tv.isEditable = false
        tv.isSelectable = false
        tv.resignFirstResponder()
        updateSelection()
    }

    func textViewDidChange(_ textView: UITextView) {
        var height: CGFloat? = nil
        if item.t == .text {
            let fit = textView.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
            height = max(40, ceil(fit.height))
        }
        if item.t == .shape { setNeedsLayout() }
        onTextChange?(textView.text, height)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if isEditing { endEditing() }
        onEndEditing?()
    }

    /// The text box's height for its text at its width.
    func fittingTextHeight() -> CGFloat? {
        guard item.t == .text, let tv = textView else { return nil }
        let fit = tv.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        return max(40, ceil(fit.height))
    }
}

/// Holds the items. Lets touches through, except into the text box being typed in.
final class ItemsLayer: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for v in subviews.reversed() {
            guard let item = v as? ItemView, item.isEditing else { continue }
            if let hit = item.hitTest(convert(point, to: item), with: event) { return hit }
        }
        return nil
    }
}

/// Dots or lines under the board, drawn only for the visible area.
final class GridView: UIView {
    var style: BoardBackground = .dots { didSet { if style != oldValue { setNeedsDisplay() } } }
    var zoom: CGFloat = 1 { didSet { if zoom != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Distance between dots or lines on screen.
    var step: CGFloat {
        var s = (style == .lines ? 32 : 24) * zoom
        while s < 10 { s *= 2 }
        return s
    }

    override func draw(_ rect: CGRect) {
        guard style != .plain, let ctx = UIGraphicsGetCurrentContext() else { return }
        let s = step
        ctx.setFillColor(Palette.grid.resolvedColor(with: traitCollection).cgColor)
        if style == .dots {
            let r = max(0.9, min(1.6, 1.2 * zoom))
            var y: CGFloat = 0
            while y <= bounds.height + s {
                var x: CGFloat = 0
                while x <= bounds.width + s {
                    ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                    x += s
                }
                y += s
            }
        } else {
            var y: CGFloat = 0
            while y <= bounds.height + s {
                ctx.fill(CGRect(x: 0, y: y, width: bounds.width, height: 1))
                y += s
            }
        }
    }
}
