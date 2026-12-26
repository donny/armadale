import AppKit
import ArmadaleCore

/// One thing the command palette can do or go to (DESIGN §8, "Command
/// palette").
@MainActor
struct PaletteItem: Identifiable {
    /// The palette's sections, in the order they are listed while nothing
    /// is typed.
    enum Section: Int, CaseIterable {
        case recent, session, tab, tabGroup, workspace, favorite, command, settings

        var title: String {
            switch self {
            case .recent: "Recent"
            case .session: "Sessions"
            case .tab: "Tabs"
            case .tabGroup: "Tab Groups"
            case .workspace: "Workspaces"
            case .favorite: "Start a Favorite"
            case .command: "Commands"
            case .settings: "Settings"
            }
        }
    }

    /// Stable between runs, so a recent choice can be found again.
    let id: String
    var section: Section
    var title: String
    /// Shown after the title: where it is, or which menu it is in.
    var detail = ""
    var symbol: String
    /// As menus show it, e.g. "⇧⌘D".
    var shortcut = ""
    /// Further words that find it and are not shown.
    var keywords: [String] = []
    /// A session's or tab's status glyph.
    var status: SessionStatus?
    /// Runs after the palette has closed and the window it was opened over
    /// has the keyboard again.
    var perform: @MainActor () -> Void
}
