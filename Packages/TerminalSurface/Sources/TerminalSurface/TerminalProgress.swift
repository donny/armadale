/// The progress a program reports about itself with ConEmu's OSC 9;4
/// (`9;4;state;percent`), which build tools and agents send while they
/// work.
public struct TerminalProgress: Sendable, Hashable {
    public enum State: Sendable, Hashable {
        /// Working; how far it has got may be known (``TerminalProgress/percent``).
        case working
        case paused
        case failed
    }

    public var state: State
    /// 0…100, when the program says.
    public var percent: Int?

    public init(state: State, percent: Int? = nil) {
        self.state = state
        self.percent = percent.map { min(max($0, 0), 100) }
    }

    /// What an OSC 9 payload says about progress.
    public enum Report: Sendable, Hashable {
        case progress(TerminalProgress)
        /// The program is done (state 0).
        case finished
    }

    /// Reads the payload of an OSC 9 (`4;state;percent`); `nil` when it is
    /// something else or not well formed.
    public static func report(fromOSC9 payload: some Sequence<UInt8>) -> Report? {
        let parts = String(decoding: Array(payload), as: UTF8.self)
            .split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == "4" else { return nil }
        var percent: Int?
        if parts.count > 2, !parts[2].isEmpty {
            guard let value = Int(parts[2]) else { return nil }
            percent = value
        }
        switch parts[1] {
        case "0": return .finished
        case "1": return .progress(TerminalProgress(state: .working, percent: percent ?? 0))
        case "2": return .progress(TerminalProgress(state: .failed, percent: percent))
        case "3": return .progress(TerminalProgress(state: .working))
        case "4": return .progress(TerminalProgress(state: .paused, percent: percent))
        default: return nil
        }
    }
}
