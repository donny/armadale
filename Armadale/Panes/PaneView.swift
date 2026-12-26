import AppKit
import ArmadaleCore
import ArmadaleSessions
import SwiftUI
import TerminalSurface

/// One pane, drawn as a card (DESIGN §8, "Pane cards"): a header on top
/// (``PaneHeaderHostingView``: status glyph, title, working directory and
/// the "…" button), the session's terminal view below it, and the *Session
/// Ended* placeholder over the terminal once the session is over.
/// ``paneMenu()`` is its context menu (``PaneMenu``), opened from the
/// header only.
///
/// A `PaneView` is made around its ``SessionController`` when the pane is
/// first shown (the controller may have been attached long before, at the
/// session's saved size) and belongs to it for the session's whole life
/// (the registry keeps both); it is only ever reparented, so a container
/// can host any number of them and move them around without losing
/// terminal state.
///
/// It never changes the terminal's grid by itself: it starts at the size
/// that holds the terminal view as it is, so a session attached at its
/// saved size gets no resize until the pane is laid out, and none then if
/// the laid-out grid is the same (DESIGN §8).
@MainActor
final class PaneView: NSView {
    let controller: SessionController
    /// Where the terminal's appearance comes from.
    let settings: AppSettings
    /// The pane's own theme, which overrides the Settings choice
    /// (DESIGN §8, "Pane context menu").
    let theme: PaneThemeBinding
    /// The renderer of the surface shown (``SurfaceFactory/id``).
    private(set) var rendererID: String
    /// The renderer the surface is replaced by at the next attach, if any.
    private(set) var pendingRendererID: String?
    /// Asked to close this pane (the placeholder's Close Pane button).
    var onClosePane: (() -> Void)?
    /// The placeholder's Retry button on an unavailable session.
    var onRetryPersistence: (() -> Void)?
    /// The name shown in the placeholder.
    var titleProvider: () -> String = { "Shell" }

    /// How the pane shows focus: every card has a hairline border; with
    /// several panes on screen the focused one gets the accent border
    /// instead (``PaneCardStyle/border(for:foreground:)``). The others keep
    /// their terminal's own background.
    enum FocusStyle: Equatable {
        case alone, focused, unfocused
    }

    var focusStyle: FocusStyle = .alone {
        didSet {
            guard focusStyle != oldValue else { return }
            updateFocusOverlay()
            updateHeader()
            // Return presses the placeholder's button only in the focused pane.
            if placeholder != nil, let lastPlaceholderState { update(lastPlaceholderState) }
        }
    }
    private var lastPlaceholderState: PlaceholderState?

    private var placeholder: NSHostingView<SessionPlaceholderView>?
    /// The placeholder's primary button (Respawn, Reconnect, Retry), which
    /// Return presses while the pane has keyboard focus; `nil` without a
    /// placeholder or when it has no such button.
    private var primaryAction: (() -> Void)?
    /// Draws the card's border (``PaneCardStyle/border(for:foreground:)``); never takes the mouse.
    let focusOverlay = PassThroughView()
    /// The card's header row.
    let header = PaneHeaderHostingView.make(model: PaneHeaderModel(status: nil, title: "Shell", directory: nil))
    /// What the header shows, from the model (set by the registry); kept
    /// current while the pane lives.
    var headerSource: (@MainActor @Sendable () -> PaneHeaderModel)? {
        didSet { observeHeader() }
    }
    /// The header's content as last read from ``headerSource``, before the
    /// theme's foreground is added.
    private var headerContent = PaneHeaderModel(status: nil, title: "Shell", directory: nil)
    private var stateObservation: Task<Void, Never>?
    private var appearanceObservation: Task<Void, Never>?
    private var headerObservation: Task<Void, Never>?
    /// The appearance last applied to the surface, and to which surface.
    /// The identifier is an address, which a later surface could reuse
    /// once the old one is freed, so every path that swaps the surface
    /// (``surfaceWasReplaced(_:)``) clears the record first.
    private var appliedAppearance: (surface: ObjectIdentifier, appearance: TerminalAppearance)?
    /// The theme the pane shows instead of its own while it is highlighted
    /// in the pane menu; the terminal itself never gets it.
    private(set) var previewedTheme: TerminalTheme?
    /// The terminal in ``previewedTheme``, over the terminal.
    private(set) var terminalPreview: TerminalPreviewView?

