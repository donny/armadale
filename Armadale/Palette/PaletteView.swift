import SwiftUI

/// The command palette: a search field over a list. The field keeps the
/// keyboard; the arrow keys, Return and Escape reach the list through
/// ``PalettePanel``.
struct PaletteView: View {
    @Bindable var model: PaletteModel
    @FocusState private var isFieldFocused: Bool

    static let width: CGFloat = 640
    static let maximumListHeight: CGFloat = 380
    private static let radius: CGFloat = 22

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search sessions, tabs and commands", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20))
                    .focused($isFieldFocused)
                    .accessibilityLabel("Command palette")
            }
            .padding(.horizontal, 20)
            .frame(height: 56)
            Divider()
            if model.rows.isEmpty {
                Text("No matches")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                list
            }
        }
        .frame(width: Self.width)
        .glassEffect(.regular, in: .rect(cornerRadius: Self.radius))
        .clipShape(.rect(cornerRadius: Self.radius))
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { isFieldFocused = true }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                        VStack(alignment: .leading, spacing: 0) {
                            if let heading = row.heading {
                                Text(heading)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.top, index == 0 ? 4 : 12)
                                    .padding(.bottom, 4)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            PaletteRowView(row: row, isSelected: index == model.selection)
                                .onContinuousHover { phase in
                                    if case .active = phase { pointerMoved(over: index) }
                                }
                                .onTapGesture {
                                    model.select(index)
                                    model.chooseSelected()
                                }
                                .accessibilityAction { model.select(index); model.chooseSelected() }
                        }
                        .id(row.id)
                    }
                }
                .padding(8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.maximumListHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.selection) { reveal(with: proxy) }
            .onChange(of: model.query) { reveal(with: proxy) }
        }
    }

    private func reveal(with proxy: ScrollViewProxy) {
        guard let row = model.selectedRow else { return }
        proxy.scrollTo(row.id)
        // The field keeps the focus, so VoiceOver is told what is selected.
        AccessibilityNotification.Announcement(row.item.title).post()
    }

    @State private var pointer = NSEvent.mouseLocation

    /// Rows also slide under a pointer that is at rest when the arrow keys
    /// scroll the list; only a moved pointer selects.
    private func pointerMoved(over index: Int) {
        let location = NSEvent.mouseLocation
        guard location != pointer else { return }
        pointer = location
        model.select(index)
    }
}

private struct PaletteRowView: View {
    let row: PaletteModel.Row
    let isSelected: Bool
    /// A selected list row's own pair of colours. The accent colour itself
    /// is too light for white text when it is yellow.
    private static let selectedFill = Color(nsColor: .selectedContentBackgroundColor)
    private static let selectedText = Color(nsColor: .alternateSelectedControlTextColor)

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: row.item.symbol)
                .font(.system(size: 14))
                .foregroundStyle(isSelected ? AnyShapeStyle(Self.selectedText) : AnyShapeStyle(.secondary))
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .layoutPriority(1)
            if !row.item.detail.isEmpty {
                Text(row.item.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? AnyShapeStyle(Self.selectedText.opacity(0.8)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let status = row.item.status {
                StatusGlyph(status: status)
                    .padding(3)
                    .background(isSelected ? AnyShapeStyle(.background) : AnyShapeStyle(.clear), in: Circle())
            }
            if !row.item.shortcut.isEmpty {
                Text(row.item.shortcut)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(isSelected ? AnyShapeStyle(Self.selectedText.opacity(0.85)) : AnyShapeStyle(.secondary))
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(isSelected ? AnyShapeStyle(Self.selectedText) : AnyShapeStyle(.primary))
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(isSelected ? AnyShapeStyle(Self.selectedFill) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// The title with the matched characters in bold.
    private var title: AttributedString {
        var text = AttributedString(row.item.title)
        for offset in row.matched {
            let start = text.characters.index(text.startIndex, offsetBy: offset)
            text[start..<text.characters.index(after: start)].font = .system(size: 14, weight: .bold)
        }
        return text
    }
}
