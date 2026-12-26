import ArmadaleCore
import SwiftUI
import TerminalSurface

/// The Pane Overview: every pane as a picture of its terminal, as App Exposé
/// shows an app's windows.
struct PaneOverviewView: View {
    @Bindable var model: PaneOverviewModel
    var reveal: (SessionID) -> Void = { _ in }
    var close: () -> Void = {}
    /// The columns shown, which the arrow keys go by.
    var columnsChanged: (Int) -> Void = { _ in }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var pointer = NSEvent.mouseLocation

    var body: some View {
        let sections = model.sections
        GeometryReader { geometry in
            let layout = PaneOverviewLayout.fitting(
                geometry.size, counts: sections.map(\.entries.count), hasHeadings: sections.count > 1)
            Group {
                if sections.isEmpty {
                    ContentUnavailableView(
                        "No Sessions", systemImage: "terminal", description: Text("Sessions you start appear here."))
                } else {
                    grid(sections, layout: layout, size: geometry.size)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: layout.columns, initial: true) { columnsChanged(layout.columns) }
            .onChange(of: Drawing(room: layout.card, scale: displayScale, isDark: colorScheme == .dark), initial: true) { _, new in
                model.show(room: new.room, backingScale: new.scale, isDark: new.isDark)
            }
        }
        .coordinateSpace(.named(Self.space))
        .background { Color.clear.contentShape(.rect).onTapGesture(perform: close) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pane Overview")
        .accessibilityAction(.escape, close)
    }

    /// The whole overview's coordinates.
    nonisolated static let space = "overview"

    /// What every picture depends on, apart from its pane.
    private struct Drawing: Equatable {
        var room: CGSize
        var scale: CGFloat
        var isDark: Bool
    }

    private func grid(_ sections: [PaneOverviewModel.Section], layout: PaneOverviewLayout, size: CGSize) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .center, spacing: PaneOverviewLayout.spacing) {
                    ForEach(sections) { section in
                        VStack(spacing: 0) {
                            if sections.count > 1 {
                                Text(section.name)
                                    .font(.headline)
                                    .foregroundStyle(.secondary)
                                    .frame(height: PaneOverviewLayout.headingHeight, alignment: .top)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            rows(section.entries, layout: layout)
                        }
                    }
                }
                .padding(PaneOverviewLayout.margin)
                .frame(maxWidth: .infinity, minHeight: size.height)
                // What lies between the cards is the background too.
                .background { Color.clear.contentShape(.rect).onTapGesture(perform: close) }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
                if let selection = model.selection { proxy.scrollTo(selection) }
            }
            .onChange(of: model.keyboardSelections) {
                guard let selection = model.selection else { return }
                proxy.scrollTo(selection)
                // The overview has the keyboard, not the card, so VoiceOver
                // is told what is selected.
                let title = sections.flatMap(\.entries).first { $0.id == selection }?.title
                if let title { AccessibilityNotification.Announcement(title).post() }
            }
        }
    }

    private func rows(_ entries: [PaneOverviewEntry], layout: PaneOverviewLayout) -> some View {
        VStack(spacing: PaneOverviewLayout.spacing) {
            ForEach(Array(stride(from: 0, to: entries.count, by: layout.columns)), id: \.self) { start in
                HStack(spacing: PaneOverviewLayout.spacing) {
                    ForEach(entries[start..<min(start + layout.columns, entries.count)]) { entry in
                        PaneOverviewCard(
                            entry: entry, picture: model.pictures[entry.id], room: layout.card,
                            isSelected: model.selection == entry.id, isInFlight: model.inFlight.contains(entry.id),
                            moved: { model.cardFrames[entry.id] = $0 })
                            .id(entry.id)
                            .onContinuousHover { phase in
                                if case .active = phase { pointerMoved(over: entry.id) }
                            }
                            .onTapGesture { reveal(entry.id) }
                            .accessibilityAction { reveal(entry.id) }
                    }
                }
            }
        }
    }

    /// Cards also come up under, or scroll under, a pointer that is at rest;
    /// only a moved pointer selects.
    private func pointerMoved(over id: SessionID) {
        let location = NSEvent.mouseLocation
        guard location != pointer else { return }
        pointer = location
        model.selection = id
    }
}

private struct PaneOverviewCard: View {
    let entry: PaneOverviewEntry
    let picture: PaneOverviewModel.Picture?
    let room: CGSize
    let isSelected: Bool
    let isInFlight: Bool
    /// Where the picture's room is, in ``PaneOverviewView/space``.
    let moved: (CGRect) -> Void

    private static let radius = PaneOverviewLayout.cornerRadius

    var body: some View {
        VStack(spacing: 0) {
            thumbnail
                .overlay {
                    RoundedRectangle(cornerRadius: Self.radius)
                        .strokeBorder(.separator, lineWidth: 1)
                }
                .overlay {
                    // Outside the picture, as App Exposé's.
                    RoundedRectangle(cornerRadius: Self.radius + 4)
                        .strokeBorder(Color.accentColor, lineWidth: 4)
                        .padding(-5)
                        .opacity(isSelected ? 1 : 0)
                }
                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                .opacity(isInFlight ? 0 : 1)
                .frame(width: room.width, height: room.height)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PaneOverviewView.space)) } action: { moved($0) }
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    StatusGlyph(status: entry.status)
                    Text(entry.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(entry.place)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(width: room.width, height: PaneOverviewLayout.captionHeight, alignment: .bottom)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Shows the pane")
    }

    @ViewBuilder private var thumbnail: some View {
        if let picture {
            Image(decorative: picture.image, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .padding(PaneOverviewLayout.picturePadding)
                .background(Color(terminal: picture.background))
                .clipShape(.rect(cornerRadius: Self.radius))
        } else {
            RoundedRectangle(cornerRadius: Self.radius)
                .fill(.quaternary)
                .overlay {
                    Image(systemName: "terminal")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
        }
    }
}
