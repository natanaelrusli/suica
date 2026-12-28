import Foundation
import Observation

/// A Session that stands still until the Owner answers.
public struct WaitingSession: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    /// `t3` for a thread of T3 Code, `claude` for Claude Code on its own.
    public let source: String
    public let title: String
    /// `approval` or `question`.
    public let kind: String
    /// The command to approve or the question; empty when unknown.
    public let detail: String
    /// Epoch milliseconds.
    public let since: Int

    public init(id: String, source: String, title: String, kind: String, detail: String, since: Int) {
        self.id = id
        self.source = source
        self.title = title
        self.kind = kind
        self.detail = detail
        self.since = since
    }
}

/// A T3 Code thread whose last turn just ended.
public struct FinishedRun: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let failed: Bool
    /// Epoch milliseconds.
    public let at: Int

    public init(id: String, title: String, failed: Bool, at: Int) {
        self.id = id
        self.title = title
        self.failed = failed
        self.at = at
    }
}

/// One of Claude's usage windows.
public struct UsageLimit: Codable, Equatable, Sendable {
    /// `five_hour` or `seven_day`.
    public let window: String
    /// 0 to 100.
    public let percent: Int
    /// Epoch milliseconds.
    public let resetsAt: Int

    /// From here on the notch shows the figure without being asked.
    public static let warnAt = 80

    public init(window: String, percent: Int, resetsAt: Int) {
        self.window = window
        self.percent = percent
        self.resetsAt = resetsAt
    }
}

/// `suica office attention --json`.
public struct AttentionDocument: Codable, Equatable, Sendable {
    public let version: Int
    public let generatedAt: Int
    /// False when T3 Code's database could not be read, so waiting threads may be missing.
    public let t3Readable: Bool
    /// Longest wait first.
    public let waiting: [WaitingSession]
    /// Newest first.
    public let finished: [FinishedRun]
    public let limits: [UsageLimit]
    /// When Claude Code last read the limits, in epoch milliseconds.
    public let limitsAt: Int?

    public init(
        version: Int = 1, generatedAt: Int, t3Readable: Bool = true, waiting: [WaitingSession] = [],
        finished: [FinishedRun] = [], limits: [UsageLimit] = [], limitsAt: Int? = nil
    ) {
        self.version = version
        self.generatedAt = generatedAt
        self.t3Readable = t3Readable
        self.waiting = waiting
        self.finished = finished
        self.limits = limits
        self.limitsAt = limitsAt
    }
}

public protocol AttentionClient: Sendable {
    func attention() async throws(AgentError) -> AttentionDocument
}

/// What the Coding Agents of this Mac want the Owner to know, for the notch panel and the menu bar.
@MainActor @Observable
public final class AttentionModel {
    /// Nil until the first answer and while there is none (an older CLI has no such command).
    public private(set) var document: AttentionDocument?
    /// The run that just ended, for a few seconds.
    public private(set) var announced: FinishedRun?

    @ObservationIgnored private let client: any AttentionClient
    @ObservationIgnored private let announceFor: Duration
    @ObservationIgnored private var latestRefresh = 0
    /// Runs that ended up to here are old news; nil until the first answer.
    @ObservationIgnored private var seenUpTo: Int?
    @ObservationIgnored private var hide: Task<Void, Never>?

    public init(client: any AttentionClient, announceFor: Duration = .seconds(8)) {
        self.client = client
        self.announceFor = announceFor
    }

    public var waiting: [WaitingSession] { document?.waiting ?? [] }

    /// The fullest limit, once it is close to its end.
    public var limitWarning: UsageLimit? {
        document?.limits.filter { $0.percent >= UsageLimit.warnAt }.max { $0.percent < $1.percent }
    }

    public func refresh() async {
        latestRefresh += 1
        let mine = latestRefresh
        let fresh = try? await client.attention()
        guard mine == latestRefresh else { return }
        // Written only when it changed: every write lays the panel out again.
        if document != fresh { document = fresh }
        guard let fresh else { return }
        if let seenUpTo, let newest = fresh.finished.first, newest.at > seenUpTo { announce(newest) }
        seenUpTo = max(seenUpTo ?? fresh.generatedAt, fresh.finished.first?.at ?? 0)
    }

    public func runRefreshLoop(every interval: Duration) async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }

    private func announce(_ run: FinishedRun) {
        announced = run
        hide?.cancel()
        hide = Task { [weak self, announceFor] in
            try? await Task.sleep(for: announceFor)
            guard !Task.isCancelled else { return }
            self?.announced = nil
        }
    }
}

