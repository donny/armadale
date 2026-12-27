import AppKit
import ArmadaleCore
import ArmadaleSessions
import SwiftUI

/// The content side of a workspace window (DESIGN §8): the tab bar of the
/// selected tab group and, below it, the selected tab's split tree.
///
/// It follows the model: whenever the selected tab, its layout, zoom or
/// focus change, the ``SplitTreeView`` is updated (reparenting the
/// registry's pane views, never recreating them), the visible sessions are
/// started, and keyboard focus is put on the focused pane. In the other
/// direction, clicking into a pane focuses it in the model, and divider
/// drags are written back to the model after a short pause.
@MainActor
final class ContentViewController: NSViewController {
    private let model: AppModel
    private let workspaceID: WorkspaceID
    private let registry: SessionRegistry
    private let actions: WorkspaceActions
    private let paneContainer = PaneContainerView()
    private var tabBar: TabBarHostingView?
    private var separator: NSView?
    private var shown: Display?
    /// The pane views on screen, by pane.
    private var visiblePanes: [PaneID: PaneView] = [:]
    /// The empty panes on screen, each showing the New Session chooser.
    /// Made when an empty pane is first shown, dropped once it has a session
    /// or is no longer shown.
    private var emptyPanes: [PaneID: EmptyPaneView] = [:]
    private var displayTask: Task<Void, Never>?
    /// Divider drags not yet written to the model.
    private var pendingRatios: (tab: TabID, layout: PaneLayout)?
    private var ratioTask: Task<Void, Never>?

    /// How long divider drags wait before they are written to the model.
    private static let ratioDebounce: Duration = .milliseconds(400)

    /// What the pane area shows.
    private struct Display: Equatable {
        var tabID: TabID
        /// The layout on screen: the tab's, or only the zoomed pane.
        var layout: PaneLayout
        var focusedPaneID: PaneID
        var sessions: [PaneID: SessionID]
    }

