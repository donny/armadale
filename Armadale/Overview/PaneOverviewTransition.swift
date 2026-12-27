import AppKit
import ArmadaleCore

/// Where a pane's picture is while the panes and the Pane Overview change
/// places: the card seen, and the whole pane's picture inside it. All in
/// coordinates with the origin at the bottom left.
struct PaneFlight: Equatable {
    /// The card, which cuts off what lies outside it.
    var card: CGRect
    /// The picture of the whole pane, relative to `card`.
    var content: CGRect
    var cornerRadius: CGFloat

    /// The pane in its place in the window.
    static func pane(_ frame: CGRect) -> PaneFlight {
        PaneFlight(card: frame, content: CGRect(origin: .zero, size: frame.size), cornerRadius: PaneCardStyle.cornerRadius)
    }

    /// The pane as its thumbnail: scaled so that its terminal lies exactly
    /// on the overview's picture of it, with the header cut off.
    /// `terminal` is the terminal's frame in a pane of `paneSize`;
    /// `pictureWidth` is the width the terminal's text has there.
    static func thumbnail(
        _ card: CGRect, paneSize: CGSize, terminal: CGRect, pictureWidth: CGFloat
    ) -> PaneFlight {
        let padding = PaneOverviewLayout.picturePadding
        let scale = max(card.width - 2 * padding, 1) / max(pictureWidth, 1)
        let size = CGSize(width: paneSize.width * scale, height: paneSize.height * scale)
        let top = card.height - padding + (paneSize.height - terminal.maxY) * scale
        return PaneFlight(
            card: card,
            content: CGRect(x: padding - terminal.minX * scale, y: top - size.height, width: size.width, height: size.height),
            cornerRadius: PaneOverviewLayout.cornerRadius)
    }
}

/// The pictures of panes that move between their places in the window and
/// their cards in the Pane Overview. It lies over both, takes no events and
/// is gone when they have arrived.
@MainActor
final class PaneOverviewTransition: NSView {
    struct Flyer {
        var session: SessionID
        var image: CGImage
        var background: CGColor
        var from: PaneFlight
        var to: PaneFlight
    }

    /// How far an animation is, for one that takes over from it.
    struct Progress {
        var flights: [SessionID: PaneFlight] = [:]
        /// How much of the overview shows.
        var overview: CGFloat
    }

    private var layers: [SessionID: (card: CALayer, content: CALayer)] = [:]
    /// Where every flyer started.
    private(set) var origins: [SessionID: PaneFlight] = [:]

    /// Where every flyer is at this moment.
    var flights: [SessionID: PaneFlight] {
        layers.reduce(into: origins) { flights, layer in
            // Not drawn yet: it is where it starts, though its layers have
            // the values of the end.
            guard let card = layer.value.card.presentation(), let content = layer.value.content.presentation() else { return }
            flights[layer.key] = PaneFlight(card: card.frame, content: content.frame, cornerRadius: card.cornerRadius)
        }
    }

    static let duration: CFTimeInterval = 0.32
    /// How long the pictures take to give way to the cards they landed on.
    static let settling: CFTimeInterval = 0.12
    private static let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
    private static let key = "armadale.overview"

    /// Whether the change is animated in `window`: not with Reduce Motion,
    /// and not where nobody sees it.
    static func isAnimated(in window: NSWindow?) -> Bool {
        guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return false }
        return !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityHidden(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Starts every flyer; the animations end with the transaction this is
    /// called in.
    func fly(_ flyers: [Flyer]) {
        for flyer in flyers {
            let card = CALayer()
            let content = CALayer()
            card.anchorPoint = .zero
            content.anchorPoint = .zero
            card.masksToBounds = true
            card.cornerCurve = .continuous
            card.backgroundColor = flyer.background
            content.contents = flyer.image
            content.contentsGravity = .resize
            content.minificationFilter = .trilinear
            card.addSublayer(content)
            Self.place(content, from: flyer.from.content, to: flyer.to.content)
            Self.place(card, from: flyer.from.card, to: flyer.to.card)
            card.cornerRadius = flyer.to.cornerRadius
            Self.animate(card, "cornerRadius", from: flyer.from.cornerRadius, to: flyer.to.cornerRadius)
            layer?.addSublayer(card)
            layers[flyer.session] = (card, content)
            origins[flyer.session] = flyer.from
        }
    }

    private static func place(_ layer: CALayer, from: CGRect, to: CGRect) {
        layer.frame = to
        animate(layer, "position", from: from.origin, to: to.origin)
        animate(layer, "bounds.size", from: from.size, to: to.size)
    }

    private static func animate(
        _ layer: CALayer, _ path: String, from: Any, to: Any, duration: CFTimeInterval = PaneOverviewTransition.duration
    ) {
        let animation = CABasicAnimation(keyPath: path)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        layer.add(animation, forKey: "\(key).\(path)")
    }

    /// Fades a view; its `alphaValue` is the final one from the start.
    static func fade(_ view: NSView?, from: CGFloat, to: CGFloat, duration: CFTimeInterval = PaneOverviewTransition.duration) {
        guard let view else { return }
        view.alphaValue = to
        if let layer = view.layer { animate(layer, "opacity", from: from, to: to, duration: duration) }
    }

    static func endFade(_ view: NSView?) {
        view?.layer?.removeAnimation(forKey: "\(key).opacity")
        view?.alphaValue = 1
    }
}
