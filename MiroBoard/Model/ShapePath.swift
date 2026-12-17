import UIKit

/// The outline of each shape kind inside a w × h box (same shapes as the web version).
enum ShapePath {
    static func path(_ kind: ShapeKind, size: CGSize) -> UIBezierPath {
        let i: CGFloat = 1.5
        let W = max(2, size.width), H = max(2, size.height)
        func poly(_ pts: [CGPoint]) -> UIBezierPath {
            let p = UIBezierPath()
            p.move(to: pts[0]); pts.dropFirst().forEach { p.addLine(to: $0) }
            p.close(); return p
        }
        func rounded(_ r: CGFloat) -> UIBezierPath {
            let rr = min(r, (W - 2 * i) / 2, (H - 2 * i) / 2)
            return UIBezierPath(roundedRect: CGRect(x: i, y: i, width: W - 2 * i, height: H - 2 * i), cornerRadius: max(0, rr))
        }
        switch kind {
        case .rect:
            return rounded(min(10, min(W, H) * 0.08))
        case .rounded:
            return rounded(min(W, H) * 0.28)
        case .ellipse:
            return UIBezierPath(ovalIn: CGRect(x: i, y: i, width: W - 2 * i, height: H - 2 * i))
        case .triangle:
            return poly([CGPoint(x: W / 2, y: i), CGPoint(x: W - i, y: H - i), CGPoint(x: i, y: H - i)])
        case .diamond:
            return poly([CGPoint(x: W / 2, y: i), CGPoint(x: W - i, y: H / 2), CGPoint(x: W / 2, y: H - i), CGPoint(x: i, y: H / 2)])
        case .hexagon:
            return poly([CGPoint(x: W * 0.25, y: i), CGPoint(x: W * 0.75, y: i), CGPoint(x: W - i, y: H / 2),
                         CGPoint(x: W * 0.75, y: H - i), CGPoint(x: W * 0.25, y: H - i), CGPoint(x: i, y: H / 2)])
        case .star:
            let cx = W / 2, cy = H / 2 + H * 0.04, rx = W / 2 - i, ry = H / 2 - i
            let pts = (0..<10).map { k -> CGPoint in
                let a = -CGFloat.pi / 2 + CGFloat(k) * .pi / 5, m: CGFloat = k % 2 == 1 ? 0.45 : 1
                return CGPoint(x: cx + cos(a) * rx * m, y: cy + sin(a) * ry * m)
            }
            return poly(pts)
        case .heart:
            func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: i + x * (W - 2 * i), y: i + y * (H - 2 * i)) }
            let p = UIBezierPath()
            p.move(to: P(0.5, 0.96))
            p.addCurve(to: P(0, 0.3), controlPoint1: P(0.18, 0.74), controlPoint2: P(0, 0.52))
            p.addCurve(to: P(0.29, 0), controlPoint1: P(0, 0.12), controlPoint2: P(0.14, 0))
            p.addCurve(to: P(0.5, 0.16), controlPoint1: P(0.39, 0), controlPoint2: P(0.46, 0.06))
            p.addCurve(to: P(0.71, 0), controlPoint1: P(0.54, 0.06), controlPoint2: P(0.61, 0))
            p.addCurve(to: P(1, 0.3), controlPoint1: P(0.86, 0), controlPoint2: P(1, 0.12))
            p.addCurve(to: P(0.5, 0.96), controlPoint1: P(1, 0.52), controlPoint2: P(0.82, 0.74))
            p.close()
            return p
        case .bubble:
            let bh = H * 0.78, r = min(14, W / 4, bh / 3)
            let p = UIBezierPath(roundedRect: CGRect(x: i, y: i, width: W - 2 * i, height: bh - i), cornerRadius: r)
            let tail = UIBezierPath()
            tail.move(to: CGPoint(x: W * 0.4, y: bh - 1))
            tail.addLine(to: CGPoint(x: W * 0.2, y: H - i))
            tail.addLine(to: CGPoint(x: W * 0.25, y: bh - 1))
            tail.close()
            p.append(tail)
            return p
        case .arrow:
            let hl = min(22, W / 3)
            let p = UIBezierPath()
            p.move(to: CGPoint(x: i, y: H / 2)); p.addLine(to: CGPoint(x: W - i, y: H / 2))
            p.move(to: CGPoint(x: W - i - hl, y: H / 2 - hl * 0.6))
            p.addLine(to: CGPoint(x: W - i, y: H / 2))
            p.addLine(to: CGPoint(x: W - i - hl, y: H / 2 + hl * 0.6))
            return p
        case .line:
            let p = UIBezierPath()
            p.move(to: CGPoint(x: i, y: H / 2)); p.addLine(to: CGPoint(x: W - i, y: H / 2))
            return p
        }
    }

    /// Light fill under a closed shape: its colour mixed into the canvas.
    static func fill(for color: UIColor) -> UIColor {
        UIColor { tc in
            let c = color.resolvedColor(with: tc), bg = Palette.canvas.resolvedColor(with: tc)
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
            var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            c.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            bg.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            let k: CGFloat = 0.16
            return UIColor(red: r2 + (r1 - r2) * k, green: g2 + (g1 - g2) * k, blue: b2 + (b1 - b2) * k, alpha: 1)
        }
    }
}
