import SwiftUI

/// The status glyph of a tab (tab bar and sidebar): running, working,
/// pending, ended, disconnected, unavailable, or ◐ attention. A tab with no session
/// (only empty panes, showing the New Session chooser) has none: `nil`
/// keeps the glyph's place empty.
struct StatusGlyph: View {
    /// The glyph's fixed width, which the pane header's text width rule
    /// (``PaneCardStyle``) counts.
    nonisolated static let width: CGFloat = 12
    let status: SessionStatus?

    var body: some View {
        if let status {
            Image(systemName: Self.symbol(status))
                .font(.system(size: Self.size(status), weight: .semibold))
                .foregroundStyle(Self.color(status))
                .frame(width: Self.width)
                .help(Self.help(status))
                .accessibilityLabel(Self.help(status))
        } else {
            Color.clear
                .frame(width: 12, height: 1)
                .accessibilityHidden(true)
        }
    }

    private static func symbol(_ status: SessionStatus) -> String {
        switch status {
        case .running: "circle.fill"
        case .working: "circle.inset.filled"
        case .pending: "circle.dotted"
        case .ended: "circle"
        case .disconnected: "exclamationmark.triangle.fill"
        case .unavailable: "exclamationmark.triangle"
        case .attention: "circle.lefthalf.filled"
        }
    }

    private static func size(_ status: SessionStatus) -> CGFloat {
        switch status {
        case .running, .pending, .ended: 7
        case .attention, .working: 8
        case .disconnected, .unavailable: 9
        }
    }

    private static func color(_ status: SessionStatus) -> Color {
        switch status {
        case .running: .green
        case .working: .blue
        case .pending, .ended: .secondary
        case .disconnected: .orange
        case .unavailable: .yellow
        case .attention: StatusGlyph.attentionColor
        }
    }

    private static func help(_ status: SessionStatus) -> String {
        switch status {
        case .running: "Running"
        case .working: "Working"
        case .pending: "Starting"
        case .ended: "Ended"
        case .disconnected: "Disconnected"
        case .unavailable: "Unavailable"
        case .attention: "Needs attention"
        }
    }

    /// The colour of attention: the glyph, the tab highlight, the sidebar
    /// counts.
    static let attentionColor = Color.purple
}

/// A tab's recording dot (DESIGN §8, "Recording a pane"), 6 pt, while any
/// of the tab's panes is being recorded: in the sidebar's tab row it
/// pulses, in step with every other recording dot (``PulsingDot``); in the
/// tab bar it is steady and shows only while the window's sidebar is
/// hidden (``TabBarStyle/showsRecordingDot(isRecording:isSidebarShowing:)``).
/// Not a status: it stands beside the glyph and takes no part in its
/// precedence. Its accessibility label, "Recording", joins the row's.
struct RecordingDot: View {
    nonisolated static let size: CGFloat = 6
    var pulses = false

    var body: some View {
        Group {
            if pulses {
                PulsingDot(diameter: Self.size)
            } else {
                Circle().fill(Color(nsColor: .systemRed))
            }
        }
        .frame(width: Self.size, height: Self.size)
        .help("Recording")
        .accessibilityElement()
        .accessibilityLabel("Recording")
    }
}

/// The number of panes needing attention, as a small capsule (sidebar tab
/// group and workspace rows). Nothing when zero.
struct AttentionCount: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 16, minHeight: 14)
                .background(StatusGlyph.attentionColor, in: Capsule())
                .help(count == 1 ? "1 pane needs attention" : "\(count) panes need attention")
                .accessibilityLabel(count == 1 ? "1 pane needs attention" : "\(count) panes need attention")
        }
    }
}
