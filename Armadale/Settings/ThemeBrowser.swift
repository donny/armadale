import SwiftUI
import TerminalSurface

/// Every theme as a small terminal in its own colours. A click uses it at
/// once in every open pane; the theme under the pointer is reported so that
/// the sample above can show it.
struct ThemeBrowser: View {
    let themes: [ThemeEntry]
    let selectedID: String
    /// Themes made for this appearance come first.
    let isDark: Bool
    let choose: (ThemeEntry) -> Void
    let hover: (ThemeEntry?) -> Void
    let remove: (ThemeEntry) -> Void
    @State private var filter = ""

    /// Beyond this many a filter field is shown.
    static let filterThreshold = 12

    /// Those whose name contains `filter`, the ones made for the appearance
    /// first, otherwise in the catalog's order.
    static func listed(_ themes: [ThemeEntry], filter: String, isDark: Bool) -> [ThemeEntry] {
        let typed = filter.trimmingCharacters(in: .whitespaces)
        let found = typed.isEmpty ? themes : themes.filter { $0.name.localizedStandardContains(typed) }
        return found.filter { $0.isDark == isDark } + found.filter { $0.isDark != isDark }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if themes.count > Self.filterThreshold {
                TextField("Filter Themes", text: $filter, prompt: Text("Filter themes"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: filter) { hover(nil) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                ForEach(Self.listed(themes, filter: filter, isDark: isDark)) { entry in
                    card(entry)
                }
            }
        }
    }

    @ViewBuilder private func card(_ entry: ThemeEntry) -> some View {
        let isSelected = entry.id == selectedID
        let button = Button { choose(entry) } label: {
            VStack(spacing: 5) {
                ThemeSwatch(theme: entry.theme)
                    .overlay {
                        RoundedRectangle(cornerRadius: ThemeSwatch.radius)
                            .strokeBorder(
                                isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator),
                                lineWidth: isSelected ? 2.5 : 1)
                    }
                HStack(spacing: 4) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                    }
                    Text(entry.name).lineLimit(1)
                }
                .font(.callout)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover($0 ? entry : nil) }
        .accessibilityLabel(entry.name)
        .accessibilityValue(entry.isDark ? "Dark" : "Light")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        if entry.isBuiltIn {
            button
        } else {
            button.contextMenu { Button("Remove") { remove(entry) } }
        }
    }
}

/// A theme's card: three lines of code as bars, and its colours.
struct ThemeSwatch: View {
    static let radius: CGFloat = 8
    let theme: TerminalTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            line([(2, 14), (nil, 34)])
            line([(5, 20), (4, 28), (nil, 16)])
            line([(3, 26), (1, 18)])
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ForEach(1..<7, id: \.self) { index in
                    Circle().fill(Color(terminal: theme.ansi[index])).frame(width: 8, height: 8)
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 72)
        .background(Color(terminal: theme.background), in: .rect(cornerRadius: Self.radius))
    }

    /// Bars of an ANSI colour (the foreground for `nil`) and a width.
    private func line(_ bars: [(ansi: Int?, width: CGFloat)]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                Capsule()
                    .fill(Color(terminal: bar.ansi.map { theme.ansi[$0] } ?? theme.foreground))
                    .frame(width: bar.width, height: 4)
            }
        }
    }
}

extension Color {
    init(terminal color: TerminalColor) {
        self.init(
            .sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255)
    }
}
