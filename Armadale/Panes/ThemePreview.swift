import AppKit
import TerminalSurface

/// What the Theme submenu's highlighted item would give the pane.
enum ThemeHighlight: Equatable {
    /// No theme is highlighted: the pane shows its own again.
    case none
    /// A theme's ID, or `nil` for Default.
    case theme(String?)
}

/// The Theme submenu, which reports what is highlighted so that the pane can
/// show it (DESIGN §8, "Pane context menu", *Preview*).
@MainActor
final class ThemeMenu: NSMenu, NSMenuDelegate {
    private let onHighlight: @MainActor (ThemeHighlight) -> Void
    /// Reports `.none` a moment late: the pointer crossing a separator must
    /// not flash the pane's own theme, and a chosen item's action runs only
    /// after the menu has closed.
    private var pendingEnd: Task<Void, Never>?

    static let endDelay: Duration = .milliseconds(60)

    init(title: String, onHighlight: @escaping @MainActor (ThemeHighlight) -> Void) {
        self.onHighlight = onHighlight
        super.init(title: title)
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard let item, !item.isSeparatorItem else { return end() }
        pendingEnd?.cancel()
        pendingEnd = nil
        onHighlight(.theme(item.representedObject as? String))
    }

    func menuDidClose(_ menu: NSMenu) {
        end()
    }

    private func end() {
        pendingEnd?.cancel()
        // Holds what it reports to, not the menu, which may be gone by then.
        pendingEnd = Task { [onHighlight] in
            try? await Task.sleep(for: Self.endDelay)
            if !Task.isCancelled { onHighlight(.none) }
        }
    }
}

/// A picture of a pane's terminal in another theme, laid over the terminal
/// itself. It never takes the mouse.
@MainActor
final class TerminalPreviewView: NSView {
    private let picture = CALayer()
    private let renderer: ScreenImageRenderer

    init(frame: NSRect, factory: SurfaceFactory) {
        renderer = ScreenImageRenderer(factory: factory)
        super.init(frame: frame)
        wantsLayer = true
        picture.contentsGravity = .resize
        layer?.masksToBounds = true
        layer?.addSublayer(picture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows `capture` with `appearance`, its grid at the top left as the
    /// terminal's is. Without a capture only the background shows.
    func show(_ capture: ScreenCapture?, appearance: TerminalAppearance, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer?.backgroundColor = PaneCardStyle.nsColor(appearance.theme.background).cgColor
        guard let capture,
              let image = renderer.image(of: capture, appearance: appearance, pixelsPerPoint: scale)
        else { return picture.contents = nil }
        let size = renderer.size(of: capture, appearance: appearance)
        picture.contentsScale = scale
        picture.contents = image
        picture.frame = NSRect(x: 0, y: bounds.height - size.height, width: size.width, height: size.height)
    }

    /// The picture shown. For tests.
    var hasPicture: Bool { picture.contents != nil }
}
