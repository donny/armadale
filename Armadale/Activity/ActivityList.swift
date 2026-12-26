import ArmadaleCore
import ArmadaleSessions
import Foundation
import TerminalSurface

/// The groups of the Activity list (DESIGN §8, "Activity"), in the order
/// they are shown.
enum ActivityGroup: Int, CaseIterable, Sendable {
    case attention, failed, working, running, ended

    var title: String {
        switch self {
        case .attention: "Needs Attention"
        case .failed: "Failed or Disconnected"
        case .working: "Working"
        case .running: "Running"
        case .ended: "Ended"
        }
    }

    /// Where a session belongs. Only the program's own progress makes it
    /// `working`; a running program that reports none is just running.
    static func of(status: SessionStatus, exit: ProgramExit?, progress: TerminalProgress.State?) -> ActivityGroup {
        switch status {
        case .attention: return .attention
        case .disconnected, .unavailable: return .failed
        case .ended: return (exit?.status ?? 0) == 0 ? .ended : .failed
        case .running, .working, .pending:
            switch progress {
            case .failed?: return .failed
            case .working?, .paused?: return .working
            case nil: return .running
            }
        }
    }
}

/// One session in the Activity list.
struct ActivityEntry: Identifiable, Hashable, Sendable {
    let id: SessionID
    var group: ActivityGroup
    var status: SessionStatus
    var title: String
    /// "Workspace › Tab group".
    var place: String
    /// What it said or what became of it; empty when there is nothing to say.
    var note: String
    var percent: Int?
    /// When it first asked for attention.
    var since: Date?
}

/// Builds the Activity list from the model, the registry and the attention
/// centre; reading them makes a view follow every change.
@MainActor
enum ActivityList {
    struct Section: Identifiable {
        var group: ActivityGroup
        var entries: [ActivityEntry]
        var id: Int { group.rawValue }
    }

    /// Every session a pane shows, in sidebar order within its group; those
    /// needing attention with the longest waiting first.
    static func sections(model: AppModel, registry: SessionRegistry) -> [Section] {
        let entries = model.sessionOrder.compactMap { entry(for: $0, model: model, registry: registry) }
        return ActivityGroup.allCases.compactMap { group in
            var listed = entries.filter { $0.group == group }
            if group == .attention {
                listed.sort { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }
            }
            return listed.isEmpty ? nil : Section(group: group, entries: listed)
        }
    }

    private static func entry(for id: SessionID, model: AppModel, registry: SessionRegistry) -> ActivityEntry? {
        guard let session = model.session(id), let place = model.place(of: id) else { return nil }
        let status = registry.glyphStatus(of: id)
        let state = registry.controllers[id]?.state
        let progress = registry.progress(of: id)
        var exit: ProgramExit?
        if case .ended(let known)? = state { exit = known }
        let attention = registry.attention?.note(of: id)
        return ActivityEntry(
            id: id,
            group: .of(status: status, exit: exit, progress: progress?.state),
            status: status,
            title: registry.displayName(of: session),
            place: [model.workspace(place.workspace)?.name, model.tabGroup(place.tabGroup)?.name]
                .compactMap { $0 }.joined(separator: " › "),
            note: note(status: status, exit: exit, progress: progress, attention: attention?.text),
            percent: status == .attention ? nil : progress?.percent,
            since: attention?.date)
    }

    /// What a sidebar tab row says under its title (DESIGN §1): the note of
    /// the pane whose status the row's glyph shows. Nothing for a tab that
    /// is only running, starting or cleanly ended, so that a row with a
    /// second line is one worth reading.
    static func tabNote(of sessions: [SessionID], registry: SessionRegistry) -> (status: SessionStatus, text: String)? {
        let shown = registry.glyphStatus(of: sessions)
        for id in sessions where registry.glyphStatus(of: id) == shown {
            var exit: ProgramExit?
            if case .ended(let known)? = registry.controllers[id]?.state { exit = known }
            if shown == .pending || (shown == .ended && (exit?.status ?? 0) == 0) { continue }
            let text = note(
                status: shown, exit: exit, progress: registry.progress(of: id),
                attention: registry.attention?.note(of: id)?.text)
            if !text.isEmpty { return (shown, text) }
        }
        return nil
    }

    static func note(
        status: SessionStatus, exit: ProgramExit?, progress: TerminalProgress?, attention: String?
    ) -> String {
        switch status {
        case .attention: return attention ?? ""
        case .disconnected, .unavailable:
            let state = status == .disconnected ? "Disconnected" : "Can’t be reached"
            // What it asked is worth keeping; that it rang is not.
            if let attention, ![AttentionCenter.bellText, AttentionCenter.noText].contains(attention) { return "\(state): \(attention)" }
            return status == .disconnected ? "Disconnected; it may still be running" : "Can’t be reached right now"
        case .pending: return "Starting"
        case .ended:
            switch exit {
            case .exited(let code)?: return "Exited with status \(code)"
            case .signaled(let signal)?: return "Ended by signal \(signal)"
            case nil: return ""
            }
        case .running, .working:
            let percent = progress?.percent.map { " \($0)%" } ?? ""
            switch progress?.state {
            case .working?: return percent.isEmpty ? "" : percent.trimmingCharacters(in: .whitespaces)
            case .paused?: return "Paused" + (percent.isEmpty ? "" : " at" + percent)
            case .failed?: return "Reported an error" + (percent.isEmpty ? "" : " at" + percent)
            case nil: return ""
            }
        }
    }

    /// How long ago, in the fewest characters: "now", "4m", "2h", "3d".
    static func age(of date: Date, at now: Date) -> String {
        let minutes = max(Int(now.timeIntervalSince(date)) / 60, 0)
        switch minutes {
        case 0: return "now"
        case 1..<60: return "\(minutes)m"
        case 60..<(24 * 60): return "\(minutes / 60)h"
        default: return "\(minutes / (24 * 60))d"
        }
    }

    /// The session `offset` rows from `selected` in the list as shown,
    /// going round at the ends; the first (or last) when none is selected.
    nonisolated static func moved(from selected: SessionID?, by offset: Int, in ids: [SessionID]) -> SessionID? {
        guard !ids.isEmpty else { return nil }
        guard let selected, let index = ids.firstIndex(of: selected) else { return offset < 0 ? ids.last : ids.first }
        return ids[((index + offset) % ids.count + ids.count) % ids.count]
    }
}