    init(model: AppModel, workspaceID: WorkspaceID, registry: SessionRegistry, actions: WorkspaceActions) {
        self.model = model
        self.workspaceID = workspaceID
        self.registry = registry
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Set once the window has closed: nothing is shown or observed any more.
    private var isStopped = false

    isolated deinit {
        displayTask?.cancel()
        ratioTask?.cancel()
        #if DEBUG
        NSLog("Armadale: ContentViewController deinit (%@)", workspaceID.raw)
        #endif
    }

    /// The window is closing: writes pending divider positions, stops
    /// following the model, and lets go of the pane views (the registry
    /// keeps them for when the workspace is shown again). A controller that
    /// outlives its window can therefore never move panes back into it.
    func stop() {
        guard !isStopped else { return }
        commitRatios()
        isStopped = true
        displayTask?.cancel()
        displayTask = nil
        settle()
        overview?.overview.stop()
        overview?.removeFromSuperview()
        overview = nil
        shown = nil
        visiblePanes = [:]
        emptyPanes = [:]
        paneContainer.splitTree.update(layout: nil) { _ in NSView() }
    }

    override func loadView() {
        let container = NSView()
        let frames = TabFrameStore()
        let tabBar = TabBarHostingView(rootView: TabBarView(
            model: model, registry: registry, workspaceID: workspaceID, actions: actions, frames: frames))
        tabBar.frames = frames
        tabBar.onMiddleClick = { [weak self] tab in self?.actions.closeTab(tab) }
        tabBar.onMouseDown = { [weak self] in self?.actions.rename.commit() }
        tabBar.sizingOptions = []
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        self.tabBar = tabBar

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        self.separator = separator

        paneContainer.translatesAutoresizingMaskIntoConstraints = false
        paneContainer.onNewTab = { [weak self] in self?.actions.newTab() }
        paneContainer.splitTree.onRatiosChanged = { [weak self] layout in self?.dividersMoved(layout) }

        container.addSubview(tabBar)
        container.addSubview(separator)
        container.addSubview(paneContainer)
        // The content view extends under the transparent title bar and the
        // floating sidebar; keep the tab bar and terminals inside the safe area.
        let safeArea = container.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: safeArea.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: TabBarView.height),
            separator.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            paneContainer.topAnchor.constraint(equalTo: separator.bottomAnchor),
            paneContainer.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            paneContainer.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            paneContainer.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor),
        ])
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let model = model
        let workspaceID = workspaceID
        displayTask = Task { [weak self] in
            let displays = Observations { Self.display(of: model, workspaceID) }
            for await display in displays {
                guard let self else { return }
                self.show(display)
            }
        }
    }

    private static func display(of model: AppModel, _ workspaceID: WorkspaceID) -> Display? {
        guard let tab = model.selectedTab(in: workspaceID) else { return nil }
        return Display(
            tabID: tab.id,
            layout: tab.zoomedPaneID.map(PaneLayout.pane) ?? tab.layout,
            focusedPaneID: tab.focusedPaneID,
            sessions: Dictionary(
                tab.panes.compactMap { pane in pane.sessionID.map { (pane.id, $0) } },
                uniquingKeysWith: { first, _ in first }))
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusFocusedPane()
    }

    /// The pane view of the focused pane, if it is on screen. `nil` for an
    /// empty pane (no session yet), which shows the New Session chooser.
    var focusedPaneView: PaneView? {
        shown.flatMap { visiblePanes[$0.focusedPaneID] }
    }

    /// The chooser view of the focused pane, if it is an empty pane on
    /// screen.
    var focusedEmptyPane: EmptyPaneView? {
        shown.flatMap { emptyPanes[$0.focusedPaneID] }
    }

    /// Gives the focused pane keyboard focus: its terminal (or the pane,
    /// while a placeholder is up), or an empty pane's chooser. The Pane
    /// Overview keeps the keyboard while it is open.
    func focusFocusedPane() {
        if let overview {
            view.window?.makeFirstResponder(overview)
        } else if let pane = focusedPaneView {
            pane.focusTerminal()
        } else {
            focusedEmptyPane?.focusPane()
        }
    }

    /// A pane whose terminal takes keyboard focus once it is shown (a
    /// session just started from the New Session dialog).
    private var pendingFocus: PaneID?

    /// Gives `pane`'s terminal keyboard focus now if it is shown, else as
    /// soon as it is.
    func focusWhenShown(_ pane: PaneID) {
        closeOverview()
        if let view = visiblePanes[pane] {
            pendingFocus = nil
            view.focusTerminal()
        } else {
            pendingFocus = pane
        }
    }

    // MARK: Pane Overview (DESIGN §8)

    /// The Pane Overview, while it is open. The tab bar and the panes are
    /// hidden meanwhile, so they get no clicks and VoiceOver skips them;
    /// while they fade they are under it, which keeps the clicks from them.
    private(set) var overview: PaneOverviewContainer?
    /// The change between the panes and the overview while it is animated.
    /// ``overview``, the keyboard and the model are at its end from the
    /// start; ``settle()`` brings the views there too.
    private var transition: Transition?
    /// Replaced in tests, whose windows are not on screen.
    var isOverviewAnimated: @MainActor (NSWindow?) -> Bool = PaneOverviewTransition.isAnimated(in:)

    private struct Transition {
        var view: PaneOverviewTransition
        /// The overview that is leaving.
        var leaving: PaneOverviewContainer?
        /// The panes in flight, invisible in their places.
        var panes: [PaneView] = []
        /// Waits for the overview's first layout.
        var opening: Task<Void, Never>?
        /// The pane area it was started for.
        var area: CGRect
    }

    func openOverview() {
        guard overview == nil, !isStopped, let tabBar else { return }
        if turnBack() { return }
        let container = PaneOverviewContainer(
            overview: PaneOverviewModel(model: model, registry: registry, workspaceID: workspaceID))
        container.reveal = { [weak self] in self?.reveal($0) }
        container.close = { [weak self] in self?.closeOverview() }
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: tabBar.topAnchor),
            container.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: paneContainer.bottomAnchor),
        ])
        overview = container
        view.window?.makeFirstResponder(container)
        guard isOverviewAnimated(view.window) else { return setPanesHidden(true) }
        container.alphaValue = 0
        let transition = addTransition()
        self.transition?.opening = Task { [weak self] in
            // The cards have their places once SwiftUI has laid them out and
            // scrolled to the selected one: when two looks agree.
            var last: [SessionID: CGRect] = [:]
            for _ in 0..<10 {
                self?.view.layoutSubtreeIfNeeded()
                let frames = container.overview.cardFrames
                if !frames.isEmpty, frames == last { break }
                last = frames
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled else { return }
            }
            self?.flyToCards(transition, container, from: PaneOverviewTransition.Progress(overview: 0))
        }
    }

    /// Opens the overview that is just leaving again, from where it is;
    /// whether there was one.
    private func turnBack() -> Bool {
        guard let start = progress, let container = transition?.leaving else { return false }
        transition?.leaving = nil
        settle()
        container.isLeaving = false
        container.overview.resume()
        overview = container
        view.window?.makeFirstResponder(container)
        flyToCards(addTransition(), container, from: start)
        return true
    }

    func closeOverview() {
        guard let overview else { return }
        // Not yet on view: there is nothing to come back from.
        let wasSeen = transition?.opening == nil
        let start = progress ?? PaneOverviewTransition.Progress(overview: 1)
        settle()
        self.overview = nil
        overview.overview.stop()
        setPanesHidden(false)
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: overview) ?? false
        overview.isLeaving = true
        if wasSeen, isOverviewAnimated(view.window) {
            flyToPanes(from: overview, start)
        } else {
            overview.removeFromSuperview()
        }
        if hadFocus { focusFocusedPane() }
    }

    private func setPanesHidden(_ hidden: Bool) {
        for view in [tabBar, separator, paneContainer] { view?.isHidden = hidden }
    }

    // MARK: The animation between the two (DESIGN §8)

    /// Where a running animation is, so that the opposite one starts there.
    private var progress: PaneOverviewTransition.Progress? {
        guard let transition, transition.opening == nil, let container = transition.leaving ?? overview else { return nil }
        return PaneOverviewTransition.Progress(
            flights: transition.view.flights,
            overview: CGFloat(container.layer?.presentation()?.opacity ?? Float(container.alphaValue)))
    }

    private func addTransition(leaving: PaneOverviewContainer? = nil) -> PaneOverviewTransition {
        let flying = PaneOverviewTransition(frame: view.bounds)
        flying.autoresizingMask = [.width, .height]
        view.addSubview(flying)
        transition = Transition(view: flying, leaving: leaving, area: paneContainer.frame)
        return flying
    }

    /// The panes on view shrink into their cards while everything else
    /// changes places by a fade.
    private func flyToCards(
        _ flying: PaneOverviewTransition, _ container: PaneOverviewContainer, from start: PaneOverviewTransition.Progress
    ) {
        guard transition?.view === flying else { return }
        transition?.opening = nil
        let flyers = flyers(flying, container, toCards: true, from: start.flights)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.landOnCards(flying, container) }
        }
        flying.fly(flyers)
        for view in [tabBar, separator, paneContainer] { PaneOverviewTransition.fade(view, from: 1 - start.overview, to: 0) }
        PaneOverviewTransition.fade(container, from: start.overview, to: 1)
        CATransaction.commit()
    }

    /// The cards take over from the pictures that landed on them.
    private func landOnCards(_ flying: PaneOverviewTransition, _ container: PaneOverviewContainer) {
        guard transition?.view === flying else { return }
        container.overview.inFlight = []
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                if self?.transition?.view === flying { self?.settle() }
            }
        }
        PaneOverviewTransition.fade(flying, from: 1, to: 0, duration: PaneOverviewTransition.settling)
        CATransaction.commit()
    }

    /// The way back: the panes now on view grow out of their cards.
    private func flyToPanes(from container: PaneOverviewContainer, _ start: PaneOverviewTransition.Progress) {
        view.layoutSubtreeIfNeeded()
        let flying = addTransition(leaving: container)
        let flyers = flyers(flying, container, toCards: false, from: start.flights)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                if self?.transition?.view === flying { self?.settle() }
            }
        }
        flying.fly(flyers)
        for view in [tabBar, separator, paneContainer] { PaneOverviewTransition.fade(view, from: 1 - start.overview, to: 1) }
        PaneOverviewTransition.fade(container, from: start.overview, to: 0)
        CATransaction.commit()
    }

    /// The panes on view changed while the overview was leaving for others
    /// (a click in the sidebar closes it before it selects a tab): these
    /// grow out of their cards instead.
    private func redirect() {
        guard let start = progress, let container = transition?.leaving else { return }
        transition?.leaving = nil
        settle()
        container.overview.inFlight = []
        if isOverviewAnimated(view.window) {
            flyToPanes(from: container, start)
        } else {
            container.removeFromSuperview()
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // The pictures are on their way to where the panes or cards were.
        guard let transition, transition.area != paneContainer.frame else { return }
        Task { [weak self] in
            if self?.transition?.view === transition.view { self?.settle() }
        }
    }

    /// Every visible pane that has a card in sight, invisible in its place
    /// from now on; the others fade with the rest. Made before the
    /// transaction that flies them: making the pictures can lay out a
    /// pane's header, and an endless animation starting there (the
    /// recording dot) would keep the transaction from ever completing.
    private func flyers(
        _ flying: PaneOverviewTransition, _ container: PaneOverviewContainer, toCards: Bool,
        from start: [SessionID: PaneFlight]
    ) -> [PaneOverviewTransition.Flyer] {
        var flyers: [PaneOverviewTransition.Flyer] = []
        for pane in visiblePanes.values {
            let session = pane.controller.session.id
            // The overview may not have come to this one yet.
            if container.overview.pictures[session] == nil { container.overview.refresh(session) }
            guard let (card, picture) = container.thumbnail(of: session, in: flying),
                  let image = pane.picture()
            else { continue }
            let place = PaneFlight.pane(flying.convert(pane.bounds, from: pane))
            let thumbnail = PaneFlight.thumbnail(
                card, paneSize: pane.bounds.size, terminal: pane.terminalFrame, pictureWidth: picture.size.width)
            flyers.append(PaneOverviewTransition.Flyer(
                session: session, image: image, background: PaneCardStyle.nsColor(picture.background).cgColor,
                from: start[session] ?? (toCards ? place : thumbnail), to: toCards ? thumbnail : place))
            pane.alphaValue = 0
            transition?.panes.append(pane)
            container.overview.inFlight.insert(session)
        }
        return flyers
    }

    /// Ends an animation where it is going, at once: when it has arrived,
    /// and before anything else happens to the overview.
    private func settle() {
        guard let transition else { return }
        self.transition = nil
        transition.opening?.cancel()
        transition.view.removeFromSuperview()
        transition.leaving?.removeFromSuperview()
        for pane in transition.panes { pane.alphaValue = 1 }
        for view in [tabBar, separator, paneContainer, overview] { PaneOverviewTransition.endFade(view) }
        overview?.overview.inFlight = []
        setPanesHidden(overview != nil)
    }

    /// Goes to a pane chosen in the overview, in whichever window it is.
    private func reveal(_ session: SessionID) {
        registry.attention?.reveal(session)
        leaveOverview()
    }

    /// Closes the overview onto what the model says now, rather than when
    /// its change arrives, so that the tab left does not show for a moment.
    func leaveOverview() {
        guard overview != nil else { return }
        show(Self.display(of: model, workspaceID))
        closeOverview()
    }

    // MARK: Showing the model

    private func show(_ display: Display?) {
        guard !isStopped, display != shown else { return }
        // Divider drags still waiting go to the model first. If that changed
        // the model, this display is already stale: the next one follows.
        if pendingRatios != nil {
            let before = model.changeCount
            commitRatios()
            if model.changeCount != before { return }
        }
        let previous = shown
        shown = display
        // Whatever moved to another tab or pane (the sidebar, a shortcut, a
        // clicked notification) wants it seen.
        let leavesOverview = previous?.tabID != display?.tabID || previous?.focusedPaneID != display?.focusedPaneID
        guard let display else {
            defer {
                if leavesOverview { closeOverview() }
                settle()
            }
            paneContainer.splitTree.update(layout: nil) { _ in NSView() }
            paneContainer.showsEmptyState = model.workspace(workspaceID)?.selectedTabGroup != nil
            visiblePanes = [:]
            emptyPanes = [:]
            return
        }
        paneContainer.showsEmptyState = false

        var panes: [PaneID: PaneView] = [:]
        var empties: [PaneID: EmptyPaneView] = [:]
        paneContainer.splitTree.update(layout: display.layout) { paneID in
            guard let sessionID = display.sessions[paneID] else {
                let empty = emptyPanes[paneID] ?? makeEmptyPane(paneID)
                empties[paneID] = empty
                return empty
            }
            guard let pane = registry.paneView(for: sessionID) else {
                return paneContainer.blankView(for: paneID)
            }
            panes[paneID] = pane
            return pane
        }
        visiblePanes = panes
        // Choosers of panes that now have a session, or are not shown, go.
        emptyPanes = empties

        let isSplit = display.layout.leaves().count > 1
        func style(of paneID: PaneID) -> PaneView.FocusStyle {
            !isSplit ? .alone : (paneID == display.focusedPaneID ? .focused : .unfocused)
        }
        for (paneID, pane) in panes {
            pane.onClosePane = { [weak self] in self?.actions.closePane(paneID, confirm: false) }
            pane.focusStyle = style(of: paneID)
        }
        for (paneID, empty) in empties {
            empty.focusStyle = style(of: paneID)
        }

        // Lay out first so new sessions start at their pane's real size.
        view.layoutSubtreeIfNeeded()
        // Only now, so that the overview gives way to the panes it leads to.
        if leavesOverview, overview != nil {
            closeOverview()
        } else if previous?.tabID != display.tabID || previous?.layout != display.layout
            || previous?.sessions != display.sessions {
            redirect()
        }
        for paneID in display.layout.leaves() {
            if let sessionID = display.sessions[paneID] { registry.startIfNeeded(sessionID) }
        }

        // Keyboard focus follows the model. Only take it when the focus or
        // the tab changed, or when reparenting left the window with no
        // responder in a pane (never from the sidebar or a sheet otherwise).
        let focusChanged = previous?.tabID != display.tabID || previous?.focusedPaneID != display.focusedPaneID
        let responderLost = view.window.map { $0.firstResponder === $0 || $0.firstResponder == nil } ?? false
        if focusChanged || responderLost {
            focusFocusedPane()
        }
        if let pending = pendingFocus, let pane = panes[pending] {
            pendingFocus = nil
            pane.focusTerminal()
        }
    }

    /// The chooser view of the empty pane `paneID`.
    private func makeEmptyPane(_ paneID: PaneID) -> EmptyPaneView {
        EmptyPaneView(
            chooser: NewSessionChooser(model: model, paneID: paneID, actions: actions),
            settings: registry.settings,
            theme: .pane(paneID, in: model, splitter: { [weak actions = self.actions] in actions?.split(pane: $0, axis: $1) }))
    }

    // MARK: From the view to the model

    /// The window's first responder changed: a click (or anything else)
    /// put it in a pane of this tab, so focus that pane in the model.
    func firstResponderDidChange(_ responder: NSResponder?) {
        guard let shown, let view = responder as? NSView else { return }
        let paneID = visiblePanes.first(where: { view.isDescendant(of: $0.value) })?.key
            ?? emptyPanes.first(where: { view.isDescendant(of: $0.value) })?.key
        if paneID != nil { closeOverview() }
        guard let paneID, paneID != shown.focusedPaneID else { return }
        model.focus(pane: paneID)
    }

    private func dividersMoved(_ layout: PaneLayout) {
        guard let tabID = shown?.tabID, shown?.layout.hasSameShape(as: layout) == true else { return }
        pendingRatios = (tabID, layout)
        ratioTask?.cancel()
        ratioTask = Task { [weak self] in
            try? await Task.sleep(for: Self.ratioDebounce)
            guard !Task.isCancelled else { return }
            self?.commitRatios()
        }
    }

    /// Writes pending divider positions to the model now.
    func commitRatios() {
        ratioTask?.cancel()
        ratioTask = nil
        guard let pending = pendingRatios else { return }
        pendingRatios = nil
        // Ignored by the model if the tab's shape changed meanwhile, or if
        // it is zoomed (the shown layout then is not the tab's).
        guard model.tab(pending.tab)?.zoomedPaneID == nil else { return }
        model.setSplitRatios(pending.layout, for: pending.tab)
    }
}

