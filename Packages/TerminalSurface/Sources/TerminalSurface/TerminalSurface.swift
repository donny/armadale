import AppKit

/// A terminal renderer. Armadale owns the process and PTY; a surface only
/// turns bytes into pixels and user input into bytes, so renderers can be
/// swapped without touching sessions or layout.
///
/// Surfaces are main-actor confined. Their `view` is reparented (never
/// recreated) when tabs switch or panes move. Mouse events are the
/// renderer's own: the host adds no click rules of its own, so a program
/// that asked for the mouse sees every button and modifier (DESIGN §8,
/// "Pane context menu").
@MainActor
public protocol TerminalSurface: AnyObject {
    /// The view to embed in a pane.
    var view: NSView { get }
    /// Receives input, size, title and notification events. Held weakly.
    var delegate: (any TerminalSurfaceDelegate)? { get set }
    /// Current grid size in cells and cell size in points.
    var gridSize: GridSize { get }
    /// Sizes the grid to `columns` × `rows` cells, in a window or not, by
    /// giving `view` the size that holds exactly that grid at the current
    /// font (so a later layout at the same size changes nothing). Reported
    /// through ``TerminalSurfaceDelegate/surface(_:didResize:)`` like any
    /// other change, only when the grid differs. Used to attach a session
    /// whose pane is not on screen at the size its program already has
    /// (DESIGN §4, "Restore at launch").
    func setGridSize(columns: Int, rows: Int)
    /// Feeds process output to the screen.
    func feed(_ bytes: ArraySlice<UInt8>)
    /// Applies font, colours and cursor.
    func apply(_ appearance: TerminalAppearance)
    /// Discards scrollback, keeping the visible screen.
    func clearScrollback()
    /// Scrolls the viewport to the live bottom.
    func scrollToBottom()
    /// Finds and selects the next or previous match of `query`.
    func find(_ query: String, direction: FindDirection)
    /// The selected text, if any.
    var selectedText: String? { get }
    /// Bytes that, fed to a fresh terminal of the same grid size, reproduce
    /// what this one shows now on its live screen (scrolled to the bottom
    /// first, should the user have scrolled back): the text with its
    /// colours and attributes (wide characters, emoji and combining marks
    /// included), whether the alternate screen is active, the cursor's
    /// position and visibility and, where the renderer can tell, the
    /// scroll region, origin and wraparound modes and the current pen.
    /// Scrollback is not included. A recording of the pane starts with it,
    /// so a program that redraws by moving the cursor relative to what is
    /// on screen plays back right (DESIGN §5, §7). Anything the renderer
    /// answers to its own status queries while taking it never reaches the
    /// program.
    func screenSnapshot() -> [UInt8]
    /// What is on view now, as content rather than pixels, so that it can
    /// be drawn in any theme (``ScreenImageRenderer``). Taken without
    /// disturbing the terminal: at any moment, also in the middle of the
    /// program's output, with nothing scrolled and the program told
    /// nothing. `nil` when there is nothing to read just now (a program is
    /// half way through a synchronized frame).
    func screenCapture() -> ScreenCapture?
    /// A picture of the grid as it is drawn now, `scale` pixels to a point,
    /// the cursor as in a focused terminal. For a surface in no window
    /// (``ScreenImageRenderer`` makes one); `nil` if it cannot be made.
    func image(pixelsPerPoint scale: Double) -> CGImage?
}

extension TerminalSurface {
    public func screenCapture() -> ScreenCapture? { nil }
    public func image(pixelsPerPoint scale: Double) -> CGImage? { nil }
}

/// The text cursor's visibility, set the way a program sets it: DECTCEM
/// (`ESC [ ? 25 l` hides, `ESC [ ? 25 h` shows), fed to the screen like
/// output, so every renderer understands it. The host hides a dead
/// terminal's cursor under a placeholder and shows it again once the
/// terminal is live (DESIGN §4, "Ended").
public enum TerminalCursorVisibility {
    /// `ESC [ ? 2 5 l`.
    public static let hideSequence: [UInt8] = [0x1B, 0x5B, 0x3F, 0x32, 0x35, 0x6C]
    /// `ESC [ ? 2 5 h`.
    public static let showSequence: [UInt8] = [0x1B, 0x5B, 0x3F, 0x32, 0x35, 0x68]
}

extension TerminalSurface {
    /// Shows or hides the text cursor by feeding the DECTCEM sequence
    /// (``TerminalCursorVisibility``); a program's later output may change
    /// it again, as it would on any terminal.
    public func setCursorVisible(_ visible: Bool) {
        feed((visible ? TerminalCursorVisibility.showSequence : TerminalCursorVisibility.hideSequence)[...])
    }
}

/// Events emitted by a ``TerminalSurface``. All calls arrive on the main actor.
@MainActor
public protocol TerminalSurfaceDelegate: AnyObject {
    /// The user typed or pasted; write `bytes` to the process.
    func surface(_ surface: any TerminalSurface, didInput bytes: [UInt8])
    /// The grid changed size; resize the PTY.
    func surface(_ surface: any TerminalSurface, didResize size: GridSize)
    /// The program set the window title (OSC 0/2).
    func surface(_ surface: any TerminalSurface, didSetTitle title: String)
    /// The program reported its working directory (OSC 7).
    func surface(_ surface: any TerminalSurface, didChangeDirectory url: URL)
    /// The program rang the bell (BEL).
    func surfaceDidRingBell(_ surface: any TerminalSurface)
    /// The program asked to use the clipboard (OSC 52).
    func surface(_ surface: any TerminalSurface, didRequestClipboard op: ClipboardOp)
    /// The program posted a desktop notification (OSC 9 / OSC 777).
    func surface(_ surface: any TerminalSurface, didReceiveNotification title: String, body: String)
    /// The program reported its progress (OSC 9;4).
    func surface(_ surface: any TerminalSurface, didReportProgress report: TerminalProgress.Report)
    /// The user activated a link (an OSC 8 hyperlink or a detected URL).
    /// `link` is untrusted text from the program, usually but not always a
    /// URL; the host decides whether and how to open it. Surfaces never open
    /// links themselves.
    func surface(_ surface: any TerminalSurface, didActivateLink link: String)
}

extension TerminalSurfaceDelegate {
    public func surface(_ surface: any TerminalSurface, didReportProgress report: TerminalProgress.Report) {}
}

/// A terminal's size in cells, plus the size of one cell in points.
public struct GridSize: Sendable, Hashable, Codable, CustomStringConvertible {
    public var columns: Int
    public var rows: Int
    /// Width of one cell in points, exactly as the renderer lays it out
    /// (not rounded), so `columns * cellWidth` never exceeds the text area.
    public var cellWidth: Double
    /// Height of one cell in points, including line spacing.
    public var cellHeight: Double

    public init(columns: Int, rows: Int, cellWidth: Double = 0, cellHeight: Double = 0) {
        self.columns = columns
        self.rows = rows
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
    }

    public var description: String { "\(columns)x\(rows)" }
}

/// Search direction for ``TerminalSurface/find(_:direction:)``.
public enum FindDirection: Sendable, Hashable {
    case next
    case previous
}

/// A clipboard request from the program (OSC 52).
public enum ClipboardOp: Sendable, Hashable {
    /// Put `text` on the clipboard. The host decides whether to allow it.
    case write(String)
    /// The program asked to read the clipboard. Surfaces currently deny the
    /// read and report it so the host can surface the request to the user.
    case readRequested
}
