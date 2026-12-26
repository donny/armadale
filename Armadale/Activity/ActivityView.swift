import ArmadaleCore
import SwiftUI

/// Which row of the Activity list is selected.
@MainActor
@Observable
final class ActivitySelection {
    var session: SessionID?
}

/// The Activity list: every session of every workspace, grouped by what it
/// needs, kept current while it is open.
struct ActivityView: View {
    let model: AppModel
    let registry: SessionRegistry
    let selection: ActivitySelection
    var reveal: (SessionID) -> Void = { _ in }
    /// The list's size, which changes with what is in it.
    var resize: (CGSize) -> Void = { _ in }

    static let width: CGFloat = 380
    private static let maximumHeight: CGFloat = 520

    var body: some View {
        let sections = ActivityList.sections(model: model, registry: registry)
        Group {
            if sections.isEmpty {
                ContentUnavailableView(
                    "No Sessions", systemImage: "terminal", description: Text("Sessions you start appear here."))
                    .frame(height: 180)
            } else {
                list(sections)
            }
        }
        .frame(width: Self.width)
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size) { resize($0) }
    }

    private func list(_ sections: [ActivityList.Section]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        header(section)
                        ForEach(section.entries) { entry in
                            ActivityRow(entry: entry, isSelected: selection.session == entry.id)
                                .id(entry.id)
                                .onHover { if $0 { selection.session = entry.id } }
                                .onTapGesture { reveal(entry.id) }
                                .accessibilityAction { reveal(entry.id) }
                        }
                    }
                }
                .padding(8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.maximumHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selection.session) {
                guard let session = selection.session else { return }
                proxy.scrollTo(session)
            }
        }
    }

    private func header(_ section: ActivityList.Section) -> some View {
        HStack(spacing: 6) {
            Text(section.group.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(section.group == .attention ? AnyShapeStyle(StatusGlyph.attentionColor) : AnyShapeStyle(.secondary))
                .accessibilityAddTraits(.isHeader)
            Text("\(section.entries.count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
            Spacer()
            if section.group == .attention {
                Button("Clear All") { registry.attention?.clearAll() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

private struct ActivityRow: View {
    let entry: ActivityEntry
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            glyph
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let since = entry.since {
                        TimelineView(.everyMinute) { timeline in
                            Text(ActivityList.age(of: since, at: timeline.date))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !entry.note.isEmpty {
                    Text(entry.note)
                        .font(.system(size: 12))
                        .lineLimit(2)
                }
                if let percent = entry.percent {
                    ProgressView(value: Double(percent), total: 100)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
                Text(entry.place)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Shows the pane")
    }

    /// A failure has the status glyph of an ended or a running session, so
    /// it gets a mark of its own here.
    @ViewBuilder private var glyph: some View {
        if entry.group == .failed, entry.status != .disconnected, entry.status != .unavailable {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.red)
                .frame(width: StatusGlyph.width)
                .accessibilityLabel("Failed")
        } else {
            StatusGlyph(status: entry.status)
        }
    }
}