    /// `rendererID` is the renderer of the surface the controller holds,
    /// `pendingRendererID` that of a replacement it will install at its
    /// next connect, if any.
    init(
        controller: SessionController, settings: AppSettings, rendererID: String, pendingRendererID: String? = nil,
        theme: PaneThemeBinding = .detached
    ) {
        self.controller = controller
        self.settings = settings
        self.theme = theme
        self.rendererID = rendererID
        self.pendingRendererID = pendingRendererID
        // The card around the terminal view as it is, so placing it inside
        // the padding keeps its size, and so its grid.
        let terminal = controller.surface.view
        let insets = PaneCardStyle.terminalInsets
        super.init(frame: NSRect(
            x: 0, y: 0, width: terminal.frame.width + insets.left + insets.right,
            height: terminal.frame.height + insets.top + insets.bottom))
        wantsLayer = true
        addTerminalView(terminal)
        header.frame = PaneCardStyle.headerFrame(in: bounds)
        header.autoresizingMask = [.width, .minYMargin]
        header.focusPane = { [weak self] in self?.focusTerminal() }
        header.makeMenu = { [weak self] in self?.paneMenu() }
        addSubview(header)
        focusOverlay.frame = bounds
        focusOverlay.autoresizingMask = [.width, .height]
        focusOverlay.wantsLayer = true
        addSubview(focusOverlay)
        observeState()
        observeAppearance()
    }

    /// Below the header, inside the padding (``PaneCardStyle/terminalInsets``).
    var terminalFrame: NSRect {
        PaneCardStyle.terminalFrame(in: bounds)
    }

    /// The whole pane as it is now, header and border included.
    func picture() -> CGImage? {
        guard bounds.width >= 1, bounds.height >= 1, let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        // SwiftTerm draws from a copy of the screen that its frame clock
        // refreshes, which stands still while the pane is hidden. Being
        // given a frame, even the one it has, refreshes the copy at once.
        let terminal = controller.surface.view
        terminal.setFrameSize(terminal.frame.size)
        cacheDisplay(in: bounds, to: bitmap)
        return bitmap.cgImage
    }

    /// Puts a terminal view at the bottom of the pane, inside the padding.
    /// Its frame follows the pane's in ``resizeSubviews(withOldSize:)``,
    /// computed rather than autoresized, so a terminal whose grid was set
    /// while the pane was not on screen is never left out of step.
    private func addTerminalView(_ terminal: NSView) {
        terminal.autoresizingMask = []
        terminal.frame = terminalFrame
        addSubview(terminal, positioned: .below, relativeTo: subviews.first)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        placeTerminal()
    }

    /// AppKit calls ``resizeSubviews(withOldSize:)`` only when the pane's
    /// size changes; a terminal whose grid was changed from outside inside
    /// an unchanged card is put back when the pane is laid out or enters a
    /// window, so a mismatch never lasts.
    override func layout() {
        super.layout()
        placeTerminal()
    }

    /// The terminal at ``terminalFrame``, the only grid it may have.
    private func placeTerminal() {
        let terminal = controller.surface.view
        if terminal.superview === self, terminal.frame != terminalFrame { terminal.frame = terminalFrame }
        terminalPreview?.frame = terminalFrame
    }

    /// The renderer changed: the surface is replaced by one from `rendererID`
    /// the next time the session attaches (``SessionController/replaceSurfaceOnNextAttach(_:)``),
    /// never under a live terminal. Choosing the current renderer again
    /// cancels a pending replacement.
    func useRenderer(_ factory: SurfaceFactory) {
        guard factory.id != rendererID else {
            pendingRendererID = nil
            controller.replaceSurfaceOnNextAttach(nil)
            return
        }
        pendingRendererID = factory.id
        let settings = settings
        let theme = theme
        controller.replaceSurfaceOnNextAttach {
            // The pane applies its own appearance once the surface is in.
            factory.makeSurface(appearance: settings.terminalAppearance(
                for: NSApp.effectiveAppearance, paneThemeID: theme.current()))
        }
    }

