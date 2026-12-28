import Foundation
import Testing

@testable import SuicaCore

private func contract(_ name: String) throws -> Data {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return try Data(contentsOf: url.appending(path: "contracts/\(name)"))
}

private func run(_ id: String, at: Int, failed: Bool = false) -> FinishedRun {
    FinishedRun(id: id, title: id, failed: failed, at: at)
}
private let asks = WaitingSession(id: "w", source: "t3", title: "Seed", kind: "question", detail: "", since: 1)

private actor FakeAttention: AttentionClient {
    private var script: [Result<AttentionDocument, AgentError>]
    init(_ script: [Result<AttentionDocument, AgentError>]) { self.script = script }
    func attention() async throws(AgentError) -> AttentionDocument {
        guard !script.isEmpty else { throw AgentError.launchFailed }
        return try script.removeFirst().get()
    }
}

private struct FakeAgent: AgentClient {
    var current: AgentState?
    func state() async throws(AgentError) -> AgentState {
        guard let current else { throw AgentError.launchFailed }
        return current
    }
    func send(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func skip(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func retry(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func clear(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func clearRecent(_ group: MessageGroup?) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func setPaused(_ paused: Bool) async throws(AgentError) { throw AgentError.launchFailed }
}

private func state(paused: Bool = false, reviewing: [String] = [], fixing: [RunningFix]? = nil, teams: TeamsSection? = nil) -> AgentState {
    let reviews = reviewing.enumerated().map {
        RunningReview(id: $0.offset, mrKey: $0.element, mrTitle: nil, cli: nil, model: nil, startedAt: nil)
    }
    return AgentState(
        version: 1, paused: paused, baselineDone: true, trackedAuthored: 0, reviewRequested: 0, teams: teams,
        agentReview: ReviewActivity(running: reviews.first, runningReviews: reviews, queued: []), runningFixes: fixing)
}

@Test func attentionMatchesTheGoldenFile() throws {
    let document = try decodeDocument(AttentionDocument.self, from: contract("attention.v1.json"))
    #expect(document.waiting.map(\.source) == ["t3", "t3", "claude"])
    #expect(document.waiting.map(\.kind) == ["question", "approval", "approval"])
    #expect(document.finished.map(\.failed) == [true, false])
    #expect(document.limits.map(\.percent) == [29, 85] && document.t3Readable)
}

@MainActor @Test func onlyARunThatEndsWhileSuicaWatchesIsAnnounced() async {
    let first = AttentionDocument(generatedAt: 100, finished: [run("old", at: 90)])
    let second = AttentionDocument(generatedAt: 200, finished: [run("new", at: 150), run("old", at: 90)])
    let model = AttentionModel(
        client: FakeAttention([.success(first), .success(second), .success(second)]), announceFor: .milliseconds(20))
    await model.refresh()
    #expect(model.announced == nil)
    await model.refresh()
    #expect(model.announced?.id == "new")
    while model.announced != nil { await Task.yield() }
    // The same run is not news twice.
    await model.refresh()
    #expect(model.announced == nil)
}

@MainActor @Test func anOlderCliWithoutTheCommandShowsNothing() async {
    let model = AttentionModel(
        client: FakeAttention([.success(AttentionDocument(generatedAt: 1, waiting: [asks])), .failure(.failed(exitCode: 2))]))
    await model.refresh()
    #expect(model.waiting == [asks])
    await model.refresh()
    #expect(model.waiting.isEmpty && model.document == nil)
}

@MainActor @Test func aLimitWarnsFromEightyPercentAndTheFullestWins() async {
    func warning(_ percents: [Int]) async -> Int? {
        let limits = percents.enumerated().map { UsageLimit(window: "\($0.offset)", percent: $0.element, resetsAt: 1) }
        let model = AttentionModel(client: FakeAttention([.success(AttentionDocument(generatedAt: 1, limits: limits))]))
        await model.refresh()
        return model.limitWarning?.percent
    }
    #expect(await warning([79, 12]) == nil)
    #expect(await warning([80, 91]) == 91)
}

@MainActor @Test func theNotchSaysTheMostPressingThing() async throws {
    func status(_ agent: AgentState?, waiting: [WaitingSession] = [], finished: Bool = false, polling: Bool = false) async -> NotchStatus {
        let menu = MenuModel(client: FakeAgent(current: agent))
        await menu.refresh()
        if polling { menu.pollChanged(running: true) }
        let attention = AttentionModel(
            client: FakeAttention([
                .success(AttentionDocument(generatedAt: 1, waiting: waiting)),
                .success(AttentionDocument(generatedAt: 2, waiting: waiting, finished: finished ? [run("r", at: 2)] : [])),
            ]))
        await attention.refresh()
        await attention.refresh()
        return NotchStatus(menu: menu, attention: attention)
    }
    #expect(await status(state()) == .idle)
    #expect(await status(state(), polling: true) == .polling)
    #expect(await status(state(), polling: true).caption == nil)
    // A review is an icon only, and passing over it must not drop the card down.
    let reviewing = await status(state(reviewing: ["g/p!1"]), polling: true)
    #expect(reviewing.caption == nil && !reviewing.opensOnHover)
    let fix = RunningFix(id: 1, mrKey: "g/p!3", mrTitle: "Add thing")
    #expect(await status(state(fixing: [fix]), polling: true).caption?.subject == "Add thing")
    #expect(await status(state(fixing: [fix])).opensOnHover)
    #expect(await status(state(reviewing: ["g/p!1"], fixing: [fix])) == .reviewing(state(reviewing: ["g/p!1"]).agentReview?.allRunning ?? []))
    #expect(await status(state(paused: true)) == .paused)
    #expect(await status(state(paused: true), finished: true).caption?.what == "Finished")
    #expect(await status(state(reviewing: ["g/p!1", "g/p!2"]), finished: true).caption == nil)
    // An agent that waits comes before everything, also while Suica's own agent does not answer.
    #expect(await status(nil, waiting: [asks]).caption?.what == "Has a question")
    #expect(await status(nil).caption == nil)
    // A recording microphone is said before anything else, as an icon, and its card with Stop is one hover away.
    let menu = MenuModel(client: FakeAgent(current: nil))
    let attention = AttentionModel(client: FakeAttention([.success(AttentionDocument(generatedAt: 1, waiting: [asks]))]))
    await attention.refresh()
    let recording = NotchStatus(menu: menu, attention: attention, isRecording: true)
    #expect(recording == .recording(isSilent: false) && recording.caption == nil && recording.opensOnHover)
    // The one time it uses words: a meeting that is not heard cannot be recorded again.
    #expect(NotchStatus(menu: menu, attention: attention, isRecording: true, isSilent: true).caption != nil)
    #expect(NotchStatus(menu: menu, attention: attention) == .waiting([asks]))
    // Messages that wait stay visible between polls: the menu bar icon that counted them is hidden.
    let teams = try decodeAgentState(contract("agent-state.v1.json")).teams
    #expect(await status(state(teams: teams)) == .needsYou)
    #expect(await status(state(teams: teams), polling: true) == .polling)
}

@Test func theCardOpensOnTheTabTheNotchTalksAbout() {
    #expect(NotchStatus.waiting([asks]).tab == .agents)
    #expect(NotchStatus.finished(run("r", at: 1)).tab == .agents)
    #expect(NotchStatus.reviewing([]).tab == .mergeRequests)
    #expect(NotchStatus.fixing([]).tab == .mergeRequests)
    // Nothing of a tab's own: the card keeps the tab it had.
    for status in [NotchStatus.recording(isSilent: false), .unreachable("x"), .paused, .polling, .needsYou, .idle] {
        #expect(status.tab == nil)
    }
}

@MainActor @Test func aPollShowsWhileItRunsAndAtLeastForAMoment() async {
    let menu = MenuModel(client: FakeAgent(current: nil), showPollFor: .milliseconds(40))
    menu.pollChanged(running: false)
    #expect(!menu.isPolling)
    let start = ContinuousClock.now
    menu.pollChanged(running: true)
    menu.pollChanged(running: false)
    #expect(menu.isPolling)
    while menu.isPolling { await Task.yield() }
    #expect(ContinuousClock.now - start >= .milliseconds(40))
}

@MainActor @Test func whatAPollFoundShowsAsSoonAsItEnds() async {
    let menu = MenuModel(client: FakeAgent(current: state(paused: true)))
    menu.pollChanged(running: true)
    #expect(!menu.isPaused)
    menu.pollChanged(running: false)
    while !menu.isPaused { await Task.yield() }
}

@MainActor @Test func aPollThatNeverEndsIsGivenUp() async {
    let menu = MenuModel(client: FakeAgent(current: nil), pollLimit: .milliseconds(20))
    menu.pollChanged(running: true)
    #expect(menu.isPolling)
    while menu.isPolling { await Task.yield() }
}

@MainActor @Test func theAgentsSignalReachesTheApp() async throws {
    let seen = AsyncStream<Bool>.makeStream()
    // Not the real name: a running agent posts that one.
    let name = "com.madhani.suica.test.\(UUID().uuidString)"
    PollSignal.listen(name: name) { seen.continuation.yield($0) }
    var next = seen.stream.makeAsyncIterator()
    for state in ["1", "0"] {
        // The very call `src/poll-signal.ts` makes.
        let post = try Process.run(
            URL(fileURLWithPath: "/usr/bin/notifyutil"), arguments: ["-s", name, state, "-p", name])
        post.waitUntilExit()
        let heard = await next.next()
        #expect(heard == (state == "1"))
    }
}

@Test func theAgentsTabListsWhoWaitsBeforeWhoWorks() {
    func session(_ id: String, _ agent: String, _ status: OfficeStatus, in app: String? = nil) -> OfficeSession {
        OfficeSession(
            agent: agent, sessionId: id, cwd: "/w", status: status, activity: "", recentActions: [], startedAt: nil,
            updatedAt: 1, pid: nil, room: "/w", roomName: "w", hostApp: app)
    }
    func ids(_ agents: NotchAgents) -> [String] { agents.sessions.map(\.sessionId) }
    let t3 = "/Applications/T3 Code (Beta).app"
    let sessions = [
        session("works", "claude", .working), session("idles", "codex", .idle), session("claude", "claude", .waiting),
        session("t3", "claude", .waiting, in: t3), session("gemini", "gemini", .waiting, in: "/Applications/Ghostty.app"),
    ]
    func asks(_ id: String, _ source: String) -> WaitingSession {
        WaitingSession(id: id, source: source, title: "", kind: "question", detail: "", since: 0)
    }
    func shown(_ waiting: [WaitingSession]) -> [String] {
        ids(NotchAgents(attention: AttentionDocument(generatedAt: 1, waiting: waiting), sessions: sessions))
    }
    // Nothing that waits is lost while the attention feed is behind or cannot be read.
    #expect(ids(NotchAgents(attention: nil, sessions: sessions)) == ["claude", "t3", "gemini", "works"])
    // Never the same one twice.
    #expect(shown([asks("claude", "claude")]) == ["t3", "gemini", "works"])
    let approved = AttentionDocument(generatedAt: 1, waiting: [asks("works", "claude")])
    #expect(ids(NotchAgents(attention: approved, sessions: [sessions[0]])).isEmpty)
    #expect(shown([asks("thread", "t3")]) == ["claude", "gemini", "works"])

    // Four rows together, at most three of them waiting threads.
    let waiting = (0..<5).map { asks("\($0)", "t3") }
    let full = NotchAgents(attention: AttentionDocument(generatedAt: 1, waiting: waiting), sessions: sessions)
    #expect(full.waiting.count == 3 && ids(full) == ["claude"])
    #expect(NotchAgents(attention: nil, sessions: nil).isEmpty)
}
