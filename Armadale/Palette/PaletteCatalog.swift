import AppKit
import ArmadaleCore

/// Builds the command palette's items: what is in the model, and the
/// commands of the menu bar, read from the menu itself so that the two
/// cannot disagree.
@MainActor
struct PaletteCatalog {
    let model: AppModel
    let registry: SessionRegistry
    /// The workspace whose window the palette was opened over, if any.
    var workspaceID: WorkspaceID?
    var reveal: (SessionID) -> Void = { _ in }
    var showWorkspace: (WorkspaceID) -> Void = { _ in }
    var startFavorite: (FavoriteID) -> Void = { _ in }
    var startProfile: (ProfileID) -> Void = { _ in }
    /// Where a session of ``startProfile`` begins, when a window says so.
    var proposedDirectory: String?
    var showSettings: (SettingsWindowController.Tab, SettingsAnchor?) -> Void = { _, _ in }
    /// The themes offered, and what choosing one does.
    var themes: [ThemeEntry] = []
    var chooseTheme: (ThemeEntry) -> Void = { _ in }
    var performMenuItem: (NSMenuItem) -> Void = { _ in }

    func items(menu: NSMenu?) -> [PaletteItem] {
        sessions() + tabs() + tabGroups() + workspaces() + favorites() + profiles() + (menu.map(commands(in:)) ?? []) + settings()
    }

    // MARK: Places

