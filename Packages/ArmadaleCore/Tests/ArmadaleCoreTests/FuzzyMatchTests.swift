import ArmadaleCore
import Testing

@Suite("Fuzzy search")
struct FuzzyMatchTests {
    private func titles(_ query: String, _ titles: [String]) -> [String] {
        FuzzyRanking.rank(query, in: titles.map { ($0, []) }).map { titles[$0.index] }
    }

    @Test func everyCharacterFindsItself() {
        #expect(FuzzyMatch.match("straße", in: "Straße")?.offsets == [0, 1, 2, 3, 4, 5])
        #expect(FuzzyMatch.match("ÉTÉ", in: "été") != nil)
    }

    /// A program can set a title of any length.
    @Test func onlyTheStartOfAVeryLongTextIsSearched() {
        let long = String(repeating: "a", count: 200_000) + "z"
        #expect(FuzzyMatch.match("aa", in: long) != nil)
        #expect(FuzzyMatch.match("z", in: long) == nil)
        #expect(FuzzyMatch.match(long, in: long) != nil)
    }

    @Test func everyCharacterMustAppearInOrder() {
        #expect(FuzzyMatch.match("split", in: "Split Right")?.offsets == [0, 1, 2, 3, 4])
        #expect(FuzzyMatch.match("sr", in: "Split Right")?.offsets == [0, 6])
        #expect(FuzzyMatch.match("rs", in: "Split Right") == nil)
        #expect(FuzzyMatch.match("splitx", in: "Split Right") == nil)
        #expect(FuzzyMatch.match("long query", in: "short") == nil)
        #expect(FuzzyMatch.match("", in: "Split Right") == FuzzyMatch(score: 0, offsets: []))
        #expect(FuzzyMatch.match("a", in: "") == nil)
    }

    @Test func caseAndAccentsDoNotMatter() {
        #expect(FuzzyMatch.match("CAFE", in: "Café")?.offsets == [0, 1, 2, 3])
        #expect(FuzzyMatch.match("é", in: "deploy")?.offsets == [1])
    }

    @Test func wordStartsAndRunsBeatScatteredLetters() {
        #expect(titles("nt", ["Move Divider Right", "Equalize Panes at once", "New Tab"]).first == "New Tab")
        #expect(titles("tab", ["Toggle a Sidebar", "New Tab"]).first == "New Tab")
        #expect(titles("zoom", ["Zoom Pane", "Zoom"]) == ["Zoom", "Zoom Pane"])
        let run = FuzzyMatch.match("dev", in: "Dev server")?.score ?? 0
        let scattered = FuzzyMatch.match("dev", in: "Divider level")?.score ?? 0
        #expect(run > scattered)
    }

    @Test func everyWordMustMatchTheTitleOrADetail() {
        let candidates: [(title: String, details: [String])] = [
            ("Dev server", ["Storefront", "Checkout"]), ("Dev server", ["API"]), ("Deploy", ["Storefront"]),
        ]
        #expect(FuzzyRanking.rank("dev api", in: candidates).map(\.index) == [1])
        #expect(FuzzyRanking.rank("store dev", in: candidates).map(\.index) == [0])
        #expect(FuzzyRanking.rank("dev nothing", in: candidates).isEmpty)
        #expect(FuzzyRanking.rank("dev api", in: candidates).first?.titleOffsets == [0, 1, 2])
    }

    @Test func aTitleMatchBeatsADetailMatch() {
        let candidates: [(title: String, details: [String])] = [("Notes", ["Deploy"]), ("Deploy", [])]
        #expect(FuzzyRanking.rank("deploy", in: candidates).map(\.index) == [1, 0])
    }

    @Test func aBlankQueryKeepsTheOrderGivenAndEqualScoresDoToo() {
        #expect(FuzzyRanking.rank("  ", in: [("b", []), ("a", [])]).map(\.index) == [0, 1])
        #expect(titles("split", ["Split Right", "Split Down"]) == ["Split Right", "Split Down"])
        #expect(FuzzyRanking.rank("shell", in: [("Shell", []), ("Shell", [])]).map(\.index) == [0, 1])
    }
}