    /// The controller replaced its surface: show the new one where the old
    /// one was, keeping keyboard focus.
    func surfaceWasReplaced(_ old: any TerminalSurface) {
        let hadFocus = window.map { $0.firstResponder === old.view || $0.firstResponder === self } ?? false
        old.view.removeFromSuperview()
        addTerminalView(controller.surface.view)
        if let pendingRendererID {
            rendererID = pendingRendererID
            self.pendingRendererID = nil
        }
        appliedAppearance = nil
        // A preview is of the old terminal.
        terminalPreview?.removeFromSuperview()
        (terminalPreview, previewedTheme) = (nil, nil)
        applyAppearance()
        if hadFocus { focusTerminal() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        stateObservation?.cancel()
        appearanceObservation?.cancel()
        headerObservation?.cancel()
    }

    /// Gives the pane keyboard focus: the terminal, or the pane itself
    /// while a placeholder is shown (the session's terminal is dead then,
    /// and would swallow Return; see ``keyDown(with:)``).
    func focusTerminal() {
        guard let window else { return }
        let target: NSView = placeholder != nil ? self : controller.surface.view
        guard window.firstResponder !== target else { return }
        window.makeFirstResponder(target)
    }

    /// Only while a placeholder is shown: the pane then holds keyboard
    /// focus instead of its terminal.
    override var acceptsFirstResponder: Bool { placeholder != nil }

    /// While a placeholder is shown (the pane is first responder), Return
    /// or keypad Enter presses its primary button, unless another pane of
    /// a split is the focused one (DESIGN §4, "Ended"). Every other key is
    /// ignored: nothing runs in the pane to receive it. Key equivalents
    /// (menu shortcuts) never get here.
    override func keyDown(with event: NSEvent) {
        guard placeholder != nil else { return super.keyDown(with: event) }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        guard Self.isReturn(event.keyCode), modifiers.isEmpty, !event.isARepeat,
              focusStyle != .unfocused, let primaryAction
        else { return }
        primaryAction()
    }

    /// Return (36) or keypad Enter (76).
    private static func isReturn(_ keyCode: UInt16) -> Bool {
        keyCode == 36 || keyCode == 76
    }

    /// Whether the terminal (or anything inside this pane) is first responder.
    var containsFirstResponder: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    /// A click on the padding around the terminal focuses it too (a click
    /// on the header does, through ``PaneHeaderHostingView``).
    override func mouseDown(with event: NSEvent) {
        focusTerminal()
    }

    // MARK: Context menu

    /// The pane's context menu, built fresh each time from the pane's
    /// theme and the theme catalog. Opened only from the header (its "…"
    /// button, or a right-click on it); not an override of `menu(for:)`:
    /// every mouse event over the terminal is the program's (DESIGN §8,
    /// "Pane context menu", "Pane cards").
    func paneMenu() -> NSMenu {
        let theme = theme
        let save = theme.saveAsFavorite
        let record = theme.record
        let controller = controller
        return PaneMenu.make(
            PaneMenu.Inputs(
                themeID: theme.current(), catalog: settings.themes, showsSaveAsFavorite: save != nil,
                recording: record == nil ? nil : .of(controller)),
            actions: PaneMenu.Actions(
                splitRight: { theme.split(.horizontal) },
                splitDown: { theme.split(.vertical) },
                chooseTheme: { theme.choose($0) },
                previewTheme: { [weak self] in self?.previewTheme($0) },
                saveAsFavorite: { save?() },
                record: { record?() },
                stopRecording: { [weak controller] in controller?.stopRecording() }))
    }

    /// The card's corners, background and border for the current theme
    /// and focus style.
    private func updateFocusOverlay() {
        let cardTheme = previewedTheme
            ?? settings.terminalAppearance(for: effectiveAppearance, paneThemeID: theme.current()).theme
        PaneCardStyle.apply(to: self, overlay: focusOverlay, style: focusStyle, theme: cardTheme)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            placeTerminal()
            applyAppearance()
        }
    }

