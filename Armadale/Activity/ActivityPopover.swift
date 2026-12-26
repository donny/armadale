import AppKit
import ArmadaleCore
import SwiftUI

/// Shows the Activity list in a popover under its toolbar button and works
/// it from the keyboard.
@MainActor
final class ActivityPopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let list: ActivityHostingView

    init(model: AppModel, registry: SessionRegistry) {
        list = ActivityHostingView(model: model, registry: registry)
        super.init()
        let controller = ActivityViewController(list: list)
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
        list.reveal = { [weak self, weak registry] session in
            self?.close()
            registry?.attention?.reveal(session)
        }
        list.close = { [weak self] in self?.close() }
        list.resize = { [weak self] size in
            guard let self, size.height > 0, self.popover.contentSize != size else { return }
            self.popover.contentSize = size
        }
    }

    var isShown: Bool { popover.isShown }

    /// Under `item`, or at the top right of `window`'s content while the
    /// toolbar is hidden.
    func show(under item: NSToolbarItem?, in window: NSWindow) {
        list.selection.begin()
        popover.contentSize = list.fittingSize
        if let item, window.toolbar?.isVisible == true {
            popover.show(relativeTo: item)
        } else if let content = window.contentView {
            let edge = NSRect(x: content.bounds.maxX - 40, y: content.isFlipped ? 0 : content.bounds.maxY - 1, width: 1, height: 1)
            popover.show(relativeTo: edge, of: content, preferredEdge: content.isFlipped ? .maxY : .minY)
        }
        list.window?.makeKey()
        list.window?.makeFirstResponder(list)
    }

    func close() {
        popover.performClose(nil)
    }
}

/// Takes ⌘W, which closes the list and not the pane behind it. Not the
/// view's work: a hosting view disables every menu item whose action it
/// does not know.
@MainActor
final class ActivityViewController: NSViewController {
    private let list: ActivityHostingView

    init(list: ActivityHostingView) {
        self.list = list
        super.init(nibName: nil, bundle: nil)
        view = list
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc func closePane(_ sender: Any?) { list.close() }
}

/// Takes the arrow keys, Return and Escape for the list.
@MainActor
final class ActivityHostingView: NSHostingView<ActivityView> {
    let selection: ActivitySelection
    var reveal: (SessionID) -> Void = { _ in }
    var close: () -> Void = {}
    var resize: (CGSize) -> Void = { _ in }
    private let model: AppModel
    private let registry: SessionRegistry

    init(model: AppModel, registry: SessionRegistry) {
        self.model = model
        self.registry = registry
        let selection = ActivitySelection()
        self.selection = selection
        super.init(rootView: ActivityView(model: model, registry: registry, selection: selection))
        rootView = ActivityView(
            model: model, registry: registry, selection: selection, reveal: { [weak self] in self?.reveal($0) },
            resize: { [weak self] in self?.resize($0) })
        sizingOptions = [.intrinsicContentSize]
    }

    @available(*, unavailable)
    required init(rootView: ActivityView) { fatalError("init(rootView:) is not supported") }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }

    private var ids: [SessionID] {
        ActivityList.sections(model: model, registry: registry).flatMap { $0.entries.map(\.id) }
    }

    override func keyDown(with event: NSEvent) {
        switch PalettePanel.command(forKey: event.keyCode, modifiers: event.modifierFlags) {
        case .move(let offset)?, .page(let offset)?:
            selection.session = ActivityList.moved(from: selection.session, by: offset, in: ids)
        case .choose?:
            // Return at once goes to what is first: whatever needs attention.
            let ids = ids
            if let session = selection.session.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first { reveal(session) }
        case .close?:
            close()
        case nil:
            super.keyDown(with: event)
        }
    }
}
