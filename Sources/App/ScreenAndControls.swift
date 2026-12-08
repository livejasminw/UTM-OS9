import SwiftUI
import UIKit

// MARK: - Game screen

final class GameScreenUIView: UIView {
    weak var session: EmulatorSession?
    private var link: CADisplayLink?
    private var lastSerial = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.magnificationFilter = .nearest
        layer.contentsGravity = .resizeAspect
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        if window != nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func tick() {
        guard let session, session.frameSerial != lastSerial else {
            return
        }
        lastSerial = session.frameSerial
        layer.contents = session.currentImage()
    }
}

struct GameScreen: UIViewRepresentable {
    let session: EmulatorSession

    func makeUIView(context: Context) -> GameScreenUIView {
        let view = GameScreenUIView()
        view.session = session
        return view
    }

    func updateUIView(_ uiView: GameScreenUIView, context: Context) {
        uiView.session = session
    }
}

// MARK: - Touch controls

/// On-screen buttons. Fingers can slide from button to button; each pad reports the keys under its touches.
final class ControlPadUIView: UIView {
    enum Part {
        case full, left, right
    }

    struct Control {
        enum Shape {
            case dpad, circle, pill, shoulder
        }
        let keys: GBAKeys
        let label: String
        let shape: Shape
        var rect: CGRect = .zero
    }

    var part: Part = .full {
        didSet {
            setNeedsLayout()
        }
    }
    var showsShoulders = true {
        didSet {
            setNeedsLayout()
        }
    }
    var onKeys: ((GBAKeys) -> Void)?

