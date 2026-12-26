import AppKit
import ArmadaleCore
import Observation
import SwiftTermSurface
import TerminalSurface

/// Armadale's settings, typed, kept in a `UserDefaults` domain that is
/// injected (tests pass their own suite). Observable, so panes and the
/// Settings window follow every change at once; every write goes straight
/// to the defaults.
///
/// Profiles are not here: they are part of the model (`state.json`).
@MainActor
@Observable
final class Preferences {
    /// UserDefaults keys. `confirmClosingRunningSession` is the key older
    /// builds stored; it keeps its name. (`defaultProfileID` and
    /// `defaultWorkingDirectory`, written by older builds, are left in the
    /// domain unread: every new pane asks instead, DESIGN §8 "New
    /// sessions".)
    enum Key {
        static let confirmClosingRunningSession = "confirmClosingRunningSession"
        static let fontName = "fontName"
        static let fontSize = "fontSize"
        static let followsSystemAppearance = "themeFollowsSystemAppearance"
        static let themeID = "themeID"
        static let lightThemeID = "lightThemeID"
        static let darkThemeID = "darkThemeID"
        static let cursorShape = "cursorShape"
        static let cursorBlinks = "cursorBlinks"
        static let rendererID = "rendererID"
        static let settingsWindowTopLeft = "settingsWindowTopLeft"
        static let settingsTab = "settingsTab"
        static let notifyOnAttention = "notifyOnAttention"
        static let notifyOnlyForAgents = "notifyOnlyForAgents"
        static let notificationPlaysSound = "notificationPlaysSound"
        static let quitWithRunningSessions = "quitWithRunningSessions"
        static let paletteRecents = "paletteRecents"
    }

    /// Settings › General, "When quitting with running sessions"
    /// (docs/DESIGN.md section 8, "Quitting with running sessions").
    enum QuitWithRunningSessions: String, CaseIterable, Sendable {
        /// Ask every time (the default): keep running in the menu bar, end
        /// the sessions and quit, or cancel.
        case ask
        /// Keep the sessions running and stay in the menu bar, without asking.
        case keepInMenuBar
        /// End every session and quit, without asking.
        case endSessions

        var title: String {
            switch self {
            case .ask: "Ask"
            case .keepInMenuBar: "Keep running in the menu bar"
            case .endSessions: "End sessions"
            }
        }
    }

    static let fontSizeRange: ClosedRange<Double> = 6...48
    static let defaultFontSize: Double = 12
    /// SF Mono when it is installed as a regular font, else Menlo.
    static let defaultFontName = NSFont(name: "SFMono-Regular", size: 12) != nil ? "SFMono-Regular" : "Menlo"

    @ObservationIgnored let defaults: UserDefaults
    /// The suite `defaults` is, if it is not the standard domain.
    @ObservationIgnored let suiteName: String?

    private var storedConfirmClosing: Bool
    private var storedFontName: String
    private var storedFontSize: Double
    private var storedFollowsSystem: Bool
    private var storedThemeID: String
    private var storedLightThemeID: String
    private var storedDarkThemeID: String
    private var storedCursorShape: TerminalCursorStyle.Shape
    private var storedCursorBlinks: Bool
    private var storedRendererID: String
    private var storedNotifyOnAttention: Bool
    private var storedNotifyOnlyForAgents: Bool
    private var storedNotificationPlaysSound: Bool
    private var storedQuitWithRunningSessions: QuitWithRunningSessions

    init(defaults: UserDefaults, suiteName: String? = nil) {
        self.defaults = defaults
        self.suiteName = suiteName
        storedConfirmClosing = defaults.object(forKey: Key.confirmClosingRunningSession) as? Bool ?? true
        storedFontName = defaults.string(forKey: Key.fontName).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultFontName
        storedFontSize = Self.clampFontSize(defaults.object(forKey: Key.fontSize) as? Double ?? Self.defaultFontSize)
        storedFollowsSystem = defaults.object(forKey: Key.followsSystemAppearance) as? Bool ?? true
        storedThemeID = defaults.string(forKey: Key.themeID) ?? ThemeCatalog.defaultDarkID
        storedLightThemeID = defaults.string(forKey: Key.lightThemeID) ?? ThemeCatalog.defaultLightID
        storedDarkThemeID = defaults.string(forKey: Key.darkThemeID) ?? ThemeCatalog.defaultDarkID
        storedCursorShape = defaults.string(forKey: Key.cursorShape).flatMap(TerminalCursorStyle.Shape.init(rawValue:)) ?? .block
        storedCursorBlinks = defaults.object(forKey: Key.cursorBlinks) as? Bool ?? true
        storedRendererID = defaults.string(forKey: Key.rendererID) ?? SwiftTermSurface.rendererID
        storedNotifyOnAttention = defaults.object(forKey: Key.notifyOnAttention) as? Bool ?? true
        storedNotifyOnlyForAgents = defaults.object(forKey: Key.notifyOnlyForAgents) as? Bool ?? true
        storedNotificationPlaysSound = defaults.object(forKey: Key.notificationPlaysSound) as? Bool ?? false
        storedQuitWithRunningSessions = defaults.string(forKey: Key.quitWithRunningSessions)
            .flatMap(QuitWithRunningSessions.init(rawValue:)) ?? .ask
    }