    private func applyAppearance() {
        if let previewedTheme { return showCard(in: previewedTheme) }
        let paneThemeID = theme.current()
        matchAppearance(toPaneTheme: settings.paneTheme(paneThemeID))
        let appearance = settings.terminalAppearance(for: effectiveAppearance, paneThemeID: paneThemeID)
        // Entering a window (a split, a tab switch, a zoom) applies the same
        // appearance again: the surface is left alone then, so nothing the
        // program set (its palette, its modes) is touched.
        let surface = controller.surface
        if appliedAppearance?.surface != ObjectIdentifier(surface) || appliedAppearance?.appearance != appearance {
            surface.apply(appearance)
            appliedAppearance = (ObjectIdentifier(surface), appearance)
        }
        // SwiftTerm soft-resets the terminal when its font or size changes,
        // which shows the cursor again: keep it hidden under a placeholder,
        // after the font is applied.
        if placeholder != nil { surface.setCursorVisible(false) }
        showCard(in: appearance.theme)
    }

    /// The card around the terminal in `theme`.
    private func showCard(in theme: TerminalTheme) {
        PaneCardStyle.apply(to: self, overlay: focusOverlay, style: focusStyle, theme: theme)
        updateHeader(foreground: theme.foreground)
    }

    /// Shows how the pane would look with the theme highlighted in its menu:
    /// a picture of its terminal, taken now, over the live one, and the card
    /// around it. The terminal is not touched (a theme applied to it would
    /// replace a palette its program has set).
    func previewTheme(_ highlight: ThemeHighlight) {
        guard case .theme(let id) = highlight else { return endThemePreview() }
        // Not the pane's own appearance, which its present theme may decide.
        let around = superview?.effectiveAppearance ?? NSApp.effectiveAppearance
        let wanted = settings.terminalAppearance(for: around, paneThemeID: id)
        guard wanted.theme != settings.terminalAppearance(for: around, paneThemeID: theme.current()).theme else {
            return endThemePreview()
        }
        let terminal = controller.surface.view
        let preview = terminalPreview ?? TerminalPreviewView(
            frame: terminalFrame, factory: settings.surfaces.factory(for: rendererID))
        if preview.superview == nil { addSubview(preview, positioned: .above, relativeTo: terminal) }
        terminalPreview = preview
        fill(preview, with: wanted)
        previewedTheme = wanted.theme
        // A placeholder over the terminal follows, as it will if this is chosen.
        matchAppearance(toPaneTheme: settings.paneTheme(id))
        applyAppearance()
    }

    /// Puts the picture into `preview`. While the program is in the middle of
    /// a frame there is none to take, so then a moment later.
    private func fill(_ preview: TerminalPreviewView, with appearance: TerminalAppearance) {
        let capture = controller.surface.screenCapture()
        preview.show(capture, appearance: appearance, scale: window?.backingScaleFactor ?? 2)
        guard capture == nil else { return }
        Task { [weak self, weak preview] in
            try? await Task.sleep(for: .milliseconds(20))
            guard let self, let preview, preview === terminalPreview, previewedTheme == appearance.theme else { return }
            fill(preview, with: appearance)
        }
    }

