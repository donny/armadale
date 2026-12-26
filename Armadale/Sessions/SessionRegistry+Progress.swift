import ArmadaleCore
import ArmadaleSessions
import TerminalSurface

/// The progress programs report about themselves (docs/DESIGN.md section
/// 10, "Progress"): the only thing Armadale takes as a sign that a session
/// is working.
extension SessionRegistry {
    /// A report counts this long unless another follows, as in the
    /// terminal's own progress bar (SwiftTerm's `progressReportTimer`), so
    /// a program that dies in the middle does not look busy for ever.
    static let progressLifetime: Duration = .seconds(15)

    func reportProgress(_ report: TerminalProgress.Report, from session: SessionID) {
        guard model.session(session) != nil else { return }
        switch report {
        case .finished:
            clearProgress(of: session)
        case .progress(let progress):
            progressDeadlines[session] = progressNow() + Self.progressLifetime
            if progressStates[session] != progress.state { progressStates[session] = progress.state }
            if progressPercents[session] != progress.percent { progressPercents[session] = progress.percent }
            expireProgressLater()
        }
    }

    func clearProgress(of session: SessionID) {
        progressDeadlines[session] = nil
        if progressStates[session] != nil { progressStates[session] = nil }
        if progressPercents[session] != nil { progressPercents[session] = nil }
    }

    /// What `session`'s program last said, while it still counts.
    func progress(of session: SessionID) -> TerminalProgress? {
        progressStates[session].map { TerminalProgress(state: $0, percent: progressPercents[session]) }
    }

    /// Forgets the reports whose time is over.
    func expireProgress() {
        let now = progressNow()
        for (session, deadline) in progressDeadlines where deadline <= now { clearProgress(of: session) }
    }

    /// One task waits for the earliest deadline, however many reports come.
    private func expireProgressLater() {
        guard progressTask == nil else { return }
        progressTask = Task { [weak self] in
            while let deadline = self?.progressDeadlines.values.min() {
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.expireProgress()
            }
            self?.progressTask = nil
        }
    }
}
