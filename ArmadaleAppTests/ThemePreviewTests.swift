import AppKit
import ArmadaleCore
import ArmadaleSessions
import TerminalSurface
import Testing

/// Seeing a theme on the pane before choosing it (DESIGN §8, "Pane context
/// menu", *Preview*, and "Settings").
@Suite("Theme previews")
@MainActor
struct ThemePreviewTests {
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<80 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    /// A menu item in no menu; the tests call the delegate method themselves.
    private func item(_ themeID: String?) -> NSMenuItem {
        let item = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        item.representedObject = themeID
        return item
    }

    @Test func theMenuReportsWhatIsHighlighted() async {
        var reported: [ThemeHighlight] = []
        let menu = ThemeMenu(title: "Theme") { reported.append($0) }
        menu.menu(menu, willHighlight: item("builtin.nord"))
        menu.menu(menu, willHighlight: item(nil))
        #expect(reported == [.theme("builtin.nord"), .theme(nil)])

        // Crossing a separator reports nothing.
        menu.menu(menu, willHighlight: .separator())
        menu.menu(menu, willHighlight: item("builtin.dracula"))
        try? await Task.sleep(for: ThemeMenu.endDelay * 3)
        #expect(reported == [.theme("builtin.nord"), .theme(nil), .theme("builtin.dracula")])

        menu.menuDidClose(menu)
        #expect(reported.last != ThemeHighlight.none, "not before a chosen item's action has run")
        #expect(await eventually { reported.last == ThemeHighlight.none })
    }

    @Test func aHighlightedThemeIsAPictureOverAnUntouchedTerminal() throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let (pane, surface) = makeCountingPane(settings: settings)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        pane.layoutSubtreeIfNeeded()
        surface.feed(Array("hello".utf8)[...])
        let applied = surface.applied.count
        let own = pane.layer?.backgroundColor

        pane.previewTheme(.theme("builtin.dracula"))
        let preview = try #require(pane.terminalPreview)
        #expect(preview.superview === pane && preview.hasPicture)
        #expect(pane.previewedTheme?.name == "Dracula")
        #expect(pane.layer?.backgroundColor != own, "the card is in the theme too")
        #expect(preview.hitTest(.zero) == nil)

        pane.previewTheme(.theme("builtin.nord"))
        #expect(pane.terminalPreview === preview)
        #expect(pane.previewedTheme?.name == "Nord")

        pane.previewTheme(.none)
        #expect(pane.terminalPreview == nil && preview.superview == nil)
        #expect(pane.layer?.backgroundColor == own)
        #expect(surface.applied.count == applied, "the terminal never got a theme")
    }

    /// Choosing changes the pane's theme before the preview ends.
    @Test func aChosenThemeReachesTheTerminalOnceAndThePictureGoes() async throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        settings.preferences.followsSystemAppearance = false
        settings.preferences.themeID = "builtin.nord"
        let (pane, surface) = makeCountingPane(settings: settings)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = pane
        let applied = surface.applied.count
        pane.previewTheme(.theme("builtin.dracula"))
        let preview = try #require(pane.terminalPreview)
        settings.preferences.themeID = "builtin.dracula"
        pane.previewTheme(.none)
        #expect(surface.applied.dropFirst(applied).map(\.theme.name) == ["Dracula"])
        #expect(preview.superview === pane, "until the terminal has redrawn")
        #expect(await eventually { preview.superview == nil })
        try await Task.sleep(for: .milliseconds(100))
        #expect(surface.applied.count == applied + 1)
    }

    /// A program half way through a synchronized frame has no picture yet.
    @Test func thePictureWaitsForAWholeFrame() async throws {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let (pane, surface) = makeCountingPane(settings: settings)
        surface.feed(Array("\u{1b}[?2026h\u{1b}[2J".utf8)[...])
        #expect(surface.screenCapture() == nil)
        pane.previewTheme(.theme("builtin.dracula"))
        #expect(pane.terminalPreview?.hasPicture == false)
        surface.feed(Array("done\u{1b}[?2026l".utf8)[...])
        #expect(await eventually { pane.terminalPreview?.hasPicture == true })
    }

    @Test func theThemeThePaneHasNeedsNoPicture() {
        let settings = AppSettings.forTesting()
        defer { settings.removeTestDefaults() }
        let (pane, _) = makeCountingPane(settings: settings)
        pane.previewTheme(.theme("builtin.dracula"))
        #expect(pane.terminalPreview != nil)
        pane.previewTheme(.theme(nil))
        #expect(pane.terminalPreview == nil && pane.previewedTheme == nil)
    }

    @Test func theSampleShowsTheCursorsRow() {
        func offset(_ row: Int?, height: CGFloat = 400) -> CGFloat {
            SamplePictures.offset(cursorRow: row, rows: 40, height: height, room: 200)
        }
        #expect(offset(0) == 0)
        #expect(offset(18) == 0, "row 18 and the one below end at 200")
        #expect(offset(28) == 100)
        #expect(offset(39) == 200, "never past the end")
        #expect(offset(nil) == 0)
        #expect(offset(39, height: 150) == 0, "all of a small pane is on view")
    }
}
