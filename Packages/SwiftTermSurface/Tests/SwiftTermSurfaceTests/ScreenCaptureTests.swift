import AppKit
import Testing
import TerminalSurface
@testable import SwiftTermSurface

/// ``TerminalSurface/screenCapture()`` and ``ScreenImageRenderer``: a
/// capture disturbs nothing, and is drawn in whatever theme is asked for.
@Suite("Screen capture")
@MainActor
struct ScreenCaptureTests {
    private static let red = TerminalColor(hex: 0xFF0000), blue = TerminalColor(hex: 0x0000FF)
    private static let green = TerminalColor(hex: 0x00FF00)

    private func appearance(background: TerminalColor = red, ansi1: TerminalColor = green) -> TerminalAppearance {
        var ansi = TerminalTheme.defaultANSI
        ansi[1] = ansi1
        return TerminalAppearance(fontName: "Menlo", fontSize: 12, theme: TerminalTheme(
            name: "Test", ansi: ansi, foreground: TerminalColor(hex: 0xFFFFFF), background: background,
            cursor: TerminalColor(hex: 0xFFFF00), selection: background))
    }

    private func surface(_ text: String, columns: Int = 20, rows: Int = 5) -> SwiftTermSurface {
        let surface = SwiftTermSurface(appearance: appearance())
        surface.setGridSize(columns: columns, rows: rows)
        surface.feed(Array(text.utf8)[...])
        return surface
    }

    /// The colour in the middle of a cell.
    private func color(_ image: CGImage, column: Int, row: Int, columns: Int = 20, rows: Int = 5) throws -> TerminalColor {
        let x = Int((Double(column) + 0.5) * Double(image.width) / Double(columns))
        let y = Int((Double(row) + 0.5) * Double(image.height) / Double(rows))
        let data = try #require(image.dataProvider?.data as Data?)
        let pixel = y * image.bytesPerRow + x * 4
        #expect(data[pixel + 3] == 255, "opaque")
        return TerminalColor(red: data[pixel], green: data[pixel + 1], blue: data[pixel + 2])
    }

    private let renderer = ScreenImageRenderer(factory: SwiftTermSurface.factory)

    @Test func aCaptureIsDrawnInTheThemeAskedFor() throws {
        // A cell in palette colour 1, one in a colour of the program's own.
        let capture = try #require(surface("\u{1b}[41m  \u{1b}[48;2;1;2;3m  \u{1b}[0m").screenCapture())
        for (background, ansi1) in [(Self.red, Self.green), (Self.blue, Self.red), (Self.green, Self.blue)] {
            let image = try #require(renderer.image(
                of: capture, appearance: appearance(background: background, ansi1: ansi1), pixelsPerPoint: 2))
            #expect(try color(image, column: 0, row: 0) == ansi1)
            #expect(try color(image, column: 2, row: 0) == TerminalColor(red: 1, green: 2, blue: 3))
            #expect(try color(image, column: 10, row: 3) == background)
            #expect(try color(image, column: 4, row: 0) == TerminalColor(hex: 0xFFFF00), "the cursor, solid")
        }
    }

    @Test func thePictureHasTheGridsSizeAtAnyScale() throws {
        let original = surface("hello")
        let capture = try #require(original.screenCapture())
        let grid = original.gridSize
        #expect(renderer.size(of: capture, appearance: appearance())
            == CGSize(width: 20 * grid.cellWidth, height: 5 * grid.cellHeight))
        for scale in [0.25, 1, 2] {
            let image = try #require(renderer.image(of: capture, appearance: appearance(), pixelsPerPoint: scale))
            #expect(image.width == Int((20 * grid.cellWidth * scale).rounded()))
            #expect(image.height == Int((5 * grid.cellHeight * scale).rounded()))
        }
        #expect(renderer.image(of: capture, appearance: appearance(), pixelsPerPoint: 0) == nil)
    }

    @Test func aCaptureInTheMiddleOfASequenceBreaksNothing() throws {
        let original = surface("ab\u{1b}[4")
        _ = original.screenCapture()
        original.feed(Array("1mc".utf8)[...])
        #expect(original.visibleText().first == "abc")
        let state = try #require(original.screenState())
        #expect(state.cells[0][2].attribute.bg == .ansi256(code: 1))
    }

    @Test func aCaptureLeavesTheViewWhereTheUserScrolledIt() throws {
        let original = surface((0..<30).map { "line \($0)\r\n" }.joined())
        #expect(original.screenCapture()?.cursorRow == 4)
        original.scrollToTop()
        let capture = try #require(original.screenCapture())
        #expect(original.visibleText().first == "line 0")
        #expect(capture.cursorRow == nil)
        let copy = surface("")
        copy.feed(capture.bytes[...])
        #expect(copy.visibleText().prefix(2) == ["line 0", "line 1"])
        #expect(copy.currentModes().cursorVisible == false)
    }

    @Test func aHiddenCursorIsNotDrawn() throws {
        let original = surface("\u{1b}[?25l")
        var capture = try #require(original.screenCapture())
        var image = try #require(renderer.image(of: capture, appearance: appearance(), pixelsPerPoint: 1))
        #expect(try color(image, column: 0, row: 0) == Self.red)
        original.setCursorVisible(true)
        capture = try #require(original.screenCapture())
        image = try #require(renderer.image(of: capture, appearance: appearance(), pixelsPerPoint: 1))
        #expect(try color(image, column: 0, row: 0) == TerminalColor(hex: 0xFFFF00))
    }

    @Test func aSurfaceStillGoesAway() {
        weak var gone: SwiftTermSurface?
        autoreleasepool {
            let made = surface("x")
            _ = made.screenCapture()
            gone = made
        }
        #expect(gone == nil)
    }
}
