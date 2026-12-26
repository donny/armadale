import ArmadaleCore
import Observation

/// The command palette's state: what is typed, what is listed and which row
/// is selected.
@MainActor
@Observable
final class PaletteModel {
    /// One row: an item, and the characters of its title that were matched.
    struct Row: Identifiable {
        var item: PaletteItem
        var matched: [Int] = []
        /// Set on the first row of a section (only while nothing is typed).
        var heading: String?
        var id: String { "\(heading == nil ? "" : "h.")\(item.section.rawValue).\(item.id)" }
    }

    /// How many recent choices are listed.
    static let recentLimit = 5
    /// The sections listed while nothing is typed. The rest is found by
    /// typing; listing every command would bury the sessions.
    private static let browseSections: [PaletteItem.Section] = [.recent, .session, .workspace, .favorite, .command]

    var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    private(set) var rows: [Row] = []
    private(set) var selection = 0

    @ObservationIgnored private let items: [PaletteItem]
    @ObservationIgnored private let recents: [String]
    /// Runs the chosen item (the panel closes first).
    @ObservationIgnored var onChoose: (PaletteItem) -> Void = { _ in }

    init(items: [PaletteItem], recents: [String]) {
        self.items = items
        self.recents = recents
        refresh()
    }

    var selectedRow: Row? { rows.indices.contains(selection) ? rows[selection] : nil }

    private func refresh() {
        selection = 0
        let typed = query.trimmingCharacters(in: .whitespaces)
        guard typed.isEmpty else {
            let hits = FuzzyRanking.rank(
                typed, in: items.map { ($0.title, [$0.detail] + $0.keywords) })
            rows = hits.map { Row(item: items[$0.index], matched: $0.titleOffsets) }
            return
        }
        let recent = recents.prefix(Self.recentLimit).compactMap { id in items.first { $0.id == id } }.map { item in
            var item = item
            item.section = .recent
            return item
        }
        rows = Self.browseSections.flatMap { section -> [Row] in
            let listed = section == .recent ? recent : items.filter { $0.section == section }
            return listed.enumerated().map { Row(item: $1, heading: $0 == 0 ? section.title : nil) }
        }
    }

    /// Moves the selection, going round at the ends.
    func moveSelection(by offset: Int) {
        guard !rows.isEmpty else { return }
        selection = ((selection + offset) % rows.count + rows.count) % rows.count
    }

    /// Moves by a page, stopping at the ends.
    func pageSelection(by offset: Int) {
        guard !rows.isEmpty else { return }
        selection = min(max(selection + offset, 0), rows.count - 1)
    }

    func select(_ index: Int) {
        if rows.indices.contains(index) { selection = index }
    }

    func chooseSelected() {
        guard let row = selectedRow else { return }
        onChoose(row.item)
    }

    /// `recents` with `id` in front, once, no longer than is ever listed.
    static func recents(_ recents: [String], adding id: String) -> [String] {
        Array(([id] + recents.filter { $0 != id }).prefix(recentLimit * 4))
    }
}
