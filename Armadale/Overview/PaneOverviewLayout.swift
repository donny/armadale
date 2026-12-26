import ArmadaleCore
import CoreGraphics

/// The Pane Overview's grid: how large the pictures are and where the arrow
/// keys go. Pure, so it is tested without a window.
struct PaneOverviewLayout: Equatable {
    var columns: Int
    /// The picture's area; the caption is below it.
    var card: CGSize

    static let spacing: CGFloat = 24
    static let margin: CGFloat = 28
    static let captionHeight: CGFloat = 40
    static let headingHeight: CGFloat = 34
    /// Below this a picture says nothing; the grid scrolls instead.
    static let minimumCardWidth: CGFloat = 200
    static let maximumCardWidth: CGFloat = 520
    /// Around the picture inside its thumbnail.
    static let picturePadding: CGFloat = 4
    static let cornerRadius: CGFloat = 8
    /// Height over width, about a pane's.
    static let aspect: CGFloat = 0.64

    /// The largest cards with which every section fits in `size`; when even
    /// the smallest do not, as many columns as fit, to scroll. `counts` are the cards of each section.
    static func fitting(_ size: CGSize, counts: [Int], hasHeadings: Bool) -> PaneOverviewLayout {
        let width = max(size.width - 2 * margin, minimumCardWidth)
        let most = max(Int((width + spacing) / (minimumCardWidth + spacing)), 1)
        func layout(_ columns: Int, width: CGFloat) -> PaneOverviewLayout {
            PaneOverviewLayout(
                columns: columns, card: CGSize(width: width.rounded(.down), height: (width * aspect).rounded(.down)))
        }
        func across(_ columns: Int) -> CGFloat {
            min((width - CGFloat(columns - 1) * spacing) / CGFloat(columns), maximumCardWidth)
        }
        var best: PaneOverviewLayout?
        for columns in 1...most {
            let rows = counts.reduce(0) { $0 + ($1 + columns - 1) / columns }
            // What is left of the height for the pictures themselves.
            let bare = PaneOverviewLayout(columns: columns, card: .zero).height(counts: counts, hasHeadings: hasHeadings)
            let card = min(across(columns), (size.height - bare) / CGFloat(max(rows, 1)) / aspect)
            if card >= max(minimumCardWidth, (best?.card.width ?? 0) + 1) { best = layout(columns, width: card) }
        }
        return best ?? layout(most, width: across(most))
    }

    /// The thumbnail in the room a card has: a picture of `size` as large as
    /// fits, centered, with the padding around it.
    static func thumbnail(of size: CGSize, in room: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return room }
        let padding = 2 * picturePadding
        let scale = min((room.width - padding) / size.width, (room.height - padding) / size.height)
        let (width, height) = (size.width * scale + padding, size.height * scale + padding)
        return CGRect(x: room.midX - width / 2, y: room.midY - height / 2, width: width, height: height)
    }

    func height(counts: [Int], hasHeadings: Bool) -> CGFloat {
        let sections = counts.map { count in
            let rows = CGFloat((count + columns - 1) / columns)
            return rows * (card.height + Self.captionHeight) + max(rows - 1, 0) * Self.spacing
                + (hasHeadings ? Self.headingHeight : 0)
        }
        return sections.reduce(0, +) + CGFloat(max(counts.count - 1, 0)) * Self.spacing + 2 * Self.margin
    }

    /// The card an arrow key goes to from `index`, counted through all the
    /// sections; `index` itself at an edge. Up and down keep the column, or
    /// take the last card of a shorter row.
    static func moved(from index: Int, _ direction: Direction, counts: [Int], columns: Int) -> Int {
        let total = counts.reduce(0, +)
        guard total > 0, columns > 0 else { return index }
        switch direction {
        case .left: return max(index - 1, 0)
        case .right: return min(index + 1, total - 1)
        case .up, .down:
            // Every row as the range of its cards.
            var rows: [Range<Int>] = []
            var start = 0
            for count in counts {
                for offset in stride(from: 0, to: count, by: columns) {
                    rows.append(start + offset..<start + min(offset + columns, count))
                }
                start += count
            }
            guard let row = rows.firstIndex(where: { $0.contains(index) }) else { return 0 }
            let target = row + (direction == .up ? -1 : 1)
            guard rows.indices.contains(target) else { return index }
            return min(rows[target].lowerBound + index - rows[row].lowerBound, rows[target].upperBound - 1)
        }
    }
}
