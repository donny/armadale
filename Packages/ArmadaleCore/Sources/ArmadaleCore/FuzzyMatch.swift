import Foundation

/// How well a typed query matches a text, and which characters it matched.
///
/// The query's characters must all appear in the text, in order, whatever
/// their case or accents. Runs of neighbouring characters and characters
/// that start a word score higher than scattered ones, so "spr" finds
/// "Split Right" before "Show Previous Tab Group".
public struct FuzzyMatch: Sendable, Hashable {
    public var score: Int
    /// Offsets of the matched characters in the text, ascending.
    public var offsets: [Int]

    public init(score: Int, offsets: [Int]) {
        self.score = score
        self.offsets = offsets
    }

    private static let characterScore = 16
    private static let consecutiveBonus = 16
    private static let wordStartBonus = 18
    private static let textStartBonus = 10
    private static let gapPenalty = 2
    private static let maximumGapPenalty = 14

    /// The best match of `query` in `text`, or `nil` when a character is
    /// missing. An empty query matches everything with a score of 0.
    public static func match(_ query: String, in text: String) -> FuzzyMatch? {
        let needle = query.prefix(maximumQuery).map(folded)
        guard !needle.isEmpty else { return FuzzyMatch(score: 0, offsets: []) }
        let original = Array(text.prefix(maximumText))
        let hay = original.map(folded)
        guard needle.count <= hay.count else { return nil }

        // best[i][j]: the best score of matching needle[...i] with its last
        // character at hay[j]; from[i][j]: where the character before was.
        let none = Int.min / 2
        var best = [[Int]](repeating: [Int](repeating: none, count: hay.count), count: needle.count)
        var from = [[Int]](repeating: [Int](repeating: -1, count: hay.count), count: needle.count)
        for i in needle.indices {
            for j in hay.indices where hay[j] == needle[i] {
                var own = characterScore
                if startsWord(original, at: j) { own += wordStartBonus }
                if j == 0 { own += textStartBonus }
                guard i > 0 else {
                    best[i][j] = own
                    continue
                }
                for k in 0..<j where best[i - 1][k] > none {
                    let gap = j - k - 1
                    let link = gap == 0 ? consecutiveBonus : -min(gap * gapPenalty, maximumGapPenalty)
                    let total = best[i - 1][k] + own + link
                    if total > best[i][j] {
                        best[i][j] = total
                        from[i][j] = k
                    }
                }
            }
        }
        let last = needle.count - 1
        guard var end = hay.indices.max(by: { best[last][$0] < best[last][$1] }), best[last][end] > none else { return nil }
        let score = best[last][end]
        var offsets: [Int] = []
        for i in needle.indices.reversed() {
            offsets.append(end)
            end = from[i][end]
        }
        return FuzzyMatch(score: score, offsets: offsets.reversed())
    }

    /// The time taken grows with the square of the text, and a terminal
    /// program can set a title of any length: only this much is searched.
    private static let maximumText = 200
    private static let maximumQuery = 64

    /// One character for one, so that offsets stay those of the text.
    private static func folded(_ character: Character) -> Character {
        String(character)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).first ?? character
    }

    /// Whether the character at `index` begins a word: the first one, one
    /// after something that is not a letter or digit, or a capital after a
    /// small letter ("tabGroup").
    private static func startsWord(_ text: [Character], at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = text[index - 1], current = text[index]
        guard current.isLetter || current.isNumber else { return false }
        return !(previous.isLetter || previous.isNumber) || (previous.isLowercase && current.isUppercase)
    }
}

/// Ranks things that have a title and some further words by a typed query.
public enum FuzzyRanking {
    public struct Hit: Sendable, Hashable {
        /// The candidate's index in the list searched.
        public var index: Int
        public var score: Int
        /// Matched characters of the title (none for a match elsewhere).
        public var titleOffsets: [Int]
    }

    /// A match outside the title counts this many hundredths of one in it.
    private static let detailWeight = 60
    /// Hits below this share (in hundredths) of the best one are noise.
    private static let cutoff = 45

    /// The candidates matching every word of `query`, best first; equal
    /// scores keep the order given. Each word may match the title or one of
    /// the details. A blank query gives every candidate in order.
    public static func rank(_ query: String, in candidates: [(title: String, details: [String])]) -> [Hit] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            return candidates.indices.map { Hit(index: $0, score: 0, titleOffsets: []) }
        }
        var hits: [Hit] = []
        for (index, candidate) in candidates.enumerated() {
            var total = 0
            var offsets: Set<Int> = []
            var matchesAll = true
            for word in words {
                let inTitle = FuzzyMatch.match(word, in: candidate.title)
                let inDetails = candidate.details.compactMap { FuzzyMatch.match(word, in: $0)?.score }.max()
                    .map { $0 * detailWeight / 100 }
                if let inTitle, inTitle.score >= inDetails ?? .min {
                    total += inTitle.score
                    offsets.formUnion(inTitle.offsets)
                } else if let inDetails {
                    total += inDetails
                } else {
                    matchesAll = false
                    break
                }
            }
            // A clearly shorter title is the closer match of two that score
            // alike; a letter or two must not upset the order given.
            if matchesAll {
                hits.append(Hit(index: index, score: total * 8 - min(candidate.title.count, 60) / 4, titleOffsets: offsets.sorted()))
            }
        }
        guard let best = hits.map(\.score).max() else { return [] }
        return hits.filter { $0.score * 100 >= best * cutoff }
            .sorted { ($0.score, $1.index) > ($1.score, $0.index) }
    }
}
