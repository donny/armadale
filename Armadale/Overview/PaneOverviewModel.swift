import AppKit
import ArmadaleCore
import ArmadaleSessions
import Observation
import TerminalSurface

/// One pane in the Pane Overview.
struct PaneOverviewEntry: Identifiable, Hashable, Sendable {
    let id: SessionID
    var status: SessionStatus
    var title: String
    /// "Tab group › Tab", the tab only when its title says something else.
    var place: String
}

/// The Pane Overview's state: which pane is selected, and a picture of each,
/// taken again while the overview is open.
@MainActor
@Observable
final class PaneOverviewModel {
    struct Section: Identifiable {
        var id: WorkspaceID
        var name: String
        var entries: [PaneOverviewEntry]
    }

    /// A pane's picture, and what it was made from: the same again is not
    /// drawn again.
    struct Picture {
        var image: CGImage
        /// What it shows, in points at the terminal's own size.
        var size: CGSize
        var background: TerminalColor
        fileprivate var source: Source
    }

    fileprivate struct Source: Equatable {
        var capture: ScreenCapture
        var appearance: TerminalAppearance
        var room: CGSize
        var backingScale: CGFloat
    }

    var selection: SessionID?
    /// How often the arrow keys selected a pane, which the view then brings
    /// into view; the pointer's selection is where it is looking already.
    private(set) var keyboardSelections = 0
    private(set) var pictures: [SessionID: Picture] = [:]
    /// The panes whose thumbnails are on their way to or from the panes'
    /// places (``PaneOverviewTransition``) and so not in their cards.
    var inFlight: Set<SessionID> = []
    /// Where the view shows each card's picture, in its own coordinates
    /// (origin at the top left), scrolled as it is.
    @ObservationIgnored var cardFrames: [SessionID: CGRect] = [:]

    /// The room a picture has, zero until the view is laid out.
    @ObservationIgnored private var room = CGSize.zero
    @ObservationIgnored private var backingScale: CGFloat = 2
    /// The appearance around the panes, which decides the theme of those
    /// that follow Settings.
    @ObservationIgnored private var isDark = false
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let registry: SessionRegistry
    @ObservationIgnored private let workspaceID: WorkspaceID
    /// Whether anyone can see the overview: no picture is taken otherwise.
    @ObservationIgnored var isOnScreen: () -> Bool = { true }
    /// The panes at the last ``repairSelection()``, in order.
    @ObservationIgnored private var listed: [SessionID] = []
    @ObservationIgnored private var refreshing: Task<Void, Never>?

    /// How often the pictures are looked at again, and the pause after
    /// one that was drawn, which keeps typing and output smooth meanwhile.
    private static let refreshInterval: Duration = .seconds(1)
    private static let pause: Duration = .milliseconds(5)
    /// How long a new size has to last before the pictures are drawn for it;
    /// the ones there are scaled meanwhile.
    private static let resizeDelay: Duration = .milliseconds(150)

    init(model: AppModel, registry: SessionRegistry, workspaceID: WorkspaceID) {
        self.model = model
        self.registry = registry
        self.workspaceID = workspaceID
        selection = model.focusedSessionID(in: workspaceID) ?? sections.first?.entries.first?.id
    }

    isolated deinit {
        refreshing?.cancel()
    }

    /// Every pane that has a session, by workspace, this window's first, in
    /// sidebar order.
    var sections: [Section] {
        let ids = Dictionary(grouping: model.sessionOrder) { model.place(of: $0)?.workspace }
        let workspaces = model.workspaces.filter { $0.id == workspaceID } + model.workspaces.filter { $0.id != workspaceID }
        return workspaces.compactMap { workspace in
            let entries = (ids[workspace.id] ?? []).compactMap(entry(for:))
            return entries.isEmpty ? nil : Section(id: workspace.id, name: workspace.name, entries: entries)
        }
    }

    private func entry(for id: SessionID) -> PaneOverviewEntry? {
        guard let session = model.session(id), let place = model.place(of: id) else { return nil }
        let title = registry.displayName(of: session)
        let tab = model.tab(containing: place.pane).map { model.displayTitle(for: $0) }
        return PaneOverviewEntry(
            id: id, status: registry.glyphStatus(of: id), title: title,
            place: [model.tabGroup(place.tabGroup)?.name, tab == title ? nil : tab].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: " › "))
    }

    func selectByKeyboard(_ id: SessionID) {
        selection = id
        keyboardSelections += 1
    }

    /// Selects the pane now in the place of a selected one that is gone.
    func repairSelection() {
        let ids = sections.flatMap { $0.entries.map(\.id) }
        defer { listed = ids }
        if let selection, ids.contains(selection) { return }
        let place = selection.flatMap { listed.firstIndex(of: $0) } ?? 0
        selection = ids.isEmpty ? nil : ids[min(place, ids.count - 1)]
    }

    // MARK: Pictures

    /// Takes the pictures for a view laid out like this, the selected pane's
    /// first, and again every second until ``stop()``.
    func show(room: CGSize, backingScale: CGFloat, isDark: Bool) {
        (self.room, self.backingScale, self.isDark) = (room, backingScale, isDark)
        refreshing?.cancel()
        let isResize = !pictures.isEmpty
        refreshing = Task { [weak self] in
            if isResize { try? await Task.sleep(for: Self.resizeDelay) }
            while !Task.isCancelled {
                guard let isOnScreen = self?.isOnScreen() else { return }
                guard isOnScreen else {
                    try? await Task.sleep(for: Self.refreshInterval)
                    continue
                }
                self?.repairSelection()
                guard let ids = self?.sections.flatMap({ $0.entries.map(\.id) }) else { return }
                self?.pictures = self?.pictures.filter { ids.contains($0.key) } ?? [:]
                let first = self?.selection
                for id in ids.filter({ $0 == first }) + ids.filter({ $0 != first }) {
                    guard !Task.isCancelled else { return }
                    if self?.refresh(id) == true {
                        try? await Task.sleep(for: Self.pause)
                    } else {
                        await Task.yield()
                    }
                }
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    /// Goes on after ``stop()``, with the pane now focused selected.
    func resume() {
        selection = model.focusedSessionID(in: workspaceID) ?? selection
        show(room: room, backingScale: backingScale, isDark: isDark)
    }

    func stop() {
        refreshing?.cancel()
        refreshing = nil
    }

    /// Takes one pane's picture if it has changed; whether it did. A pane
    /// whose terminal was never made (a session not attached in this run)
    /// has none, and is not made to have one.
    @discardableResult
    func refresh(_ id: SessionID) -> Bool {
        guard room.width >= 1, room.height >= 1, let controller = registry.controllers[id], controller.hasSurface,
              let capture = controller.surface.screenCapture()
        else { return false }
        let settings = registry.settings
        let source = Source(
            capture: capture,
            appearance: settings.terminalAppearance(isDark: isDark, paneThemeID: model.pane(showing: id)?.themeID),
            room: room, backingScale: backingScale)
        guard pictures[id]?.source != source else { return false }
        // One terminal for each picture, let go at once: twenty panes would
        // otherwise keep twenty more.
        let renderer = ScreenImageRenderer(factory: settings.surfaceFactory)
        let size = renderer.size(of: capture, appearance: source.appearance)
        guard size.width > 0, size.height > 0 else { return false }
        let fit = min(room.width / size.width, room.height / size.height, 1)
        guard let image = renderer.image(of: capture, appearance: source.appearance, pixelsPerPoint: fit * backingScale)
        else { return false }
        pictures[id] = Picture(image: image, size: size, background: source.appearance.theme.background, source: source)
        return true
    }
}