    // MARK: General

    /// Ask before closing a pane, tab or tab group whose process runs.
    var confirmClosingRunningSession: Bool {
        get { storedConfirmClosing }
        set { storedConfirmClosing = newValue; defaults.set(newValue, forKey: Key.confirmClosingRunningSession) }
    }

    /// What quitting does while sessions are running (``QuitDecision``).
    var quitWithRunningSessions: QuitWithRunningSessions {
        get { storedQuitWithRunningSessions }
        set { storedQuitWithRunningSessions = newValue; defaults.set(newValue.rawValue, forKey: Key.quitWithRunningSessions) }
    }

    // MARK: Notifications (DESIGN §10)

    /// Post a desktop notification when a pane nobody is looking at rings
    /// the bell or posts a notification.
    var notifyOnAttention: Bool {
        get { storedNotifyOnAttention }
        set { storedNotifyOnAttention = newValue; defaults.set(newValue, forKey: Key.notifyOnAttention) }
    }

    /// Only for sessions whose profile is an agent (Claude Code, Codex, …).
    var notifyOnlyForAgents: Bool {
        get { storedNotifyOnlyForAgents }
        set { storedNotifyOnlyForAgents = newValue; defaults.set(newValue, forKey: Key.notifyOnlyForAgents) }
    }

    /// Notifications play the default sound.
    var notificationPlaysSound: Bool {
        get { storedNotificationPlaysSound }
        set { storedNotificationPlaysSound = newValue; defaults.set(newValue, forKey: Key.notificationPlaysSound) }
    }

    // MARK: Appearance

    /// PostScript name of the terminal font.
    var fontName: String {
        get { storedFontName }
        set { storedFontName = newValue; defaults.set(newValue, forKey: Key.fontName) }
    }

    /// Terminal font size in points, kept within ``fontSizeRange``.
    var fontSize: Double {
        get { storedFontSize }
        set {
            let size = Self.clampFontSize(newValue)
            storedFontSize = size
            defaults.set(size, forKey: Key.fontSize)
        }
    }

    /// Use ``lightThemeID`` in light mode and ``darkThemeID`` in dark mode,
    /// rather than ``themeID`` always.
    var followsSystemAppearance: Bool {
        get { storedFollowsSystem }
        set { storedFollowsSystem = newValue; defaults.set(newValue, forKey: Key.followsSystemAppearance) }
    }

    var themeID: String {
        get { storedThemeID }
        set { storedThemeID = newValue; defaults.set(newValue, forKey: Key.themeID) }
    }

    var lightThemeID: String {
        get { storedLightThemeID }
        set { storedLightThemeID = newValue; defaults.set(newValue, forKey: Key.lightThemeID) }
    }

    var darkThemeID: String {
        get { storedDarkThemeID }
        set { storedDarkThemeID = newValue; defaults.set(newValue, forKey: Key.darkThemeID) }
    }

    var cursorShape: TerminalCursorStyle.Shape {
        get { storedCursorShape }
        set { storedCursorShape = newValue; defaults.set(newValue.rawValue, forKey: Key.cursorShape) }
    }

    var cursorBlinks: Bool {
        get { storedCursorBlinks }
        set { storedCursorBlinks = newValue; defaults.set(newValue, forKey: Key.cursorBlinks) }
    }

    /// Identifier of the renderer new surfaces are made with
    /// (``SurfaceRegistry``); an unknown one falls back to the default.
    var rendererID: String {
        get { storedRendererID }
        set { storedRendererID = newValue; defaults.set(newValue, forKey: Key.rendererID) }
    }

