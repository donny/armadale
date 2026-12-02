import AppKit
import ArmadaleCore
import Observation

/// What a quit does about running sessions (docs/DESIGN.md section 8,
/// "Quitting with running sessions"). Pure, so the rule is testable apart
/// from AppKit; ``AppDelegate/applicationShouldTerminate(_:)`` acts on it.
enum QuitDecision: Equatable, Sendable {
    /// Quit at once: hang up every client, sessions keep running.
    case quitNow
    /// Ask with the alert: keep running in the menu bar, end the sessions
    /// and quit, or cancel. Carries the number of running sessions.
    case ask(running: Int)
    /// Hide the windows and stay in the menu bar; the quit is cancelled.
    case keepInMenuBar
    /// End every session, then quit; this quit is cancelled meanwhile.
    case endSessions
    /// An End Sessions and Quit is already under way and will quit when it
    /// is done; this quit is cancelled.
    case cancel
    /// A quit from menu bar mode would leave local sessions to the system
    /// after macOS was found to have ended them once (docs/DESIGN.md
    /// section 8, "Background App Activity"): ask first, with Open System
    /// Settings, Quit Anyway and Cancel. Carries the number of local
    /// sessions at risk.
    case confirmLeavingSessions(atRisk: Int)

    /// Where the app is when the quit arrives.
    struct Context: Equatable, Sendable {
        /// SIGTERM (logout, `kill`), or a launch that cannot go on: never
        /// ask, never stay.
        var isForced = false
        /// In menu bar mode: a quit from there (the status menu's Quit,
        /// Keep Sessions Running, or ⌘Q in the Settings window) is a plain
        /// quit that keeps the sessions, from accessory mode.
        var isInMenuBar = false
        /// End Sessions and Quit is running.
        var isEndingSessions = false
        /// End Sessions and Quit has finished; this is its own quit.
        var sessionsEnded = false
        /// macOS was found to have ended sessions after an earlier quit
        /// (`lossSeenAt` in ``LastQuitRecord``).
        var lossSeen = false
        /// Local persistent sessions that may be running and would be left
        /// to the system by a quit that keeps them (remote ones leave no
        /// local process).
        var localAtRisk = 0
        /// The quit Sparkle sends to install an update, which Armadale
        /// agreed to just before (``UpdateQuitGate``): it keeps the
        /// sessions, as Quit, Keep Sessions Running does, and asks nothing.
        var isUpdateQuit = false
    }

    static func decide(
        running: Int, preference: Preferences.QuitWithRunningSessions, context: Context
    ) -> QuitDecision {
        if context.isForced || context.sessionsEnded { return .quitNow }
        if context.isEndingSessions { return .cancel }
        if context.isUpdateQuit { return .quitNow }
        if context.isInMenuBar {
            return context.lossSeen && context.localAtRisk > 0 ? .confirmLeavingSessions(atRisk: context.localAtRisk) : .quitNow
        }
        if running == 0 { return .quitNow }
        switch preference {
        case .ask: return .ask(running: running)
        case .keepInMenuBar: return .keepInMenuBar
        case .endSessions: return .endSessions
        }
    }

    /// How many sessions may still have a live process: the
    /// close-confirmation rule (``CloseRisk/mayBeRunning(_:)``). A session
    /// created in this run and never shown has no process and does not
    /// count; ended and unavailable ones do not either.
    static func runningCount(_ items: [CloseRisk.Item]) -> Int {
        items.count(where: CloseRisk.mayBeRunning)
    }
}

/// What Armadale tells the user before the quit Sparkle sends to install
/// an update (docs/DESIGN.md section 8, "Updates"). Decided before Sparkle
/// sends it; the quit itself then goes through as
/// ``QuitDecision/Context/isUpdateQuit``. Pure, tested as a table.
enum UpdateQuitDecision: Equatable, Sendable {
    /// Every running session survives the quit: nothing to tell.
    case install
    /// Sessions that cannot survive a quit (the plain PTY fallback, a host
    /// without the persistence helper) would end: Install and Relaunch or
    /// Cancel.
    case confirmEnding(sessions: Int)
    /// macOS was found to have ended sessions after an earlier quit, and
    /// local sessions would be left to it: Open System Settings, Install
    /// Anyway or Cancel. `ending` counts the sessions that end anyway.
    case confirmLeavingSessions(atRisk: Int, ending: Int)
    /// End Sessions and Quit is under way, or a quit is already going
    /// through: no install now.
    case refuse

