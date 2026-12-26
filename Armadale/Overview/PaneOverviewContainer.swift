import AppKit
import ArmadaleCore
import SwiftUI

/// Holds the Pane Overview in place of a window's tab bar and panes, and
/// works it from the keyboard. Not the hosting view itself: a hosting view disables
/// every menu item whose action it does not know.
@MainActor
final class PaneOverviewContainer: NSView, NSMenuItemValidation {
    let overview: PaneOverviewModel
    var reveal: (SessionID) -> Void = { _ in }
    var close: () -> Void = {}
    private var columns = 1
    /// On its way out: the panes under it are already the ones in use.
    var isLeaving = false

    init(overview: PaneOverviewModel) {
        self.overview = overview
        super.init(frame: .zero)
        overview.isOnScreen = { [weak self] in self?.window?.occlusionState.contains(.visible) ?? false }
        let hosting = NSHostingView(rootView: PaneOverviewView(
            model: overview,
            reveal: { [weak self] in self?.reveal($0) },
            close: { [weak self] in self?.close() },
            columnsChanged: { [weak self] in self?.columns = $0 }))
        hosting.sizingOptions = []
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool { !isLeaving }

    /// Until it can be seen it keeps clicks from the panes, but takes none
    /// for a card.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isLeaving, let hit = super.hitTest(point) else { return nil }
        return alphaValue == 0 ? self : hit
    }

    /// Where `session`'s thumbnail is in `view`, if it is in sight.
    func thumbnail(of session: SessionID, in view: NSView) -> (frame: CGRect, picture: PaneOverviewModel.Picture)? {
        guard let hosting = subviews.first, let room = overview.cardFrames[session], let picture = overview.pictures[session]
        else { return nil }
        let size = CGSize(width: picture.image.width, height: picture.image.height)
        var frame = PaneOverviewLayout.thumbnail(of: size, in: room)
        guard frame.intersects(CGRect(origin: .zero, size: bounds.size)) else { return nil }
        if !hosting.isFlipped { frame.origin.y = hosting.bounds.height - frame.maxY }
        return (view.convert(frame, from: hosting), picture)
    }

    /// ⌘W closes the overview, not the pane behind it.
    @objc func closePane(_ sender: Any?) { close() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // The window controller names the item again once the panes are back.
        if menuItem.action == #selector(closePane(_:)) { menuItem.title = "Close Pane Overview" }
        return true
    }

    /// Nothing behind the overview gets a click that no card took.
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}

    enum KeyCommand: Equatable {
        case move(Direction), choose, close
    }

    nonisolated static func command(forKey keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> KeyCommand? {
        guard modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return nil }
        return switch keyCode {
        case 123: .move(.left)
        case 124: .move(.right)
        case 125: .move(.down)
        case 126: .move(.up)
        case 36, 76: .choose // Return, Enter
        case 53: .close // Escape
        default: nil
        }
    }

    override func keyDown(with event: NSEvent) {
        // Any other key is ignored, silently: the terminal it was meant for
        // is not on view.
        guard let command = Self.command(forKey: event.keyCode, modifiers: event.modifierFlags) else { return }
        perform(command)
    }

    func perform(_ command: KeyCommand) {
        overview.repairSelection()
        let sections = overview.sections
        let ids = sections.flatMap { $0.entries.map(\.id) }
        let index = overview.selection.flatMap { ids.firstIndex(of: $0) }
        switch command {
        case .move(let direction):
            guard !ids.isEmpty else { return }
            overview.selectByKeyboard(ids[index.map {
                PaneOverviewLayout.moved(
                    from: $0, direction, counts: sections.map(\.entries.count), columns: columns)
            } ?? 0])
        case .choose:
            if let index { reveal(ids[index]) }
        case .close:
            close()
        }
    }
}