    private func endThemePreview() {
        guard let previewed = previewedTheme, let preview = terminalPreview else { return }
        previewedTheme = nil
        terminalPreview = nil
        applyAppearance()
        guard appliedAppearance?.appearance.theme == previewed else { return preview.removeFromSuperview() }
        // Chosen: the terminal redraws in it on its next frame. Until then
        // the picture of the same thing hides the old colours.
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            preview.removeFromSuperview()
        }
    }

    /// Shows ``headerContent`` in the theme's foreground.
    private func updateHeader(foreground: TerminalColor? = nil) {
        var model = headerContent
        model.foreground = foreground ?? header.model.foreground
        model.isFocused = focusStyle != .unfocused
        header.model = model
    }

    /// Follows the header's content (title, directory, status, attention)
    /// in the model.
    private func observeHeader() {
        headerObservation?.cancel()
        guard let source = headerSource else { return }
        headerContent = source()
        updateHeader()
        headerObservation = Task { [weak self] in
            for await content in Observations({ source() }) {
                guard let self else { return }
                self.headerContent = content
                self.updateHeader()
            }
        }
    }

    private func observeState() {
        let controller = controller
        stateObservation = Task { [weak self] in
            let changes = Observations {
                PlaceholderState(state: controller.state, failure: controller.failure, isReconnecting: controller.isReconnecting)
            }
            for await change in changes {
                self?.update(change)
            }
        }
    }

    /// Every appearance setting (font, size from ⌘= / ⌘- / ⌘0, theme,
    /// cursor) and the pane's own theme apply at once to every pane, shown
    /// or not.
    private func observeAppearance() {
        let settings = settings
        let theme = theme
        appearanceObservation = Task { [weak self] in
            var last: PaneAppearanceChange?
            for await change in Observations({
                PaneAppearanceChange(settings: settings.appearanceChange, paneThemeID: theme.current())
            }) {
                guard let self else { return }
                if last != nil, last != change { self.applyAppearance() }
                last = change
            }
        }
    }

    private struct PlaceholderState: Equatable, Sendable {
        var state: SessionState
        var failure: String?
        var isReconnecting: Bool
    }

    private func update(_ change: PlaceholderState) {
        lastPlaceholderState = change
        let failure = change.failure
        let kind: SessionPlaceholderView.Kind
        var exitStatus: ProgramExit?
        switch change.state {
        case .ended(let code):
            kind = .ended
            exitStatus = code
        case .disconnected: kind = change.isReconnecting ? .reconnecting : .disconnected
        case .unavailable(let reason): kind = reason == SessionRegistry.hostRemovedReason ? .hostRemoved : .unavailable
        case .detached, .attaching, .attached:
            guard let shown = placeholder else { return }
            shown.removeFromSuperview()
            placeholder = nil
            primaryAction = nil
            // The terminal is live again: its cursor shows (hidden under the
            // placeholder, below) and keyboard focus goes back to it.
            controller.surface.setCursorVisible(true)
            if let window, window.firstResponder === self { window.makeFirstResponder(controller.surface.view) }
            return
        }
        let primary: () -> Void = { [weak self] in
            guard let self else { return }
            switch kind {
            case .ended: Task { await self.controller.respawn() }
            case .disconnected, .reconnecting: Task { await self.controller.reconnect() }
            case .unavailable, .hostRemoved: self.onRetryPersistence?()
            }
            self.focusTerminal()
        }
        // Return reaches `keyDown` (the pane holds keyboard focus while the
        // placeholder is shown). The button keeps its default-action
        // shortcut for its look; a key equivalent that is handled never
        // reaches `keyDown`, so the action runs once either way.
        primaryAction = kind == .hostRemoved ? nil : primary
        let view = SessionPlaceholderView(
            kind: kind,
            title: titleProvider(),
            failure: failure,
            exitStatus: exitStatus,
            isDefaultActionEnabled: focusStyle != .unfocused,
            program: controller.session.launch.program,
            primary: primary,
            closePane: { [weak self] in self?.onClosePane?() },
            focusPane: { [weak self] in self?.focusTerminal() })
        // The dead terminal's idle cursor would show as a hollow box beside
        // the placeholder's card (DESIGN §4, "Ended").
        controller.surface.setCursorVisible(false)
        if let placeholder {
            placeholder.rootView = view
        } else {
            let hosting = NSHostingView(rootView: view)
            // Under the header, which keeps its title and glyph (DESIGN §8,
            // "Pane cards").
            hosting.frame = PaneCardStyle.contentFrame(in: bounds)
            hosting.autoresizingMask = [.width, .height]
            addSubview(hosting, positioned: .below, relativeTo: header)
            placeholder = hosting
            // The dead terminal had keyboard focus: the pane takes it, so
            // Return reaches ``keyDown(with:)``.
            if let window, window.firstResponder === controller.surface.view { window.makeFirstResponder(self) }
        }
    }
}

extension NSView {
    /// A pane with its own theme draws its controls (the *Session Ended*
    /// placeholder, the New Session chooser) in the system appearance that
    /// suits the theme's background, dark or light, so a light theme in dark
    /// mode does not get a dark card with faded text; without one the pane
    /// follows the window (DESIGN §8, "Pane context menu"). Only set when it
    /// changes: setting it re-applies the pane's appearance.
    func matchAppearance(toPaneTheme theme: TerminalTheme?) {
        let wanted = theme.flatMap { NSAppearance(named: $0.background.luminance < 0.4 ? .darkAqua : .aqua) }
        if appearance?.name != wanted?.name { appearance = wanted }
    }
}

/// What a pane's appearance is made from: the app's settings and the
/// pane's own theme. Re-applied when it changes.
struct PaneAppearanceChange: Hashable, Sendable {
    var settings: AppSettings.AppearanceChange
    var paneThemeID: String?
}

/// A view that draws but never takes mouse events, so clicks reach the
/// terminal below it.
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