    struct Context: Equatable, Sendable {
        var isEndingSessions = false
        /// A quit has been let through, or End Sessions and Quit finished.
        var isQuitting = false
        /// Sessions that may be running and end with any quit.
        var endingAtQuit = 0
        /// `lossSeenAt` is set (``LastQuitRecord``).
        var lossSeen = false
        /// Local persistent sessions the quit would leave to the system.
        var localAtRisk = 0
    }

    static func decide(_ context: Context) -> UpdateQuitDecision {
        if context.isEndingSessions || context.isQuitting { return .refuse }
        if context.lossSeen, context.localAtRisk > 0 {
            return .confirmLeavingSessions(atRisk: context.localAtRisk, ending: context.endingAtQuit)
        }
        if context.endingAtQuit > 0 { return .confirmEnding(sessions: context.endingAtQuit) }
        return .install
    }
}

/// Bringing Armadale forward for a window the user just asked for from
/// the status menu or the main menu (docs/DESIGN.md section 8,
/// "Activation"). `NSApp.activate()` is cooperative since macOS 14, and
/// on macOS 27 the system refuses it after a real click on the status
/// item: the active app keeps the focus and the window opens behind it.
/// Activating *from* the frontmost app, as if it had yielded, is let
/// through (measured; docs/HISTORY.md, section 8, "Activation").
enum AppActivation {
    /// The app to take activation from: the frontmost app when it is
    /// another one; `nil` (a plain `NSApp.activate()`) when Armadale is
    /// already frontmost or nothing is.
    static func source(frontmost: NSRunningApplication?, current: NSRunningApplication) -> NSRunningApplication? {
        guard let frontmost, frontmost.processIdentifier != current.processIdentifier else { return nil }
        return frontmost
    }

    /// Activates the app for a window it has just put on screen.
    /// `allWindows` brings every window forward (Open Armadale), not only
    /// the key and main ones.
    ///
    /// `activate(from:options:)` is documented for an app the other one has
    /// yielded to (`yieldActivation(to:)`); the frontmost app here never
    /// yields. macOS 27 lets the request through anyway (checked live with
    /// a real status-item click), where the cooperative `NSApp.activate()`
    /// and a switch to the regular policy were refused. AppKit promises no
    /// activation at all, so a refusal falls back to the plain request.
    @MainActor
    static func bringForward(allWindows: Bool = false) {
        let current = NSRunningApplication.current
        if let source = source(frontmost: NSWorkspace.shared.frontmostApplication, current: current),
           current.activate(from: source, options: allWindows ? [.activateAllWindows] : []) {
            return
        }
        NSApp.activate()
    }
}

/// The user-visible wording of the quit question and the status item.
enum MenuBarText {
    static func alertMessage(running: Int) -> String {
        running == 1 ? "1 session is still running" : "\(running) sessions are still running"
    }

    static func alertInformative(running: Int) -> String {
        if running == 1 {
            return "Armadale can keep the session running and stay in the menu bar, where you can "
                + "reopen it or end the session later. Ending the session stops every program running in it."
        }
        return "Armadale can keep them running and stay in the menu bar, where you can "
            + "reopen it or end the sessions later. Ending the sessions stops every program running in them."
    }
    static let keepButton = "Keep Running in Menu Bar"
    static let endButton = "End Sessions and Quit"
    static let cancelButton = "Cancel"

    /// The status menu's first, disabled line.
    static func runningLine(_ running: Int) -> String {
        running == 1 ? "1 session running" : "\(running) sessions running"
    }

    /// The count line while End Sessions and Quit runs.
    static let ending = "Ending sessions…"
    static let open = "Open Armadale"
    static let settings = "Settings…"
    static let quitKeepingSessions = "Quit, Keep Sessions Running"
    static let endSessionsAndQuit = "End Sessions and Quit"