    private func place(_ parts: String?...) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " › ")
    }

    /// Every session a pane shows, in sidebar order.
    func sessions() -> [PaletteItem] {
        model.sessionOrder.compactMap { id in
            guard let session = model.session(id), let place = model.place(of: id) else { return nil }
            let profile = model.profile(session.profileID)
            let host = session.remoteHostID.flatMap { model.host($0)?.displayName }
            return PaletteItem(
                id: "session.\(id.raw)", section: .session, title: registry.displayName(of: session),
                detail: self.place(model.workspace(place.workspace)?.name, model.tabGroup(place.tabGroup)?.name),
                symbol: ProfileIcon.symbol(profile?.icon ?? "terminal"),
                keywords: [
                    profile?.name, host, model.abbreviatedDirectory(session.workingDirectory, location: session.location),
                ].compactMap { $0 },
                status: registry.glyphStatus(of: id),
                perform: { reveal(id) })
        }
    }

    /// The tabs that say something their sessions do not: one with a title
    /// of its own, several panes, or no session yet.
    func tabs() -> [PaletteItem] {
        model.workspaces.flatMap { workspace in
            workspace.tabGroups.flatMap { group in
                group.tabs.compactMap { tab -> PaletteItem? in
                    let sessions = model.sessionIDs(ofTab: tab.id)
                    let title = model.displayTitle(for: tab)
                    if sessions.count == 1, tab.panes.count == 1, let session = model.session(sessions[0]),
                       registry.displayName(of: session) == title {
                        return nil
                    }
                    return PaletteItem(
                        id: "tab.\(tab.id.raw)", section: .tab, title: title, detail: place(workspace.name, group.name),
                        symbol: tab.panes.count > 1 ? "rectangle.split.2x1" : "macwindow",
                        status: sessions.isEmpty ? nil : registry.glyphStatus(of: sessions),
                        perform: {
                            model.select(tab: tab.id)
                            showWorkspace(workspace.id)
                        })
                }
            }
        }
    }

    func tabGroups() -> [PaletteItem] {
        model.workspaces.flatMap { workspace in
            workspace.tabGroups.map { group in
                PaletteItem(
                    id: "group.\(group.id.raw)", section: .tabGroup, title: group.name, detail: workspace.name,
                    symbol: "folder",
                    perform: {
                        model.select(tabGroup: group.id)
                        showWorkspace(workspace.id)
                    })
            }
        }
    }

    /// Every workspace but the one in front.
    func workspaces() -> [PaletteItem] {
        model.workspaces.filter { $0.id != workspaceID }.map { workspace in
            PaletteItem(
                id: "workspace.\(workspace.id.raw)", section: .workspace, title: workspace.name,
                detail: workspace.window?.isOpen == true ? "" : "Closed", symbol: "macwindow.on.rectangle",
                perform: { showWorkspace(workspace.id) })
        }
    }

    private func hostName(of location: Location) -> String {
        guard case .remote(let id) = location else { return "" }
        return model.host(id)?.displayName ?? ""
    }

    /// The favorites that can start.
    func favorites() -> [PaletteItem] {
        model.favorites.filter { model.favoriteProblem($0) == nil }.map { favorite in
            let profile = model.profile(favorite.request.profileID)
            return PaletteItem(
                id: "favorite.\(favorite.id.raw)", section: .favorite, title: favorite.name,
                detail: hostName(of: favorite.request.location),
                symbol: ProfileIcon.symbol(profile?.icon ?? "terminal"),
                keywords: ["Start Favorite", profile?.name ?? ""],
                perform: { startFavorite(favorite.id) })
        }
    }

    /// A new session of each profile, on this Mac.
    func profiles() -> [PaletteItem] {
        model.profiles.map { profile in
            PaletteItem(
                id: "profile.\(profile.id.raw)", section: .favorite, title: "New \(profile.name) Session",
                detail: proposedDirectory ?? "", symbol: ProfileIcon.symbol(profile.icon), keywords: ["Start"],
                perform: { startProfile(profile.id) })
        }
    }

    // MARK: Commands

    /// Commands that act on the text or the window with the keyboard, which
    /// is the palette's own while it is open.
    private static let excludedActions: Set<Selector> = [
        Selector(("undo:")), Selector(("redo:")), #selector(NSText.cut(_:)), #selector(NSText.copy(_:)),
        #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:)), #selector(AppDelegate.showCommandPalette(_:)),
    ]

    /// Armadale's own menu items that are enabled now. Hidden ones are left
    /// out: alternates of a command already listed, and Show Tab 1…9, whose
    /// tabs are listed by name. The application menu's come last: About
    /// and Hide are what one looks for least.
    func commands(in main: NSMenu) -> [PaletteItem] {
        (main.items.dropFirst() + main.items.prefix(1)).flatMap { top -> [PaletteItem] in
            guard let menu = top.submenu, MainMenu.isOwnItem(top) else { return [] }
            // Validates the items against the window in front.
            menu.update()
            return menu.items.compactMap { item in
                guard MainMenu.isOwnItem(item), !item.isHidden, !item.isSeparatorItem, item.isEnabled,
                      item.submenu == nil, let action = item.action, !Self.excludedActions.contains(action)
                else { return nil }
                return PaletteItem(
                    id: "command.\(NSStringFromSelector(action)).\(item.tag)", section: .command, title: item.title,
                    detail: top.title, symbol: Self.symbol(for: action),
                    shortcut: item.keyEquivalent.isEmpty
                        ? "" : ShortcutTable.display(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask),
                    keywords: Self.keywords[action] ?? [],
                    perform: { performMenuItem(item) })
            }
        }
    }

    /// Words people know a command by that its title does not have.
    private static let keywords: [Selector: [String]] = [
        #selector(WorkspaceWindowController.splitRight(_:)): ["Vertical Split", "New Pane"],
        #selector(WorkspaceWindowController.splitDown(_:)): ["Horizontal Split", "New Pane"],
        #selector(WorkspaceWindowController.togglePaneZoom(_:)): ["Maximize"],
        #selector(WorkspaceWindowController.togglePaneOverview(_:)): ["Exposé", "Show All Panes", "Thumbnails", "Grid"],
        #selector(WorkspaceWindowController.respawnAllEnded(_:)): ["Restart Sessions"],
        #selector(WorkspaceWindowController.equalizePanes(_:)): ["Balance", "Resize"],
        #selector(AppDelegate.newWindow(_:)): ["New Window"],
        #selector(AppDelegate.showSettings(_:)): ["Preferences"],
        #selector(AppDelegate.increaseFontSize(_:)): ["Font Size", "Zoom In"],
        #selector(AppDelegate.decreaseFontSize(_:)): ["Font Size", "Zoom Out"],
        #selector(AppDelegate.resetFontSize(_:)): ["Font Size"],
        #selector(AppDelegate.showKeyboardShortcuts(_:)): ["Keys", "Bindings"],
    ]

    private static func symbol(for action: Selector) -> String {
        switch action {
        case #selector(WorkspaceWindowController.newTab(_:)): "plus.rectangle"
        case #selector(WorkspaceWindowController.newTabGroup(_:)): "folder.badge.plus"
        case #selector(AppDelegate.newWindow(_:)): "macwindow.badge.plus"
        case #selector(WorkspaceWindowController.splitRight(_:)): "rectangle.split.2x1"
        case #selector(WorkspaceWindowController.splitDown(_:)): "rectangle.split.1x2"
        case #selector(WorkspaceWindowController.togglePaneZoom(_:)): "arrow.up.left.and.arrow.down.right"
        case #selector(WorkspaceWindowController.closePane(_:)), #selector(WorkspaceWindowController.closeTab(_:)),
             #selector(WorkspaceWindowController.closeTabGroup(_:)), #selector(NSWindow.performClose(_:)): "xmark"
        case #selector(WorkspaceWindowController.respawnAllEnded(_:)): "arrow.clockwise"
        case #selector(WorkspaceWindowController.deleteWorkspace(_:)): "trash"
        case #selector(AppDelegate.showSettings(_:)): "gearshape"
        case #selector(WorkspaceWindowController.showActivity(_:)): "bell"
        case #selector(WorkspaceWindowController.togglePaneOverview(_:)): "square.grid.2x2"
        case #selector(AppDelegate.showNextPaneNeedingAttention(_:)): "bell"
        case #selector(AppDelegate.clearAllAttention(_:)): "bell.slash"
        case #selector(NSSplitViewController.toggleSidebar(_:)): "sidebar.leading"
        case #selector(AppDelegate.increaseFontSize(_:)), #selector(AppDelegate.decreaseFontSize(_:)),
             #selector(AppDelegate.resetFontSize(_:)): "textformat.size"
        case #selector(AppDelegate.showKeyboardShortcuts(_:)): "keyboard"
        default: "command"
        }
    }

    // MARK: Settings

    /// Settings' tabs, each setting, and the themes.
    func settings() -> [PaletteItem] {
        SettingsWindowController.Tab.allCases.map { tab in
            PaletteItem(
                id: "settings.\(tab.rawValue)", section: .settings, title: "\(tab.title) Settings",
                symbol: tab.symbol, keywords: ["Preferences"], perform: { showSettings(tab, nil) })
        } + SettingsEntry.all.map { entry in
            PaletteItem(
                id: "settings.\(entry.id)", section: .settings, title: entry.title,
                detail: "Settings › \(entry.tab.title)", symbol: entry.tab.symbol, keywords: entry.keywords,
                perform: { showSettings(entry.tab, entry.anchor) })
        } + themes.map { theme in
            PaletteItem(
                id: "theme.\(theme.id)", section: .settings, title: "Use \(theme.name) Theme",
                detail: theme.isDark ? "Dark" : "Light", symbol: "paintpalette", keywords: ["colors", "colours"],
                perform: { chooseTheme(theme) })
        }
    }
}