/// The pane area: the split tree, inset by the cards' gutter on all four
/// sides (DESIGN §8, "Pane cards"), or a note with a New Tab button when
/// the selected tab group has no tabs.
@MainActor
final class PaneContainerView: NSView {
    let splitTree = SplitTreeView()
    var onNewTab: (() -> Void)?
    private var emptyState: NSHostingView<EmptyGroupView>?
    private var blankViews: [PaneID: NSView] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        splitTree.frame = Self.splitTreeFrame(in: bounds)
        addSubview(splitTree)
    }

    /// The split tree's frame: `bounds` less the gutter, never negative.
    static func splitTreeFrame(in bounds: NSRect) -> NSRect {
        let gutter = PaneCardStyle.gutter
        return NSRect(
            x: bounds.minX + gutter, y: bounds.minY + gutter,
            width: max(bounds.width - 2 * gutter, 0), height: max(bounds.height - 2 * gutter, 0))
    }

    /// Keeps the gutter as the pane area resizes (the empty state and the
    /// blank views follow their autoresizing masks).
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        let frame = Self.splitTreeFrame(in: bounds)
        if splitTree.frame != frame { splitTree.frame = frame }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var showsEmptyState: Bool = false {
        didSet {
            guard showsEmptyState != oldValue else { return }
            if showsEmptyState {
                let hosting = NSHostingView(rootView: EmptyGroupView { [weak self] in self?.onNewTab?() })
                hosting.frame = bounds
                hosting.autoresizingMask = [.width, .height]
                addSubview(hosting)
                emptyState = hosting
            } else {
                emptyState?.removeFromSuperview()
                emptyState = nil
            }
        }
    }

    /// Stands in for a pane whose session has no pane view (never
    /// expected: the repair at launch turns a pane whose session is missing
    /// into an empty pane, which shows the New Session chooser): a plain
    /// view that never takes keyboard focus.
    func blankView(for paneID: PaneID) -> NSView {
        if let view = blankViews[paneID] { return view }
        let view = NSView()
        blankViews[paneID] = view
        return view
    }
}

private struct EmptyGroupView: View {
    let newTab: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.dashed")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("This tab group has no tabs")
                .font(.title3.weight(.semibold))
            Button("New Tab", action: newTab)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
