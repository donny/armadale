import CoreGraphics

/// What a terminal showed at one moment (``TerminalSurface/screenCapture()``):
/// the bytes that draw it on a fresh terminal of the same grid size. A
/// colour the program took from the palette is still a palette colour here,
/// which is what lets any theme be put on it.
public struct ScreenCapture: Sendable, Hashable {
    public var columns: Int
    public var rows: Int
    /// The row the cursor is on; `nil` when that is not on view (the user
    /// has scrolled back).
    public var cursorRow: Int?
    public var bytes: [UInt8]

    public init(columns: Int, rows: Int, cursorRow: Int? = nil, bytes: [UInt8]) {
        self.columns = columns
        self.rows = rows
        self.cursorRow = cursorRow
        self.bytes = bytes
    }
}

/// Draws ``ScreenCapture``s as pictures in any theme, on a terminal of its
/// own that is never on screen, so the terminal captured is left alone.
/// The last one is kept: the same capture in another theme only recolours it.
@MainActor
public final class ScreenImageRenderer {
    private let factory: SurfaceFactory
    private var drawn: (capture: ScreenCapture, appearance: TerminalAppearance, surface: any TerminalSurface)?

    public init(factory: SurfaceFactory) {
        self.factory = factory
    }

    /// `capture` with `appearance`, `scale` pixels to a point.
    public func image(of capture: ScreenCapture, appearance: TerminalAppearance, pixelsPerPoint scale: Double) -> CGImage? {
        surface(showing: capture, appearance: appearance).image(pixelsPerPoint: scale)
    }

    /// The size of `capture` in points at `appearance`'s font.
    public func size(of capture: ScreenCapture, appearance: TerminalAppearance) -> CGSize {
        let grid = surface(showing: capture, appearance: appearance).gridSize
        return CGSize(width: Double(grid.columns) * grid.cellWidth, height: Double(grid.rows) * grid.cellHeight)
    }

    private func surface(showing capture: ScreenCapture, appearance: TerminalAppearance) -> any TerminalSurface {
        // Another font or cursor starts over: a font change resets the
        // terminal, and a program's cursor style must not outlive its capture.
        if let drawn, drawn.capture == capture, drawn.appearance.fontName == appearance.fontName,
           drawn.appearance.fontSize == appearance.fontSize, drawn.appearance.cursor == appearance.cursor {
            if drawn.appearance != appearance {
                drawn.surface.apply(appearance)
                self.drawn?.appearance = appearance
            }
            return drawn.surface
        }
        let surface = factory.makeSurface(appearance: appearance)
        surface.setGridSize(columns: capture.columns, rows: capture.rows)
        surface.feed(capture.bytes[...])
        drawn = (capture, appearance, surface)
        return surface
    }
}
