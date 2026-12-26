import AppKit
import SwiftUI

/// The command palette's window: a clear panel over the window it was
/// opened from (its child, so the two move and hide together), taking the
/// keyboard and closing as soon as it loses it.
@MainActor
final class PalettePanel: NSPanel {
    let palette: PaletteModel
    /// Called once, when the panel has closed.
    private var onClose: (() -> Void)?

    private static let size = NSSize(width: PaletteView.width, height: 56 + PaletteView.maximumListHeight + 8)

    init(palette: PaletteModel, onClose: @escaping () -> Void) {
        self.palette = palette
        self.onClose = onClose
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        // The glass draws its own edge; a window shadow would follow the
        // list's old height while it changes.
        hasShadow = false
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        title = "Command Palette"
        identifier = NSUserInterfaceItemIdentifier("commandPalette")
        let hosting = NSHostingView(rootView: PaletteView(model: palette))
        hosting.sizingOptions = []
        contentView = hosting
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Shows the panel in the upper part of `parent`, or of the main screen.
    func present(over parent: NSWindow?) {
        let area = parent?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let top = area.maxY - min(max(area.height * 0.14, 60), 140)
        var origin = NSPoint(x: (area.midX - Self.size.width / 2).rounded(), y: (top - Self.size.height).rounded())
        if let screen = (parent?.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX + 8), max(screen.maxX - Self.size.width - 8, screen.minX))
            origin.y = max(origin.y, screen.minY + 8)
        }
        setFrameOrigin(origin)
        parent?.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
    }

    override func close() { close(returningKey: true) }

    /// ⌘W closes the palette, not the pane behind it.
    @objc func closePane(_ sender: Any?) { close() }

    /// `returningKey`: gives the keyboard back to the window underneath,
    /// except when the palette closes because another window took it.
    private func close(returningKey: Bool) {
        guard let onClose else { return }
        self.onClose = nil
        let parent = parent
        parent?.removeChildWindow(self)
        orderOut(nil)
        super.close()
        if returningKey { parent?.makeKey() }
        onClose()
    }

    override func resignKey() {
        super.resignKey()
        close(returningKey: false)
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    /// What a key does in the palette, apart from typing.
    enum KeyCommand: Equatable {
        case move(Int), page(Int), choose, close
    }

    nonisolated static func command(forKey keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> KeyCommand? {
        let modifiers = modifiers.intersection([.command, .control, .option, .shift])
        switch (keyCode, modifiers) {
        case (125, []), (45, .control): return .move(1) // ↓, ⌃N
        case (126, []), (35, .control): return .move(-1) // ↑, ⌃P
        case (121, []): return .page(8) // Page Down
        case (116, []): return .page(-8) // Page Up
        case (36, []), (76, []): return .choose // Return, Enter
        case (53, []): return .close // Escape
        default: return nil
        }
    }

    /// The field has the focus, so its keys are taken here first, except
    /// while an input method is composing, which uses the same ones.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true,
           let command = Self.command(forKey: event.keyCode, modifiers: event.modifierFlags) {
            switch command {
            case .move(let offset): palette.moveSelection(by: offset)
            case .page(let offset): palette.pageSelection(by: offset)
            case .choose: palette.chooseSelected()
            case .close: close()
            }
            return
        }
        super.sendEvent(event)
    }
}
