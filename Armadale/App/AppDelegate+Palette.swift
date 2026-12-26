import AppKit
import ArmadaleCore

/// View › Command Palette… (docs/DESIGN.md section 8, "Command palette").
extension AppDelegate {
    /// ⇧⌘P: opens the palette over the window in front, or closes it.
    @objc func showCommandPalette(_ sender: Any?) {
        if let palettePanel { return palettePanel.close() }
        let window = (NSApp.keyWindow ?? NSApp.mainWindow).map(Self.sheetOwner)
        // An alert is waiting for its answer; a panel would get no events.
        guard NSApp.modalWindow == nil else { return }
        // A sheet has a question open; the palette would act behind it.
        guard window?.attachedSheet == nil else { return }
        (window?.windowController as? WorkspaceWindowController)?.closeActivity()
        let palette = PaletteModel(
            items: paletteCatalog(over: window).items(menu: NSApp.mainMenu),
            recents: settings.preferences.paletteRecents)
        palette.onChoose = { [weak self] item in
            guard let self else { return }
            self.settings.preferences.paletteRecents = PaletteModel.recents(
                self.settings.preferences.paletteRecents, adding: item.id)
            self.palettePanel?.close()
            item.perform()
        }
        let panel = PalettePanel(palette: palette) { [weak self] in self?.palettePanel = nil }
        palettePanel = panel
        panel.present(over: window)
    }

    private func paletteCatalog(over window: NSWindow?) -> PaletteCatalog {
        let controller = window?.windowController as? WorkspaceWindowController
        var catalog = PaletteCatalog(model: model, registry: registry, workspaceID: controller?.workspaceID)
        catalog.reveal = { [weak self] in self?.attention.reveal($0) }
        catalog.showWorkspace = { [weak self] in self?.showWorkspace($0) }
        catalog.showSettings = { [weak self] in self?.showSettings(tab: $0, at: $1) }
        catalog.themes = settings.themes.all
        catalog.chooseTheme = { [settings] theme in
            let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            settings.preferences.setTheme(theme.id, isDark: isDark)
        }
        catalog.performMenuItem = { item in
            guard let action = item.action else { return }
            NSApp.sendAction(action, to: item.target, from: item)
        }
        let actions: () -> WorkspaceActions? = { [weak self, weak controller] in
            guard let self else { return nil }
            let workspace = controller?.workspaceID ?? self.workspaceForNewSession()
            self.showWorkspace(workspace)
            return self.windowControllers[workspace]?.actions
        }
        catalog.startFavorite = { actions()?.startFavorite($0) }
        catalog.startProfile = { actions()?.startSession(profile: $0) }
        let starting = controller ?? firstWorkspace.flatMap { windowControllers[$0] }
        catalog.proposedDirectory = starting?.actions.proposedDirectory
        return catalog
    }

    /// Where a session starts when no workspace window is in front: the
    /// first workspace with a window, else the first, else a new one.
    private func workspaceForNewSession() -> WorkspaceID {
        firstWorkspace ?? model.newWorkspace()
    }

    private var firstWorkspace: WorkspaceID? {
        (model.workspaces.first { windowControllers[$0.id] != nil } ?? model.workspaces.first)?.id
    }
}