    private var controls: [Control] = []
    private var shapeLayers: [CAShapeLayer] = []
    private var textLayers: [CATextLayer] = []
    private var pressed: GBAKeys = []
    private let haptics = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        controls = makeLayout(in: bounds)
        redraw()
    }

    private func makeLayout(in b: CGRect) -> [Control] {
        let w = b.width
        let h = b.height
        guard w > 10, h > 10 else {
            return []
        }
        var result: [Control] = []
        func add(_ keys: GBAKeys, _ label: String, _ shape: Control.Shape, _ rect: CGRect) {
            result.append(Control(keys: keys, label: label, shape: shape, rect: rect))
        }
        let shoulderH = min(44, h * 0.14)
        switch part {
        case .full:
            let top = showsShoulders ? shoulderH + 12 : 0
            if showsShoulders {
                add(.l, "L", .shoulder, CGRect(x: 12, y: 6, width: w * 0.3, height: shoulderH))
                add(.r, "R", .shoulder, CGRect(x: w - 12 - w * 0.3, y: 6, width: w * 0.3, height: shoulderH))
            }
            let area = CGRect(x: 0, y: top, width: w, height: h - top - 40)
            let s = min(w * 0.42, area.height * 0.9)
            add([], "", .dpad, CGRect(x: w * 0.25 - s / 2, y: area.midY - s / 2, width: s, height: s))
            let d = s * 0.4
            add(.a, "A", .circle, CGRect(x: w * 0.84 - d / 2, y: area.midY - d * 0.85, width: d, height: d))
            add(.b, "B", .circle, CGRect(x: w * 0.64 - d / 2, y: area.midY - d * 0.15, width: d, height: d))
            add(.select, "SELECT", .pill, CGRect(x: w * 0.5 - 92, y: h - 36, width: 80, height: 28))
            add(.start, "START", .pill, CGRect(x: w * 0.5 + 12, y: h - 36, width: 80, height: 28))
        case .left:
            if showsShoulders {
                add(.l, "L", .shoulder, CGRect(x: 8, y: 8, width: w - 16, height: shoulderH))
            }
            let s = min(w * 0.9, h * 0.5)
            add([], "", .dpad, CGRect(x: w / 2 - s / 2, y: h * 0.5 - s / 2, width: s, height: s))
            add(.select, "SELECT", .pill, CGRect(x: w / 2 - 40, y: h - 40, width: 80, height: 28))
        case .right:
            if showsShoulders {
                add(.r, "R", .shoulder, CGRect(x: 8, y: 8, width: w - 16, height: shoulderH))
            }
            let d = min(w * 0.4, h * 0.2)
            add(.a, "A", .circle, CGRect(x: w * 0.72 - d / 2, y: h * 0.45 - d / 2, width: d, height: d))
            add(.b, "B", .circle, CGRect(x: w * 0.32 - d / 2, y: h * 0.56 - d / 2, width: d, height: d))
            add(.start, "START", .pill, CGRect(x: w / 2 - 40, y: h - 40, width: 80, height: 28))
        }
        return result
    }

    private func path(for control: Control) -> UIBezierPath {
        let r = control.rect
        switch control.shape {
        case .circle:
            return UIBezierPath(ovalIn: r)
        case .pill:
            return UIBezierPath(roundedRect: r, cornerRadius: r.height / 2)
        case .shoulder:
            return UIBezierPath(roundedRect: r, cornerRadius: 10)
        case .dpad:
            let t = r.width / 3
            let p = UIBezierPath()
            p.append(UIBezierPath(roundedRect: CGRect(x: r.minX + t, y: r.minY, width: t, height: r.height), cornerRadius: 6))
            p.append(UIBezierPath(roundedRect: CGRect(x: r.minX, y: r.minY + t, width: r.width, height: t), cornerRadius: 6))
            return p
        }
    }

    private func redraw() {
        shapeLayers.forEach { $0.removeFromSuperlayer() }
        textLayers.forEach { $0.removeFromSuperlayer() }
        shapeLayers = []
        textLayers = []
        for control in controls {
            let shape = CAShapeLayer()
            shape.path = path(for: control).cgPath
            shape.fillRule = .nonZero
            shape.strokeColor = UIColor.white.withAlphaComponent(0.35).cgColor
            shape.lineWidth = 1.5
            layer.addSublayer(shape)
            shapeLayers.append(shape)

            if !control.label.isEmpty {
                let text = CATextLayer()
                text.string = control.label
                text.alignmentMode = .center
                text.contentsScale = UIScreen.main.scale
                let size: CGFloat = control.shape == .pill ? 11 : (control.shape == .circle ? control.rect.height * 0.36 : 16)
                text.fontSize = size
                text.font = UIFont.systemFont(ofSize: size, weight: .bold)
                text.foregroundColor = UIColor.white.withAlphaComponent(0.8).cgColor
                text.frame = CGRect(x: control.rect.minX, y: control.rect.midY - size * 0.62, width: control.rect.width, height: size * 1.3)
                layer.addSublayer(text)
                textLayers.append(text)
            }
        }
        updateHighlights()
    }

    private func updateHighlights() {
        for (control, shape) in zip(controls, shapeLayers) {
            let isDown: Bool
            if control.shape == .dpad {
                isDown = !pressed.intersection([.up, .down, .left, .right]).isEmpty
            } else {
                isDown = !pressed.intersection(control.keys).isEmpty
            }
            shape.fillColor = UIColor.white.withAlphaComponent(isDown ? 0.35 : 0.12).cgColor
        }
    }

    private func keys(at point: CGPoint) -> GBAKeys {
        var keys: GBAKeys = []
        for control in controls {
            switch control.shape {
            case .dpad:
                let r = control.rect.insetBy(dx: -24, dy: -24)
                guard r.contains(point) else {
                    continue
                }
                let dx = point.x - control.rect.midX
                let dy = point.y - control.rect.midY
                let dist = (dx * dx + dy * dy).squareRoot()
                if dist < control.rect.width * 0.12 {
                    continue
                }
                // 8 directions: a key is on when the finger is within ~67 degrees of it
                if dx > 0.38 * dist { keys.insert(.right) }
                if dx < -0.38 * dist { keys.insert(.left) }
                if dy < -0.38 * dist { keys.insert(.up) }
                if dy > 0.38 * dist { keys.insert(.down) }
            default:
                if control.rect.insetBy(dx: -10, dy: -10).contains(point) {
                    keys.formUnion(control.keys)
                }
            }
        }
        return keys
    }

    private func update(with event: UIEvent?) {
        var keys: GBAKeys = []
        for touch in event?.allTouches ?? [] where touch.view === self && touch.phase != .ended && touch.phase != .cancelled {
            keys.formUnion(self.keys(at: touch.location(in: self)))
        }
        guard keys != pressed else {
            return
        }
        if !keys.subtracting(pressed).isEmpty {
            haptics.impactOccurred()
        }
        pressed = keys
        updateHighlights()
        onKeys?(keys)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        update(with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        update(with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        update(with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        update(with: event)
    }
}

struct ControlPad: UIViewRepresentable {
    let part: ControlPadUIView.Part
    let showsShoulders: Bool
    let onKeys: (GBAKeys) -> Void

    func makeUIView(context: Context) -> ControlPadUIView {
        let view = ControlPadUIView()
        view.part = part
        view.showsShoulders = showsShoulders
        view.onKeys = onKeys
        return view
    }

    func updateUIView(_ uiView: ControlPadUIView, context: Context) {
        uiView.part = part
        uiView.showsShoulders = showsShoulders
        uiView.onKeys = onKeys
    }
}

/// Combines the keys of several pads (the two sides in landscape).
final class TouchKeyMerger {
    private var parts: [ControlPadUIView.Part: GBAKeys] = [:]
    private let apply: (GBAKeys) -> Void

    init(apply: @escaping (GBAKeys) -> Void) {
        self.apply = apply
    }

    func set(_ keys: GBAKeys, for part: ControlPadUIView.Part) {
        parts[part] = keys
        apply(parts.values.reduce(GBAKeys()) { $0.union($1) })
    }
}
