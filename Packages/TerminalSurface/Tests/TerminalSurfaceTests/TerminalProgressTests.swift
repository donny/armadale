import TerminalSurface
import Testing

@Suite("Terminal progress")
struct TerminalProgressTests {
    private func report(_ payload: String) -> TerminalProgress.Report? {
        TerminalProgress.report(fromOSC9: payload.utf8)
    }

    @Test func readsTheStatesOfOSC94() {
        #expect(report("4;0") == .finished)
        #expect(report("4;0;0") == .finished)
        #expect(report("4;1;50") == .progress(.init(state: .working, percent: 50)))
        #expect(report("4;1") == .progress(.init(state: .working, percent: 0)))
        #expect(report("4;1;140") == .progress(.init(state: .working, percent: 100)))
        #expect(report("4;2") == .progress(.init(state: .failed)))
        #expect(report("4;2;30") == .progress(.init(state: .failed, percent: 30)))
        #expect(report("4;3") == .progress(.init(state: .working)))
        #expect(report("4;3;0") == .progress(.init(state: .working)), "without a known end there is no per cent")
        #expect(report("4;4;70") == .progress(.init(state: .paused, percent: 70)))
    }

    @Test func leavesEverythingElseAlone() {
        for payload in ["", "4", "4;", "4;9", "4;1;half", "9;/tmp", "Done", "42;1;2"] {
            #expect(report(payload) == nil, "\(payload)")
        }
    }
}