    /// A theme was removed: every choice naming it goes back to the default
    /// light or dark theme.
    func forgetTheme(_ id: String) {
        let key = id.lowercased()
        if themeID.lowercased() == key { themeID = ThemeCatalog.defaultDarkID }
        if lightThemeID.lowercased() == key { lightThemeID = ThemeCatalog.defaultLightID }
        if darkThemeID.lowercased() == key { darkThemeID = ThemeCatalog.defaultDarkID }
    }

    /// The theme in use for the given system appearance.
    func themeID(isDark: Bool) -> String {
        guard followsSystemAppearance else { return themeID }
        return isDark ? darkThemeID : lightThemeID
    }

    /// Uses `id` where ``themeID(isDark:)`` is read.
    func setTheme(_ id: String, isDark: Bool) {
        guard followsSystemAppearance else { return themeID = id }
        if isDark { darkThemeID = id } else { lightThemeID = id }
    }

    /// Everything the terminal appearance depends on, for observing.
    var appearanceInputs: AppearanceInputs {
        AppearanceInputs(
            fontName: fontName, fontSize: fontSize, followsSystemAppearance: followsSystemAppearance,
            themeID: themeID, lightThemeID: lightThemeID, darkThemeID: darkThemeID,
            cursor: TerminalCursorStyle(shape: cursorShape, blinks: cursorBlinks))
    }

    struct AppearanceInputs: Hashable, Sendable {
        var fontName: String
        var fontSize: Double
        var followsSystemAppearance: Bool
        var themeID: String
        var lightThemeID: String
        var darkThemeID: String
        var cursor: TerminalCursorStyle
    }

    // MARK: Font size (⌘= / ⌘- / ⌘0)

    func increaseFontSize() { fontSize += 1 }
    func decreaseFontSize() { fontSize -= 1 }
    func resetFontSize() { fontSize = Self.defaultFontSize }
    var canIncreaseFontSize: Bool { fontSize < Self.fontSizeRange.upperBound }
    var canDecreaseFontSize: Bool { fontSize > Self.fontSizeRange.lowerBound }

    private static func clampFontSize(_ size: Double) -> Double {
        guard size.isFinite else { return defaultFontSize }
        return min(max(size.rounded(), fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    // MARK: Settings window

    /// Top-left corner of the Settings window (`NSStringFromPoint`).
    var settingsWindowTopLeft: NSPoint? {
        get { defaults.string(forKey: Key.settingsWindowTopLeft).map(NSPointFromString) }
        set { defaults.set(newValue.map(NSStringFromPoint), forKey: Key.settingsWindowTopLeft) }
    }

    /// The Settings tab last shown.
    var settingsTab: String? {
        get { defaults.string(forKey: Key.settingsTab) }
        set { defaults.set(newValue, forKey: Key.settingsTab) }
    }

    // MARK: Command palette

    /// The identifiers of the palette's items chosen last, newest first.
    var paletteRecents: [String] {
        get { defaults.stringArray(forKey: Key.paletteRecents) ?? [] }
        set { defaults.set(newValue, forKey: Key.paletteRecents) }
    }

    // MARK: Domain

    /// Environment variable naming the UserDefaults suite to use instead of
    /// the app's own domain (tests, debugging). `-ArmadaleDefaultsSuite
    /// <name>` on the command line does the same.
    nonisolated static let suiteVariable = "ARMADALE_DEFAULTS_SUITE"
    nonisolated static let suiteArgument = "-ArmadaleDefaultsSuite"

    /// The suite named by ``suiteVariable`` or ``suiteArgument``, if any.
    nonisolated static func suiteName(environment: [String: String], arguments: [String]) -> String? {
        if let name = environment[suiteVariable], !name.isEmpty { return name }
        if let index = arguments.firstIndex(of: suiteArgument), arguments.indices.contains(index + 1) {
            let name = arguments[index + 1]
            return name.isEmpty ? nil : name
        }
        return nil
    }

    /// The app's preferences: in the suite named by ``suiteVariable`` or
    /// ``suiteArgument`` when one is given, else in the standard domain.
    static func forApp(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Preferences {
        guard let name = suiteName(environment: environment, arguments: arguments) else {
            return Preferences(defaults: .standard)
        }
        guard let suite = UserDefaults(suiteName: name) else {
            NSLog("Armadale: cannot use defaults suite %@; using the standard domain", name)
            return Preferences(defaults: .standard)
        }
        return Preferences(defaults: suite, suiteName: name)
    }

    /// The app's preferences.
    static let shared = Preferences.forApp()
}