/// The tabs of the notch's card.
public enum NotchTab: CaseIterable, Sendable {
    case mergeRequests, agents, system
}

/// What the card's Agents tab lists, short enough that the card always fits the panel's room.
public struct NotchAgents: Equatable, Sendable {
    /// Waiting threads of T3 Code and Claude Code sessions, longest wait first.
    public let waiting: [WaitingSession]
    /// Other agents that wait and `waiting` lacks (Gemini CLI, or one that asked just now), then those at work.
    public let sessions: [OfficeSession]
    public let finished: [FinishedRun]

    /// `sessions` are nil when they could not be read: the last ones may be long gone.
    public init(attention: AttentionDocument?, sessions: [OfficeSession]?) {
        waiting = Array((attention?.waiting ?? []).prefix(3))
        finished = Array((attention?.finished ?? []).prefix(2))
        let listed = attention?.waiting ?? []
        // A T3 Code thread has another id than its session, so while one is listed its sessions could be the same.
        let hasT3 = listed.contains { $0.source == "t3" }
        let asking = (sessions ?? []).filter { session in
            session.status == .waiting && !listed.contains { $0.id == session.sessionId }
                && !(hasT3 && session.isInT3Code)
        }
        let working = (sessions ?? []).filter { $0.status == .working }
        self.sessions = Array((asking + working).prefix(4 - waiting.count))
    }

    public var isEmpty: Bool { waiting.isEmpty && sessions.isEmpty && finished.isEmpty }
}

/// The one thing the closed notch says, most pressing first.
public enum NotchStatus: Equatable, Sendable {
    /// The microphone records a meeting, or hears nothing.
    case recording(isSilent: Bool)
    case waiting([WaitingSession])
    /// Why the agent does not answer.
    case unreachable(String)
    case reviewing([RunningReview])
    case fixing([RunningFix])
    case finished(FinishedRun)
    case paused
    /// The agent is fetching right now.
    case polling
    /// Messages wait for the Owner: the hidden menu bar icon had their count beside it.
    case needsYou
    /// Nothing to show: only the notch itself.
    case idle

    @MainActor public init(menu: MenuModel, attention: AttentionModel, isRecording: Bool = false, isSilent: Bool = false) {
        let running = menu.state?.agentReview?.allRunning ?? []
        if isRecording {
            self = .recording(isSilent: isSilent)
        } else if !attention.waiting.isEmpty {
            self = .waiting(attention.waiting)
        } else if let error = menu.errorText {
            self = .unreachable(error)
        } else if !running.isEmpty {
            self = .reviewing(running)
        } else if let fixes = menu.state?.runningFixes, !fixes.isEmpty {
            self = .fixing(fixes)
        } else if let run = attention.announced {
            self = .finished(run)
        } else if menu.isPaused {
            self = .paused
        } else {
            self = menu.isPolling ? .polling : menu.badgeCount > 0 ? .needsYou : .idle
        }
    }

    /// Whether resting the pointer on the notch opens the card; a click always does.
    public var opensOnHover: Bool {
        switch self {
        case .reviewing, .polling, .idle: false
        case .recording, .waiting, .unreachable, .fixing, .finished, .paused, .needsYou: true
        }
    }

    /// The tab that shows what the closed notch says; nil when no tab has it, and the card keeps the last one.
    public var tab: NotchTab? {
        switch self {
        case .waiting, .finished: .agents
        case .reviewing, .fixing: .mergeRequests
        case .recording, .unreachable, .paused, .polling, .needsYou, .idle: nil
        }
    }

    /// What the closed notch says in words: what goes on, for its left side, and with whom, for its right. Nil when
    /// the icons say enough.
    public var caption: (what: String, subject: String)? {
        switch self {
        case .waiting(let sessions):
            sessions.first.map { (Copy.notchWaitingShort($0), DisplayText.clean($0.title, max: 80)) }
        case .fixing(let fixes):
            fixes.first.map { (Copy.notchFixingShort, DisplayText.clean($0.mrTitle ?? $0.mrKey, max: 120)) }
        case .finished(let run): (Copy.notchFinishedShort(run), DisplayText.clean(run.title, max: 80))
        case .recording(isSilent: true): (Copy.notchSilent, Copy.notchSilentHint)
        case .recording, .reviewing, .unreachable, .paused, .polling, .needsYou, .idle: nil
        }
    }
}