    /// The status item's text next to the glyph: the attention count, or
    /// nothing.
    static func buttonTitle(attentionTotal: Int) -> String {
        AttentionBadge.label(total: attentionTotal) ?? ""
    }

    /// What the status item says on hover: attention first, else whether
    /// sessions are running (none once the last one ended or closed).
    static func toolTip(attentionTotal: Int, isRunning: Bool) -> String {
        switch attentionTotal {
        case 0: isRunning ? "Armadale: sessions running" : "Armadale"
        case 1: "Armadale: 1 session needs attention"
        default: "Armadale: \(attentionTotal) sessions need attention"
        }
    }
}

/// The user-visible wording about macOS ending sessions after a quit
/// (docs/DESIGN.md section 8, "Background App Activity"). Armadale cannot
/// read the setting, so it says what happened and what makes macOS do it.
enum BackgroundActivityText {
    /// Where the switch is, as System Settings names it on macOS 27.
    static let settingPath = "System Settings › General › Login Items & Extensions, under Background App Activity"

    private static func sessions(_ count: Int) -> String {
        count == 1 ? "1 session" : "\(count) sessions"
    }

    /// The alert at launch after a loss.
    static func lossMessage(ended: Int) -> String {
        "macOS ended \(sessions(ended)) after Armadale quit"
    }

    static func lossInformative(ended: Int) -> String {
        let what = ended == 1
            ? "It was running when Armadale quit, and macOS ended it a few seconds later."
            : "They were running when Armadale quit, and macOS ended them a few seconds later."
        return what + " macOS does this when Armadale is switched off in \(settingPath). "
            + "Switch Armadale on there to keep sessions running after a quit, "
            + "or keep Armadale running in the menu bar instead."
    }

    /// The question before a quit from menu bar mode, while a loss has been
    /// seen.
    static func quitMessage(atRisk: Int) -> String {
        "macOS may end \(sessions(atRisk)) when Armadale quits"
    }

    static func quitInformative(atRisk: Int) -> String {
        "After an earlier quit, macOS ended sessions a few seconds later. "
            + "It does this when Armadale is switched off in \(settingPath). "
            + (atRisk == 1
                ? "If you have switched Armadale on there since, the session will keep running."
                : "If you have switched Armadale on there since, the sessions will keep running.")
    }

    /// The loss alert as shown: at launch, Open System Settings is the
    /// default button (Return); a late one (the check had to wait, up to
    /// 12 s after launch, while the user may be typing into a pane) has no
    /// button that answers Return. Not Now answers Escape in both.
    struct LossAlert: Equatable, Sendable {
        var message: String
        var informative: String
        /// Open System Settings, then Not Now.
        var buttons: [String]
        /// The first button's key equivalent: Return, or none.
        var openSettingsKey: String
        /// The second button's key equivalent: Escape.
        var notNowKey: String
    }

    static func lossAlert(ended: Int, late: Bool) -> LossAlert {
        LossAlert(
            message: lossMessage(ended: ended), informative: lossInformative(ended: ended),
            buttons: [openSettingsButton, notNowButton],
            openSettingsKey: late ? "" : "\r", notNowKey: "\u{1b}")
    }

    static let openSettingsButton = "Open System Settings"
    static let notNowButton = "Not Now"
    static let quitAnywayButton = "Quit Anyway"
    static let cancelButton = "Cancel"
}

/// Menu bar mode's status item: the three-pane glyph (a template image from
/// the asset catalog, generated by `scripts/render-app-icon.swift`), the
/// attention count next to it, and a menu to come back or quit. Exists only
/// while the app is in menu bar mode; ``remove()`` takes it away.
@MainActor
final class MenuBarStatusItem: NSObject, NSMenuDelegate {
    /// The actions behind the menu's items (the app delegate's).
    struct Actions {
        var open: Selector
        var settings: Selector
        var quitKeepingSessions: Selector
        var endSessionsAndQuit: Selector
        /// Update Available… (docs/DESIGN.md section 8, "Updates").
        var showUpdate: Selector
    }

    private let item: NSStatusItem
    private let runningCount: () -> Int
    private let sessionsSurviveQuit: () -> Bool
    private let updateAvailable: () -> Bool
    private var attentionTask: Task<Void, Never>?
    private let menu: NSMenu
    /// End Sessions and Quit is running (``showEnding()``).
    private(set) var isEnding = false

    /// `sessionsSurviveQuit` false (the persistence fallback) hides Quit,
    /// Keep Sessions Running: every local session would end with it.
    /// `updateAvailable` shows Update Available… (a scheduled check found
    /// an update and, in menu bar mode, opened no window for it).
    init(
        target: AnyObject, actions: Actions, attention: AttentionCenter,
        runningCount: @escaping () -> Int, sessionsSurviveQuit: @escaping () -> Bool,
        updateAvailable: @escaping () -> Bool
    ) {
        self.runningCount = runningCount
        self.sessionsSurviveQuit = sessionsSurviveQuit
        self.updateAvailable = updateAvailable
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu = Self.makeMenu(
            target: target, actions: actions, running: runningCount(), sessionsSurviveQuit: sessionsSurviveQuit(),
            updateAvailable: updateAvailable())
        super.init()
        menu.delegate = self
        item.menu = menu
        if let button = item.button {
            let image = NSImage(named: "StatusItem")
                ?? NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
            image?.isTemplate = true
            image?.accessibilityDescription = "Armadale"
            button.image = image
            button.imagePosition = .imageLeading
        }
        show(attentionTotal: attention.total, isRunning: runningCount() > 0)
        attentionTask = Task { [weak self] in
            for await (total, isRunning) in Observations({ (attention.total, runningCount() > 0) }) {
                self?.show(attentionTotal: total, isRunning: isRunning)
            }
        }
    }

    /// Takes the status item out of the menu bar.
    func remove() {
        attentionTask?.cancel()
        attentionTask = nil
        NSStatusBar.system.removeStatusItem(item)
    }

    private func show(attentionTotal: Int, isRunning: Bool) {
        item.button?.title = MenuBarText.buttonTitle(attentionTotal: attentionTotal)
        item.button?.toolTip = MenuBarText.toolTip(attentionTotal: attentionTotal, isRunning: isRunning)
    }

    /// End Sessions and Quit is running: the count line says so and every
    /// item is disabled until the app quits.
    func showEnding() {
        isEnding = true
        Self.showEnding(in: menu)
    }

    static func showEnding(in menu: NSMenu) {
        menu.items.first?.title = MenuBarText.ending
        for entry in menu.items.dropFirst() { entry.isEnabled = false }
    }

    /// The count is taken each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !isEnding else { return }
        menu.items.first?.title = MenuBarText.runningLine(runningCount())
        menu.item(withTitle: MenuBarText.quitKeepingSessions)?.isHidden = !sessionsSurviveQuit()
        menu.item(withTitle: UpdateText.updateAvailable)?.isHidden = !updateAvailable()
    }

    /// "N sessions running" (disabled), Open Armadale, Settings…, Update
    /// Available… (hidden unless an update waits to be shown), a
    /// separator, Quit, Keep Sessions Running (hidden unless sessions
    /// survive a quit), End Sessions and Quit.
    static func makeMenu(
        target: AnyObject, actions: Actions, running: Int, sessionsSurviveQuit: Bool, updateAvailable: Bool
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let count = NSMenuItem(title: MenuBarText.runningLine(running), action: nil, keyEquivalent: "")
        count.isEnabled = false
        menu.addItem(count)
        func add(_ title: String, _ action: Selector) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = target
            menu.addItem(entry)
        }
        add(MenuBarText.open, actions.open)
        add(MenuBarText.settings, actions.settings)
        add(UpdateText.updateAvailable, actions.showUpdate)
        menu.items.last?.isHidden = !updateAvailable
        menu.addItem(.separator())
        add(MenuBarText.quitKeepingSessions, actions.quitKeepingSessions)
        menu.items.last?.isHidden = !sessionsSurviveQuit
        add(MenuBarText.endSessionsAndQuit, actions.endSessionsAndQuit)
        return menu
    }
}
