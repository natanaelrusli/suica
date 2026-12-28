import Foundation
import Synchronization
import Testing

@testable import SuicaCore

private func contract(_ name: String) throws -> Data {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return try Data(contentsOf: url.appending(path: "contracts/\(name)"))
}

private func summary(_ key: String) -> ReviewSummary {
    ReviewSummary(
        key: key, title: "T \(key)", url: "https://x/\(key)", draft: false,
        author: Person(username: "a", name: "A"), reviewers: [])
}

private func list(_ keys: String...) -> ReviewListDocument {
    ReviewListDocument(version: 1, mergeRequests: keys.map(summary))
}

private func detail(_ key: String, _ overrides: [String: Any] = [:]) throws -> MergeRequestDetail {
    let golden = try decodeDocument(MergeRequestDetail.self, from: contract("mr-detail.v1.json"))
    let json = try JSONEncoder().encode(golden)
    var object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
    object["key"] = key
    object.merge(overrides) { _, new in new }
    return try decodeDocument(
        MergeRequestDetail.self, from: JSONSerialization.data(withJSONObject: object))
}

private actor CompletionProbe {
    private(set) var isFinished = false
    func markFinished() { isFinished = true }
}

actor FakeReviewsClient: ReviewsClient {
    var lists: [Result<ReviewListDocument, AgentError>]
    var detailResults: [String: Result<MergeRequestDetail, AgentError>] = [:]
    var gates: [String: Gate] = [:]
    private(set) var detailCalls: [String] = []
    private(set) var activeDetailCalls = 0
    private(set) var maxActiveDetailCalls = 0
    private(set) var listCalls = 0
    var listGate: Gate?

    init(lists: [Result<ReviewListDocument, AgentError>]) { self.lists = lists }

    func setDetail(_ key: String, _ result: Result<MergeRequestDetail, AgentError>, gate: Gate? = nil) {
        detailResults[key] = result
        gates[key] = gate
    }

    func setListGate(_ gate: Gate?) { listGate = gate }

    func reviews() async throws(AgentError) -> ReviewListDocument {
        listCalls += 1
        let result = lists.count > 1 ? lists.removeFirst() : (lists.first ?? .failure(.launchFailed))
        if let gate = listGate {
            listGate = nil
            await gate.wait()
        }
        return try result.get()
    }

    private(set) var actions: [String] = []
    var actionResult: Result<ActionResult, AgentError> = .success(ActionResult(code: "queued"))
    func setLists(_ next: [Result<ReviewListDocument, AgentError>]) { lists = next }
    func setActionResult(_ next: Result<ActionResult, AgentError>) { actionResult = next }

    func queueAgentReview(key: String, choice: ReviewChoice) async throws(AgentError) -> ActionResult {
        actions.append((["queue", key] + choice.arguments).joined(separator: " "))
        return try actionResult.get()
    }

    var optionResults: [Result<ReviewOptions, AgentError>] = []
    private(set) var optionCalls: [String?] = []
    func setOptionResults(_ next: [Result<ReviewOptions, AgentError>]) { optionResults = next }

    func reviewOptions(cli: String?) async throws(AgentError) -> ReviewOptions {
        optionCalls.append(cli)
        return try (optionResults.isEmpty ? .failure(.launchFailed) : optionResults.removeFirst()).get()
    }

    func postAgentReview(id: Int, inline: Bool) async throws(AgentError) -> ActionResult {
        actions.append("post \(id)\(inline ? " inline" : "")")
        return try actionResult.get()
    }

    func discardAgentReview(id: Int) async throws(AgentError) -> ActionResult {
        actions.append("discard \(id)")
        return try actionResult.get()
    }

    func cancelAgentReview(id: Int) async throws(AgentError) -> ActionResult {
        actions.append("cancel \(id)")
        return try actionResult.get()
    }

    func approve(key: String, sha: String) async throws(AgentError) -> ActionResult {
        actions.append("approve \(key) \(sha)")
        return try actionResult.get()
    }

    private(set) var messageRequests: [TeamsMessageRequest] = []
    var messageReply: Result<TeamsMessageReply, AgentError> = .success(TeamsMessageReply(status: "sent"))
    func setMessageReply(_ next: Result<TeamsMessageReply, AgentError>) { messageReply = next }

    func teamsMessage(key: String, request: TeamsMessageRequest) async throws(AgentError) -> TeamsMessageReply {
        messageRequests.append(request)
        return try messageReply.get()
    }

    func mergeRequest(key: String) async throws(AgentError) -> MergeRequestDetail {
        detailCalls.append(key)
        activeDetailCalls += 1
        maxActiveDetailCalls = max(maxActiveDetailCalls, activeDetailCalls)
        defer { activeDetailCalls -= 1 }
        let gate = gates.removeValue(forKey: key)
        let result = detailResults[key] ?? .failure(.launchFailed)
        if let gate { await gate.wait() }
        return try result.get()
    }
}

@Test func reviewContractsDecode() throws {
    let reviews = try decodeDocument(ReviewListDocument.self, from: contract("reviews.v1.json"))
    #expect(reviews.mergeRequests.map(\.key) == ["g/p!7", "g/p!9"])
    #expect(reviews.mergeRequests.first?.draft == true)
    #expect(reviews.mergeRequests.first?.reviewers.first?.state == "UNREVIEWED")
    #expect(reviews.me == Person(username: "me", name: "Nata"))
    #expect(reviews.sections.map(\.group) == [.waiting, .drafts])
    let agent = try #require(reviews.mergeRequests.first?.agentReview)
    #expect(agent.id == 3 && agent.status == "ready" && agent.cli == "claude" && agent.isReady)
    #expect(agent.model == "claude-opus-5-5" && agent.startedAt == 1_792_148_500_000)
    #expect(agent.headSha?.hasPrefix("01234567") == true && agent.body?.hasPrefix("# Code review") == true)
    #expect(!agent.isActive && !agent.canRequeue)
    #expect(agent.activity == [])
    #expect(agent.previousSha == nil)
    let rereview = try #require(reviews.mergeRequests.last?.agentReview)
    #expect(rereview.previousSha == "0123456789abcdef0123456789abcdef01234567")
    #expect(rereview.headSha == "89abcdef0123456789abcdef0123456789abcdef")

    let mr = try decodeDocument(MergeRequestDetail.self, from: contract("mr-detail.v1.json"))
    #expect(mr.pipelineStatus == "RUNNING" && mr.additions == 3 && mr.deletions == 1)
    let pipeline = try #require(mr.pipeline)
    #expect(pipeline.iid == "41" && pipeline.isActive && pipeline.startedDate != nil && pipeline.finishedDate == nil)
    #expect(pipeline.stages.map(\.name) == ["test", "deploy"])
    #expect(pipeline.stages.first?.jobs.map(\.name) == ["unit", "lint"])
    #expect(pipeline.stages.first?.jobs.last?.url == nil)
    #expect(pipeline.progress == (1, 2))
    #expect(pipeline.currentStage?.name == "test")
    #expect(mr.files.map(\.diff?.isEmpty) == [false, nil])
    #expect(mr.discussions.count == 2)
    #expect(mr.comments.map(\.id) == ["gid://gitlab/Discussion/2"])
    #expect(mr.comments.first?.notes.first?.filePath == "src/a.ts")
    #expect(mr.comments.first?.notes.first?.date != nil)
    #expect(mr.updatedDate != nil)
    #expect(mr.squashOnMerge == true && mr.canApprove == true)
    #expect(mr.headSha == "0123456789abcdef0123456789abcdef01234567")
}

@MainActor @Test func anMRFromAnOlderAgentDecodesWithoutTheApproveFields() throws {
    var object = try #require(
        try JSONSerialization.jsonObject(with: contract("mr-detail.v1.json")) as? [String: Any])
    for field in ["squashOnMerge", "headSha", "canApprove"] { object[field] = nil }
    let mr = try decodeDocument(MergeRequestDetail.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(mr.squashOnMerge == nil && mr.headSha == nil && mr.canApprove == nil)
    #expect(!ReviewsModel(client: FakeReviewsClient(lists: [])).canApprove(mr))
}

@Test func diffLinesAreNumberedPerSide() {
    let lines = parseDiffLines("@@ -10,3 +20,4 @@ func\n a\n-b\n+c\n+d\n\\ No newline at end of file\n")
    #expect(lines.map(\.kind) == [.hunk, .context, .removed, .added, .added, .note])
    #expect(lines.map(\.oldNumber) == [nil, 10, 11, nil, nil, nil])
    #expect(lines.map(\.newNumber) == [nil, 20, nil, 21, 22, nil])
    #expect(lines[2].text == "b")
}

@Test func aMalformedHunkHeaderLeavesLinesUnnumbered() {
    let lines = parseDiffLines("@@ nonsense @@\n x\n+y")
    #expect(lines.map(\.kind) == [.hunk, .context, .added])
    #expect(lines.allSatisfy { $0.oldNumber == nil && $0.newNumber == nil })
}

@Test func messagesAreGroupedByWhoseMRTheyAreAbout() {
    func item(_ kind: String) -> OutboxItem {
        OutboxItem(
            id: 1, kind: kind, status: "sent", detail: "", recipientName: "r", mrKey: "g/p!1",
            mrTitle: "t", mrUrl: "https://x", text: nil, createdAt: 0, updatedAt: 0)
    }
    #expect(item("nudge").isAboutYourMR)
    #expect(item("reminder").isAboutYourMR)
    #expect(item("rereview").isAboutYourMR)
    #expect(!item("notice").isAboutYourMR)
    #expect(!item("something-new").isAboutYourMR)
}

@MainActor @Test func refreshSelectsTheFirstMRAndLoadsIt() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1", "g/p!2"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    #expect(model.selectedKey == "g/p!1")
    #expect(model.selectedDetail?.key == "g/p!1")
    #expect(model.loadingList == false && model.loadingKeys.isEmpty)
}

@MainActor @Test func selectingACachedMRDoesNotFetchItAgain() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1", "g/p!2"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setDetail("g/p!2", .success(try detail("g/p!2")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.select("g/p!2")
    await model.select("g/p!1")
    #expect(await client.detailCalls == ["g/p!1", "g/p!2"])
    #expect(model.selectedDetail?.key == "g/p!1")
}

@MainActor @Test func eightFreshSelectionsCanBeReselectedWithoutDetailReads() async throws {
    let keys = (1...8).map { "g/p!\($0)" }
    let client = FakeReviewsClient(lists: [.success(list(keys[0]))])
    for key in keys { await client.setDetail(key, .success(try detail(key))) }
    let model = ReviewsModel(client: client)
    await model.refresh()
    for key in keys.dropFirst() { await model.select(key) }
    for key in keys.reversed() { await model.select(key) }
    #expect(await client.detailCalls == keys)
    #expect(model.details.count == 8)
    #expect(model.selectedDetail?.key == keys[0])
}

@MainActor @Test func newestQueuedSelectionKeepsAtMostTwoDetailReads() async throws {
    let client = FakeReviewsClient(lists: [.success(list("A", "B", "C", "D", "E"))])
    let gateA = Gate()
    let gateB = Gate()
    await client.setDetail("A", .success(try detail("A")), gate: gateA)
    await client.setDetail("B", .success(try detail("B")), gate: gateB)
    let model = ReviewsModel(client: client)
    let selectA = Task { await model.loadDetail("A") }
    while await client.activeDetailCalls < 1 { await Task.yield() }
    let selectB = Task { await model.select("B") }
    while await client.activeDetailCalls < 2 { await Task.yield() }
    let selectC = Task { await model.select("C") }
    while model.queuedDetailKeyForTesting != "C" { await Task.yield() }
    let selectD = Task { await model.select("D") }
    while model.queuedDetailKeyForTesting != "D" { await Task.yield() }
    let selectE = Task { await model.select("E") }
    while model.queuedDetailKeyForTesting != "E" { await Task.yield() }

    await gateA.open()
    await gateB.open()
    await selectA.value
    await selectB.value
    await selectC.value
    await selectD.value
    await selectE.value

    #expect(await client.maxActiveDetailCalls <= 2)
    #expect(await client.detailCalls == ["A", "B", "E"])
    #expect(model.selectedKey == "E")
    #expect(model.loadingKeys.isEmpty)
}

@MainActor @Test func queuedSelectionAwaitsItsDetailRead() async throws {
    let client = FakeReviewsClient(lists: [.success(list("A", "B", "C"))])
    let gateA = Gate()
    let gateB = Gate()
    let gateC = Gate()
    await client.setDetail("A", .success(try detail("A")), gate: gateA)
    await client.setDetail("B", .success(try detail("B")), gate: gateB)
    await client.setDetail("C", .success(try detail("C")), gate: gateC)
    let model = ReviewsModel(client: client)
    let selectA = Task { await model.loadDetail("A") }
    while await client.activeDetailCalls < 1 { await Task.yield() }
    let selectB = Task { await model.select("B") }
    while await client.activeDetailCalls < 2 { await Task.yield() }
    let finished = CompletionProbe()
    let selectC = Task {
        await model.select("C")
        await finished.markFinished()
    }
    while model.queuedDetailKeyForTesting != "C" { await Task.yield() }

    await gateA.open()
    while !(await client.detailCalls.contains("C")) { await Task.yield() }
    #expect(!(await finished.isFinished))
    #expect(model.loadingKeys.contains("C"))

    await gateC.open()
    await selectC.value
    await gateB.open()
    await selectA.value
    await selectB.value

    #expect(await finished.isFinished)
    #expect(model.selectedDetail?.key == "C")
    #expect(model.loadingKeys.isEmpty)
}

@MainActor @Test func refreshReusesFreshSelectedDetailAndRetainsRecentDetails() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1", "g/p!2"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setDetail("g/p!2", .success(try detail("g/p!2")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.select("g/p!2")
    await model.refresh()
    #expect(await client.detailCalls == ["g/p!1", "g/p!2"])
    #expect(model.details["g/p!1"] != nil)
    #expect(model.selectedDetail?.key == "g/p!2")
}

@MainActor @Test func refreshReadsTheSelectedMRWhileTheListLoads() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1", "g/p!2"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setDetail("g/p!2", .success(try detail("g/p!2")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.select("g/p!2")
    let gate = Gate()
    await client.setListGate(gate)
    let refresh = Task { await model.refresh() }
    while await client.listCalls < 2 { await Task.yield() }
    // Bounded, so a refresh that waits for the list fails here instead of hanging.
    for _ in 0..<1_000 where await client.detailCalls.count < 2 { await Task.yield() }
    #expect(await client.detailCalls.count == 2)
    #expect(model.loadingList)
    await gate.open()
    await refresh.value
    #expect(await client.detailCalls == ["g/p!1", "g/p!2"])
    #expect(model.selectedDetail?.key == "g/p!2")
}

@MainActor @Test func aBackgroundRefreshKeepsTheApprovalOutcome() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.approve("g/p!1")
    let notice = model.approvalNotices["g/p!1"]
    await model.refresh()
    #expect(model.approvalNotices["g/p!1"] == notice)
}

@MainActor @Test func aFailedRefreshKeepsTheListAndAGoneMRIsDropped() async throws {
    let client = FakeReviewsClient(lists: [
        .success(list("g/p!1", "g/p!2")), .failure(.timedOut), .success(list("g/p!2")),
    ])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setDetail("g/p!2", .success(try detail("g/p!2")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.refresh()
    #expect(model.list?.mergeRequests.count == 2)
    #expect(model.errorText == Copy.agentTimedOut)
    await model.refresh()
    #expect(model.errorText == nil)
    #expect(model.selectedKey == "g/p!2")
    #expect(model.details["g/p!1"] == nil)
    #expect(model.selectedDetail?.key == "g/p!2")
}

@MainActor @Test func aFailedDetailLoadIsReportedForThatMROnly() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .failure(.failed(exitCode: 1)))
    let model = ReviewsModel(client: client)
    await model.refresh()
    #expect(model.detailErrors["g/p!1"] != nil)
    #expect(model.errorText == nil)
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await model.loadDetail("g/p!1")
    #expect(model.detailErrors["g/p!1"] == nil)
    #expect(model.selectedDetail != nil)
}

@MainActor @Test func detailRenderRevisionTracksAcceptedDiffInputsOnly() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1", "g/p!2"))])
    let original = try detail("g/p!1", ["headSha": "same", "files": [["oldPath": "a", "newPath": "a", "diff": "+x", "newFile": false, "renamedFile": false, "deletedFile": false]]])
    let changed = try detail("g/p!1", ["headSha": "same", "files": [["oldPath": "a", "newPath": "a", "diff": "+y", "newFile": false, "renamedFile": false, "deletedFile": false]]])
    await client.setDetail("g/p!1", .success(original))
    let model = ReviewsModel(client: client)
    await model.loadDetail("g/p!1")
    let first = model.detailRenderRevision(for: "g/p!1")
    await client.setDetail("g/p!1", .success(original))
    await model.loadDetail("g/p!1")
    #expect(model.detailRenderRevision(for: "g/p!1") == first)
    await client.setDetail("g/p!1", .success(changed))
    await model.loadDetail("g/p!1")
    #expect(model.detailRenderRevision(for: "g/p!1") != first)
    #expect(model.detailRenderRevision(for: "g/p!2") == 0)
}

@MainActor @Test func renderRevisionsFollowDetailEvictionAndRemoval() async throws {
    let client = FakeReviewsClient(lists: [.success(list())])
    let model = ReviewsModel(client: client)
    for index in 1...12 {
        let key = "g/p!\(index)"
        await client.setDetail(key, .success(try detail(key)))
        await model.select(key)
        #expect(model.detailRenderRevisions.count <= 8)
        #expect(Set(model.detailRenderRevisions.keys) == Set(model.details.keys))
        #expect(model.detailRenderRevision(for: key) > 0)
    }
    #expect(model.detailRenderRevision(for: "g/p!1") == 0)
    await model.select(nil)
    await model.refresh()
    #expect(model.details.isEmpty)
    #expect(model.detailRenderRevisions.isEmpty)
}

@MainActor @Test func anOlderDetailLoadDoesNotOverwriteANewerOne() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    let gate = Gate()
    await client.setDetail("g/p!1", .failure(.timedOut), gate: gate)
    let model = ReviewsModel(client: client)
    let first = Task { await model.loadDetail("g/p!1") }
    while await client.detailCalls.isEmpty { await Task.yield() }
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let second = Task { await model.loadDetail("g/p!1") }
    // Same-key callers join the active read and request one trailing read.
    await gate.open()
    await first.value
    await second.value
    #expect(model.details["g/p!1"] != nil)
    #expect(model.detailErrors["g/p!1"] == nil)
    #expect(model.loadingKeys.isEmpty)
    #expect(await client.detailCalls == ["g/p!1", "g/p!1"])
}

// MARK: - Grouping

private func review(
    _ key: String, draft: Bool = false, me state: String? = nil, others: [String] = []
) -> ReviewSummary {
    let mine = state.map { [ReviewerInfo(username: "me", name: "Me", state: $0)] } ?? []
    let rest = others.enumerated().map { ReviewerInfo(username: "r\($0.offset)", name: "R", state: $0.element) }
    return ReviewSummary(
        key: key, title: key, url: "https://x/\(key)", draft: draft,
        author: Person(username: "a", name: "A"), reviewers: mine + rest)
}

@Test func theListIsGroupedIntoWaitingReviewedApprovedAndDraftsInGitLabOrder() {
    let document = ReviewListDocument(
        version: 1, me: Person(username: "me", name: "Me"),
        mergeRequests: [
            review("g/p!1", me: "APPROVED"),
            review("g/p!2", me: "UNREVIEWED"),
            review("g/p!3", draft: true, me: "UNREVIEWED"),
            review("g/p!4", me: "REQUESTED_CHANGES"),
            review("g/p!5"),
        ])
    #expect(document.sections.map(\.group) == [.waiting, .reviewed, .approved, .drafts])
    #expect(document.sections.map { $0.items.map(\.key) } == [["g/p!2", "g/p!5"], ["g/p!4"], ["g/p!1"], ["g/p!3"]])
    #expect(document.myState(document.mergeRequests[0]) == "APPROVED")
    // Not listed among the reviewers: unknown, and counted as waiting like the badge does.
    #expect(document.myState(document.mergeRequests[4]) == nil)
}

@Test func aPostedAgentReviewMovesTheMRToReviewedUntilItChangesAgain() {
    func withAgent(_ key: String, _ status: String, me state: String = "UNREVIEWED", changed: Bool = false)
        -> ReviewSummary
    {
        let base = review(key, me: state)
        return ReviewSummary(
            key: key, title: key, url: base.url, draft: false, author: base.author, reviewers: base.reviewers,
            agentReview: AgentReviewInfo(id: 1, status: status),
            changedSinceReview: changed ? ChangedSinceReview(code: true, description: false) : nil)
    }
    let document = ReviewListDocument(
        version: 1, me: Person(username: "me", name: "Me"),
        mergeRequests: [
            withAgent("g/p!1", "posted"),
            withAgent("g/p!2", "posted", changed: true),
            withAgent("g/p!3", "ready"),
            withAgent("g/p!4", "posted", me: "REQUESTED_CHANGES", changed: true),
            withAgent("g/p!5", "failed", changed: true),
            withAgent("g/p!6", "posted", me: "APPROVED"),
        ])
    #expect(document.sections.map(\.group) == [.waiting, .reviewed, .approved])
    #expect(document.sections.map { $0.items.map(\.key) } == [["g/p!2", "g/p!3", "g/p!4", "g/p!5"], ["g/p!1"], ["g/p!6"]])
    #expect(document.tally == ReviewTally(waiting: 4, reviewed: 2, drafts: 0))
    #expect(!document.shortcuts().map(\.mr.key).contains("g/p!1"))
}

@Test func emptyGroupsAreLeftOutAndAListWithoutMeIsOneUngroupedSection() {
    let me = Person(username: "me", name: "Me")
    let reviewedOnly = ReviewListDocument(version: 1, me: me, mergeRequests: [review("g/p!1", me: "APPROVED")])
    #expect(reviewedOnly.sections.map(\.group) == [.approved])
    #expect(ReviewListDocument(version: 1, me: me, mergeRequests: []).sections.isEmpty)
    let older = ReviewListDocument(version: 1, mergeRequests: [review("g/p!1", draft: true), review("g/p!2")])
    #expect(older.sections == [ReviewSection(group: .all, items: older.mergeRequests)])
    #expect(older.myState(older.mergeRequests[1]) == nil)
}

@Test func approvalsCountApprovedReviewersOutOfAll() {
    let mr = review("g/p!1", me: "UNREVIEWED", others: ["APPROVED", "REQUESTED_CHANGES"])
    #expect(mr.approvals == (1, 3))
    #expect(review("g/p!2").approvals == (0, 0))
}

@MainActor @Test func refreshSelectsTheFirstMrThatWaitsForYou() async {
    let document = ReviewListDocument(
        version: 1, me: Person(username: "me", name: "Me"),
        mergeRequests: [review("g/p!1", me: "APPROVED"), review("g/p!2", me: "UNREVIEWED")])
    let model = ReviewsModel(client: FakeReviewsClient(lists: [.success(document)]))
    await model.refresh()
    #expect(model.selectedKey == "g/p!2")
}

// MARK: - Agent Review

private func withAgent(_ status: String?, retryAt: Int? = nil) -> ReviewListDocument {
    ReviewListDocument(
        version: 1, me: Person(username: "me", name: "Me"),
        mergeRequests: [
            ReviewSummary(
                key: "g/p!1", title: "T", url: "https://x/1", draft: false, author: Person(username: "a", name: "A"),
                reviewers: [], agentReview: status.map { AgentReviewInfo(id: 9, status: $0, retryAt: retryAt) })
        ])
}

/// It can wait for hours, for example overnight without a network.
@MainActor @Test func aReviewThatWaitsToTryAgainDoesNotKeepThePageRefreshing() async {
    let later = Int(Date.now.timeIntervalSince1970 * 1000) + 600_000
    let model = ReviewsModel(
        client: FakeReviewsClient(lists: [
            .success(withAgent("queued", retryAt: later)), .success(withAgent("queued", retryAt: 1)),
        ]))
    await model.refresh()
    #expect(!model.hasActiveAgentReview && model.refreshSeconds == 30)
    #expect(model.agentReview(for: "g/p!1")?.isActive == true)
    // Its time has come: it starts any moment.
    await model.refresh()
    #expect(model.hasActiveAgentReview && model.agentReview(for: "g/p!1")?.retryDate == nil)
}

@MainActor @Test func queueingAReviewCallsTheAgentSaysWhatHappenedAndReadsTheListAgain() async {
    let client = FakeReviewsClient(lists: [.success(withAgent(nil)), .success(withAgent("queued"))])
    let model = ReviewsModel(client: client)
    await model.refresh()
    #expect(!model.hasActiveAgentReview)
    await model.queueAgentReview("g/p!1")
    #expect(await client.actions == ["queue g/p!1"])
    #expect(model.agentBanner == Copy.agentReviewOutcome("queued"))
    #expect(model.agentReview(for: "g/p!1")?.status == "queued")
    #expect(model.hasActiveAgentReview)
    #expect(model.agentBusyKeys.isEmpty)
}

@MainActor @Test func postingNeedsAReadyReviewAndDiscardUsesTheReviewId() async {
    let client = FakeReviewsClient(lists: [.success(withAgent("running"))])
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.postAgentReview("g/p!1", inline: false)
    #expect(await client.actions.isEmpty)

    await client.setLists([.success(withAgent("ready"))])
    await model.refresh()
    await client.setActionResult(.success(ActionResult(code: "posted")))
    await model.postAgentReview("g/p!1", inline: false)
    #expect(await client.actions == ["post 9"])
    #expect(model.agentBanner == "Review posted to GitLab.")
    await model.postAgentReview("g/p!1", inline: true)
    await model.discardAgentReview("g/p!1")
    #expect(await client.actions == ["post 9", "post 9 inline", "discard 9"])
}

@MainActor @Test func cancelStopsOnlyAQueuedOrRunningReviewAndCanBeReviewedAgain() async {
    let client = FakeReviewsClient(lists: [.success(withAgent("posting"))])
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.cancelAgentReview("g/p!1")
    #expect(await client.actions.isEmpty)

    await client.setLists([.success(withAgent("running")), .success(withAgent("cancelled"))])
    await model.refresh()
    await client.setActionResult(.success(ActionResult(code: "cancelled")))
    await model.cancelAgentReview("g/p!1")
    #expect(await client.actions == ["cancel 9"])
    #expect(model.agentBanner == "Review cancelled.")
    #expect(!model.hasActiveAgentReview)
    #expect(model.offersReview(for: "g/p!1"))
    #expect(AgentReviewInfo(id: 1, status: "queued").isCancellable)
    #expect(!AgentReviewInfo(id: 1, status: "ready").isCancellable)
}

@MainActor @Test func aFailedAgentActionShowsTheError() async {
    let client = FakeReviewsClient(lists: [.success(withAgent("ready"))])
    await client.setActionResult(.failure(.timedOut))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.postAgentReview("g/p!1", inline: true)
    #expect(model.agentBanner == Copy.agentTimedOut)
}

@Test func agentReviewStatesSayWhatCanHappenNext() {
    #expect(AgentReviewInfo(id: 1, status: "queued").isActive)
    #expect(AgentReviewInfo(id: 1, status: "posting").isActive)
    #expect(AgentReviewInfo(id: 1, status: "failed").canRequeue)
    #expect(AgentReviewInfo(id: 1, status: "posted").canRequeue)
    #expect(!AgentReviewInfo(id: 1, status: "ready").canRequeue)
    #expect(Copy.agentReviewBadge("discarded") == nil)
    #expect(Copy.agentReviewStatus("queued", retryTime: "14:05") == "Waiting: tries again at 14:05")
    #expect(Copy.agentReviewBadge("queued", retryTime: "14:05") == "Agent review tries again at 14:05")
}

@Test func theRunningLineNamesTheCliTheModelAndHowLongItRuns() {
    let now = Date(timeIntervalSince1970: 1_000)
    #expect(Copy.runningLine(cli: "claude", model: "opus", since: 1_000_000 - 3 * 60_000 - 5_000, now: now)
        == "Claude Code · opus · for 3 min")
    #expect(Copy.runningLine(cli: "codex", model: nil, since: 999_000, now: now) == "Codex · just started")
    #expect(Copy.runningLine(cli: "codex", model: nil, since: 1_000_000 - 75 * 60_000, now: now)
        == "Codex · for 1 h 15 min")
    #expect(Copy.agentReviewMeta(cli: "claude", model: "claude-opus-5-5", sha: "0123456789")
        == "By Claude Code (claude-opus-5-5) at commit 01234567")
    #expect(Copy.agentReviewBadge("queued") == "Agent review queued")
    #expect(Copy.agentReviewBadge("running") == "Agent reviewing now")
}

@MainActor @Test func approvingUsesTheCommitOnScreenKeepsTheOutcomeAndReadsTheMRAgain() async throws {
    let sha = "0123456789abcdef0123456789abcdef01234567"
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setActionResult(.success(ActionResult(code: "approved")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.approve("g/p!1")
    #expect(await client.actions == ["approve g/p!1 \(sha)"])
    #expect(await client.detailCalls == ["g/p!1", "g/p!1"])
    #expect(model.approvalNotices["g/p!1"] == "Approved on GitLab.")
    #expect(model.approvingKeys.isEmpty)
    await model.loadDetail("g/p!1")
    #expect(model.approvalNotices["g/p!1"] == nil)
}

@MainActor @Test func aPushSinceOpeningIsReported() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setActionResult(.success(ActionResult(code: "head-changed")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.approve("g/p!1")
    #expect(model.approvalNotices["g/p!1"] == Copy.approveOutcome("head-changed"))
}

@MainActor @Test func approveIsNotOfferedWhenGitLabSaysNoOrYouAlreadyApproved() async throws {
    let me = Person(username: "bob", name: "Bob")
    let mine = ReviewListDocument(version: 1, me: me, mergeRequests: [summary("g/p!1"), summary("g/p!2")])
    let client = FakeReviewsClient(lists: [.success(mine)])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setDetail("g/p!2", .success(try detail("g/p!2", ["approvedBy": [], "canApprove": false])))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.select("g/p!2")
    let approved = try #require(model.details["g/p!1"])
    let refused = try #require(model.details["g/p!2"])
    #expect(model.isApprovedByMe(approved) && !model.canApprove(approved))
    #expect(!model.isApprovedByMe(refused) && !model.canApprove(refused))
    await model.approve("g/p!1")
    await model.approve("g/p!2")
    #expect(await client.actions.isEmpty)
}

@Test func theProjectURLIsTheMergeRequestURLBeforeItsDashPath() throws {
    #expect(try detail("g/p!7", ["url": "https://gitlab.example/g/sub/p/-/merge_requests/7"]).projectURL
        == "https://gitlab.example/g/sub/p")
    #expect(try detail("g/p!7", ["url": "https://gitlab.example/odd"]).projectURL == nil)
}

@Test func anOlderAgentSendsNoPreviousSha() throws {
    let json = Data(
        """
        {"id": 1, "status": "ready", "headSha": "abc", "detail": "", "createdAt": 1, "updatedAt": 2}
        """.utf8)
    let review = try JSONDecoder().decode(AgentReviewInfo.self, from: json)
    #expect(review.previousSha == nil && review.headSha == "abc")
    #expect(AgentReviewInfo(id: 1, status: "ready", previousSha: "abc").previousSha == "abc")
}

@Test func theMergeRequestPageOffersAnotherReviewOnlyWhenThereIsSomethingNewToReview() {
    func mr(_ status: String?, changed: Bool = false) -> ReviewSummary {
        ReviewSummary(
            key: "g/p!1", title: "t", url: "https://x", draft: false, author: Person(username: "a", name: "A"),
            reviewers: [], agentReview: status.map { AgentReviewInfo(id: 1, status: $0) },
            changedSinceReview: changed ? ChangedSinceReview(code: true, description: false) : nil)
    }
    #expect(mr(nil).offersReview)
    #expect(!mr("posted").offersReview)
    #expect(mr("posted", changed: true).offersReview)
    for status in ["failed", "skipped", "discarded"] { #expect(mr(status).offersReview, "\(status)") }
    for status in ["queued", "running", "ready", "posting"] { #expect(!mr(status, changed: true).offersReview, "\(status)") }
}

@Test func aMergeRequestReadyToApproveIsMarked() throws {
    let list = try decodeDocument(ReviewListDocument.self, from: contract("reviews.v1.json"))
    #expect(list.mergeRequests.map(\.readyToApprove) == [false, false])
    let older = Data("""
        {"key": "g/p!2", "title": "t", "url": "https://x", "draft": false, "author": {"username": "a", "name": "A"}, "reviewers": []}
        """.utf8)
    #expect(try JSONDecoder().decode(ReviewSummary.self, from: older).readyToApprove == false)
    #expect(Copy.readyToApprove == "Ready to approve: nothing serious left")
}

@Test func aRereviewIsLabelled() {
    #expect(Copy.agentRereviewLabel == "Re-review")
}

@Test func theListSaysHowAnMergeRequestChangedSinceTheAgentsReview() throws {
    let list = try decodeDocument(ReviewListDocument.self, from: contract("reviews.v1.json"))
    #expect(list.mergeRequests.first?.changedSinceReview == nil)
    let changed = try #require(list.mergeRequests.last?.changedSinceReview)
    #expect(changed == ChangedSinceReview(code: true, description: false))
    #expect(Copy.changedSinceReview(changed) == "Code changed since review")
    #expect(Copy.changedSinceReview(ChangedSinceReview(code: false, description: true)) == "Description changed since review")
    #expect(Copy.changedSinceReview(ChangedSinceReview(code: true, description: true)) == "Code and description changed since review")
    // The row offers Re-review only while no review is queued, running, ready or being posted.
    #expect(list.mergeRequests.last?.offersRereview == true)
    let open = ReviewSummary(
        key: "g/p!1", title: "t", url: "https://x", draft: false, author: Person(username: "a", name: "A"),
        reviewers: [], agentReview: AgentReviewInfo(id: 1, status: "ready"), changedSinceReview: ChangedSinceReview(code: true, description: false))
    #expect(!open.offersRereview)
    let unchanged = ReviewSummary(
        key: "g/p!1", title: "t", url: "https://x", draft: false, author: Person(username: "a", name: "A"), reviewers: [])
    #expect(!unchanged.offersRereview)
    let older = Data("""
        {"key": "g/p!2", "title": "t", "url": "https://x", "draft": false, "author": {"username": "a", "name": "A"}, "reviewers": []}
        """.utf8)
    #expect(try JSONDecoder().decode(ReviewSummary.self, from: older).changedSinceReview == nil)
}

@Test func aSummaryReadsWhenTheMergeRequestWasOpened() throws {
    let list = try decodeDocument(ReviewListDocument.self, from: contract("reviews.v1.json"))
    #expect(list.mergeRequests.first?.createdDate == Date(timeIntervalSince1970: 1_791_968_400))
    #expect(ReviewSummary(
        key: "g/p!1", title: "t", url: "https://x", draft: false, author: Person(username: "a", name: "A"),
        reviewers: []).createdDate == nil)
}

@Test func aRunningReviewsActivityDecodesAndAnOlderCliHasNone() throws {
    let running = #"{"id":1,"status":"running","detail":"","createdAt":0,"updatedAt":0,"activity":[{"at":1792148400000,"text":"Reading src/a.ts"}]}"#
    let review = try JSONDecoder().decode(AgentReviewInfo.self, from: Data(running.utf8))
    #expect(review.activity == [ReviewActivityLine(at: 1_792_148_400_000, text: "Reading src/a.ts")])
    let older = #"{"id":1,"status":"running","detail":"","createdAt":0,"updatedAt":0}"#
    #expect(try JSONDecoder().decode(AgentReviewInfo.self, from: Data(older.utf8)).activity == nil)
}

@MainActor @Test func thePageRefreshesEvery3SecondsWhileAReviewRuns() async {
    for (status, seconds) in [("running", 3), ("queued", 15), ("posting", 15), ("ready", 30)] {
        let model = ReviewsModel(client: FakeReviewsClient(lists: [.success(withAgent(status))]))
        await model.refresh()
        #expect(model.refreshSeconds == seconds, "\(status)")
    }
}

@MainActor @Test func onlyASuccessfulApprovalCountsForTheCelebration() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setActionResult(.success(ActionResult(code: "head-changed")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.approve("g/p!1")
    #expect(model.approvedCount == 0)
    await client.setActionResult(.success(ActionResult(code: "approved")))
    await model.approve("g/p!1")
    #expect(model.approvedCount == 1)
}

@Test func theListSaysWhyAnAutomaticRereviewHasNotRun() throws {
    let list = try decodeDocument(ReviewListDocument.self, from: contract("reviews.v1.json"))
    #expect(list.mergeRequests.first?.rereviewWaiting == nil)
    let waiting = try #require(list.mergeRequests.last?.rereviewWaiting)
    #expect(waiting == RereviewWaiting(reason: "waiting", dueAt: 1_792_152_800_000))
    #expect(waiting.dueDate == Date(timeIntervalSince1970: 1_792_152_800))
    #expect(Copy.rereviewWaiting(waiting, dueTime: "15:20") == "Auto re-review due at 15:20")
    #expect(Copy.rereviewWaiting(RereviewWaiting(reason: "daily-cap"), dueTime: nil) == "Auto re-review held: daily review cap reached")
    #expect(Copy.rereviewWaiting(RereviewWaiting(reason: "approved"), dueTime: nil) == "No auto re-review: approved")
    #expect(Copy.rereviewWaiting(RereviewWaiting(reason: "draft"), dueTime: nil) == "No auto re-review while it is a draft")
    #expect(Copy.rereviewWaiting(RereviewWaiting(reason: "later"), dueTime: nil) == nil)
    let older = Data("""
        {"key": "g/p!2", "title": "t", "url": "https://x", "draft": false, "author": {"username": "a", "name": "A"}, "reviewers": []}
        """.utf8)
    #expect(try JSONDecoder().decode(ReviewSummary.self, from: older).rereviewWaiting == nil)
}

// MARK: - Tabs

private func tabbedList(me: Bool = true) throws -> ReviewListDocument {
    let mine = #"{"key":"g/p!8","title":"Mine: login","url":"https://x","draft":false,"reviewers":[],"approvedByAll":false}"#
    let json = """
        {"version":1,"mergeRequests":[],"yourMergeRequests":[\(mine)]}
        """
    let yours = try decodeDocument(ReviewListDocument.self, from: Data(json.utf8)).yourMergeRequests
    return ReviewListDocument(
        version: 1, me: me ? Person(username: "me", name: "Me") : nil,
        mergeRequests: [
            review("g/p!1", me: "APPROVED"), review("g/p!2", me: "UNREVIEWED"), review("g/p!3", draft: true),
            review("g/p!4", me: "REQUESTED_CHANGES"),
        ],
        yourMergeRequests: yours)
}

@Test func eachCategoryOfTheMRsYouReviewIsItsOwnTab() throws {
    let list = try tabbedList()
    #expect(list.tabs == [.waiting, .reviewed, .approved, .drafts])
    #expect(list.keys(in: .waiting) == ["g/p!2"])
    #expect(list.keys(in: .reviewed) == ["g/p!4"])
    #expect(list.keys(in: .approved) == ["g/p!1"])
    #expect(list.keys(in: .drafts) == ["g/p!3"])
    #expect(list.group(containing: "g/p!1") == .approved)
    #expect(list.group(containing: "g/p!8") == nil)
    #expect(list.group(containing: "g/p!99") == nil)
    #expect(list.keys(in: ReviewScope.mine) == ["g/p!8"])
    #expect(list.keys(in: ReviewScope.reviewing) == ["g/p!2", "g/p!4", "g/p!1", "g/p!3"])
}

@Test func searchNarrowsEveryTabAndTabsStayEvenWhenEmpty() throws {
    let list = try tabbedList()
    #expect(list.keys(in: ReviewScope.mine, matching: "login") == ["g/p!8"])
    #expect(list.keys(in: ReviewScope.mine, matching: "p!2").isEmpty)
    #expect(list.keys(in: .waiting, matching: "p!2") == ["g/p!2"])
    #expect(list.keys(in: .waiting, matching: "p!1").isEmpty)
    // Search does not move an MR to another tab.
    #expect(list.group(containing: "g/p!2") == .waiting)
}

@Test func aListWithoutMeHasOneTabForTheMRsYouReview() throws {
    let list = try tabbedList(me: false)
    #expect(list.tabs == [.all])
    #expect(list.keys(in: .all) == ["g/p!1", "g/p!2", "g/p!3", "g/p!4"])
}

@MainActor @Test func eachPageSelectsItsOwnFirstMRAndKeepsOneItLists() async throws {
    let client = FakeReviewsClient(lists: [.success(try tabbedList())])
    let model = ReviewsModel(client: client)
    await model.refresh()
    #expect(model.selectedKey == "g/p!2")
    await model.show(.mine)
    #expect(model.selectedKey == "g/p!8")
    await model.show(.mine)
    #expect(model.selectedKey == "g/p!8")
    await model.select("g/p!1")
    await model.show(.reviewing)
    #expect(model.selectedKey == "g/p!1")

    let fresh = ReviewsModel(client: client)
    await fresh.show(.mine)
    await fresh.refresh()
    #expect(fresh.selectedKey == "g/p!8")
}

@MainActor @Test func aTeamsMessageIsDraftedThenSentAndAFailureSaysWhy() async throws {
    let client = FakeReviewsClient(lists: [])
    await client.setMessageReply(.success(TeamsMessageReply(status: "draft", text: "Halo Bob")))
    let model = ReviewsModel(client: client)
    #expect(await model.draftMessage("g/p!1", to: "bob", template: "nudge").text == "Halo Bob")
    await client.setMessageReply(.success(TeamsMessageReply(status: "sent")))
    #expect(await model.sendMessage("g/p!1", to: "bob", template: "nudge", text: "Hi").status == "sent")
    #expect(
        await client.messageRequests == [
            TeamsMessageRequest(to: "bob", template: "nudge", text: nil, send: false),
            TeamsMessageRequest(to: "bob", template: "nudge", text: "Hi", send: true),
        ])
    await client.setMessageReply(.failure(.launchFailed))
    let failed = await model.sendMessage("g/p!1", to: "bob", template: "nudge", text: "Hi")
    #expect(failed.status == "failed" && failed.message != nil)
    let encoded = try JSONEncoder().encode(TeamsMessageRequest(to: "bob", template: "nudge", text: nil, send: false))
    #expect(String(decoding: encoded, as: UTF8.self).contains(#""text":null"#))
}

@MainActor @Test func aRunningPipelineOnTheSelectedMRRefreshesEveryTenSeconds() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    #expect(model.refreshSeconds == 10)
    await client.setDetail("g/p!1", .success(try detail("g/p!1", ["pipeline": NSNull()])))
    await model.refresh(reason: .manual)
    #expect(model.refreshSeconds == 30)
}

@MainActor @Test func aRefreshThatChangesNothingDoesNotRedrawTheListOrTheMR() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1", "g/p!2"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    let redrawn = Mutex(false)
    withObservationTracking {
        _ = model.list
        _ = model.details
        _ = model.detailErrors
        _ = model.errorText
        _ = model.selectedKey
    } onChange: {
        redrawn.withLock { $0 = true }
    }
    await model.refresh(reason: .manual)
    #expect(!redrawn.withLock { $0 })
    #expect(await client.detailCalls == ["g/p!1", "g/p!1"])
}

// MARK: - Teams message choices

@Test func aMessageFromYourMRGoesToItsReviewersAndAsksThemToReview() throws {
    let me = Person(username: "me", name: "Nata")
    let mr = try detail("g/p!1", [
        "author": ["username": "me", "name": "Nata"],
        "reviewers": [
            ["username": "bob", "name": "Bob", "state": "UNREVIEWED"],
            ["username": "rina", "name": "Rina", "state": "APPROVED"],
        ],
    ])
    let people = TeamsMessageChoices.recipients(mr, me: me, yours: true)
    #expect(people.map(\.username) == ["bob", "rina"])
    #expect(TeamsMessageChoices.templates(yours: true) == ["nudge", "reminder", "rereview"])
    #expect(TeamsMessageChoices.defaultTemplate(for: people[0], in: mr, me: me, yours: true) == "nudge")
    #expect(TeamsMessageChoices.defaultTemplate(for: people[1], in: mr, me: me, yours: true) == "rereview")
}

@Test func aMessageFromAnotherMRGoesToItsAuthorFirstWithTheNoticeOfYourReview() throws {
    let me = Person(username: "me", name: "Nata")
    func mr(_ state: String) throws -> MergeRequestDetail {
        try detail("g/p!1", [
            "author": ["username": "alice", "name": "Alice"],
            "reviewers": [
                ["username": "me", "name": "Nata", "state": state],
                ["username": "bob", "name": "Bob", "state": "UNREVIEWED"],
            ],
        ])
    }
    let people = TeamsMessageChoices.recipients(try mr("APPROVED"), me: me, yours: false)
    #expect(people.map(\.username) == ["alice", "bob"] && people[0].isAuthor && !people[1].isAuthor)
    #expect(TeamsMessageChoices.templates(yours: false) == ["notice.comments", "notice.changes", "notice.approved"])
    let alice = people[0]
    #expect(TeamsMessageChoices.defaultTemplate(for: alice, in: try mr("APPROVED"), me: me, yours: false) == "notice.approved")
    #expect(TeamsMessageChoices.defaultTemplate(for: alice, in: try mr("REQUESTED_CHANGES"), me: me, yours: false) == "notice.changes")
    #expect(TeamsMessageChoices.defaultTemplate(for: alice, in: try mr("REVIEWED"), me: me, yours: false) == "notice.comments")
}

@Test func aPipelineThatPassedIsCompleteAndManualJobsDoNotCount() throws {
    let json = """
        {"iid":"1","status":"SUCCESS","url":"https://x","startedAt":null,"finishedAt":null,"stages":[
          {"name":"build","status":"SUCCESS","jobs":[
            {"name":"a","status":"SUCCESS","allowFailure":false,"url":null,"startedAt":null,"finishedAt":null},
            {"name":"lint","status":"FAILED","allowFailure":true,"url":null,"startedAt":null,"finishedAt":null}]},
          {"name":"deploy","status":"MANUAL","jobs":[
            {"name":"prod","status":"MANUAL","allowFailure":false,"url":null,"startedAt":null,"finishedAt":null}]}]}
        """
    let pipeline = try JSONDecoder().decode(PipelineDetail.self, from: Data(json.utf8))
    #expect(pipeline.progress == (2, 2))
    #expect(pipeline.currentStage == nil && !pipeline.isActive)
}

// MARK: - Skill and model picker

private func options() throws -> ReviewOptions {
    try decodeDocument(ReviewOptions.self, from: contract("review-options.v1.json"))
}

@Test func reviewOptionsDecodeTheContract() throws {
    let doc = try options()
    #expect(doc.cli == "claude")
    #expect(doc.defaults == ReviewOptions.Defaults(skill: "madhani:madhani-code-review", model: "sonnet"))
    #expect(doc.skills.map(\.name) == ["madhani:madhani-code-review", "notes"])
    #expect(doc.skills.first?.plugin == "madhani" && doc.skills.first?.missing == false)
    #expect(doc.skills.first?.shortName == "madhani-code-review")
    #expect(doc.models.map(\.name) == ["opus", "sonnet", "haiku"])
    #expect(doc.model(named: "opus")?.label == "Opus")
    let reviews = try decodeDocument(ReviewListDocument.self, from: contract("reviews.v1.json"))
    #expect(reviews.mergeRequests.map { $0.agentReview?.skill } == ["madhani:madhani-code-review", nil])
}

@Test func skillSearchMatchesEveryWordInNameOrDescription() throws {
    let doc = try options()
    #expect(doc.skills(matching: "  ").count == 2)
    #expect(doc.skills(matching: "TAKES notes").map(\.name) == ["notes"])
    #expect(doc.skills(matching: "madhani review").map(\.name) == ["madhani:madhani-code-review"])
    #expect(doc.skills(matching: "flutter").isEmpty)
}

@Test func aChoiceEqualToTheDefaultIsSentAsNoChoice() {
    let defaults = ReviewOptions.Defaults(skill: "a:go", model: "sonnet")
    #expect(ReviewChoice(skill: "a:go", model: "sonnet").relative(to: defaults) == ReviewChoice())
    #expect(ReviewChoice(skill: "a:flutter", model: "sonnet").relative(to: defaults) == ReviewChoice(skill: "a:flutter"))
    #expect(ReviewChoice(skill: "a:go", model: "opus").relative(to: defaults).arguments == ["--model", "opus"])
    #expect(ReviewChoice(skill: "a:x", model: "opus").arguments == ["--skill", "a:x", "--model", "opus"])
    #expect(ReviewChoice().arguments.isEmpty)
}

@Test func modelNamesAreCheckedLikeTheAgentDoes() {
    #expect(ReviewChoice.isValidModel("claude-opus-5-5"))
    #expect(ReviewChoice.isValidModel("gpt-6.1-sol"))
    #expect(ReviewChoice.isValidModel("us.anthropic/x:1[1m]"))
    #expect(!ReviewChoice.isValidModel("-x"))
    #expect(!ReviewChoice.isValidModel(""))
    #expect(!ReviewChoice.isValidModel("two words"))
}

@MainActor @Test func queueingWithAChoicePassesItOn() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!7"))])
    let model = ReviewsModel(client: client)
    await model.queueAgentReview("g/p!7", choice: ReviewChoice(skill: "a:flutter", model: "opus"))
    await model.queueAgentReview("g/p!7")
    #expect(await client.actions == ["queue g/p!7 --skill a:flutter --model opus", "queue g/p!7"])
    await client.setActionResult(.success(ActionResult(code: "bad-skill")))
    await model.queueAgentReview("g/p!7", choice: ReviewChoice(skill: "gone"))
    #expect(model.agentBanner == "That skill is not installed any more. Pick another one.")
}

@MainActor @Test func theOptionsLoaderKeepsTheLastGoodDocumentOnFailure() async throws {
    let client = FakeReviewsClient(lists: [])
    let doc = try options()
    await client.setOptionResults([.success(doc), .failure(.launchFailed)])
    let loader = ReviewOptionsLoader(client: client)
    await loader.load()
    #expect(loader.options == doc && loader.errorText == nil && !loader.loading)
    await loader.load(cli: "codex")
    #expect(loader.options == doc && loader.errorText != nil)
    #expect(await client.optionCalls == [nil, "codex"])
}

@Test func theReviewMetaNamesTheSkill() {
    #expect(
        Copy.agentReviewMeta(cli: "claude", model: "opus", sha: "0123456789", skill: "a:go")
            == "By Claude Code (opus), following a:go at commit 01234567")
    #expect(Copy.agentReviewMeta(cli: "claude", model: nil, sha: nil) == "By Claude Code")
}

@MainActor @Test func openingTheAppStartsTheRereviewsThatOnlyWaitForThePushToSettle() async {
    func waiting(_ key: String, _ reason: String) -> ReviewSummary {
        ReviewSummary(
            key: key, title: "T", url: "https://x/\(key)", draft: false, author: Person(username: "a", name: "A"),
            reviewers: [], rereviewWaiting: RereviewWaiting(reason: reason, dueAt: reason == "waiting" ? 1 : nil))
    }
    let doc = ReviewListDocument(
        version: 1,
        mergeRequests: [
            waiting("g/p!1", "waiting"), waiting("g/p!2", "daily-cap"), waiting("g/p!3", "approved"),
            waiting("g/p!4", "draft"), summary("g/p!5"), waiting("g/p!6", "waiting"),
        ])
    let client = FakeReviewsClient(lists: [.success(doc)])
    let model = ReviewsModel(client: client)
    await model.runWaitingRereviews()
    #expect(await client.actions == ["queue g/p!1 --auto", "queue g/p!6 --auto"])
    await client.setActionResult(.success(ActionResult(code: "daily-cap")))
    await model.runWaitingRereviews()
    #expect(model.agentBanner == "Not queued: automatic reviews reached review.maxPerDay for today.")

    await client.setLists([.failure(.launchFailed)])
    let offline = ReviewsModel(client: client)
    await offline.runWaitingRereviews()
    #expect(await client.actions.count == 4)
}

@Test func aPostedReviewStillCountsWhenALaterRunWasSkipped() throws {
    func row(_ key: String, posted: Bool) -> ReviewSummary {
        ReviewSummary(
            key: key, title: "T", url: "https://x/\(key)", draft: false, author: Person(username: "a", name: "A"),
            reviewers: [ReviewerInfo(username: "me", name: "Me", state: "UNREVIEWED")],
            agentReview: AgentReviewInfo(id: 9, status: "skipped"), agentReviewPosted: posted)
    }
    let doc = ReviewListDocument(
        version: 1, me: Person(username: "me", name: "Me"), mergeRequests: [row("g/p!1", posted: true), row("g/p!2", posted: false)])
    #expect(doc.sections.map(\.group) == [.waiting, .reviewed])
    #expect(doc.sections.first?.items.map(\.key) == ["g/p!2"])

    let golden = try decodeDocument(ReviewListDocument.self, from: contract("reviews.v1.json"))
    #expect(golden.mergeRequests.map(\.agentReviewPosted) == [false, true])
    #expect(golden.mergeRequests.map { $0.agentReview?.repeats.map(\.lessonId) } == [[], [1]])
    let older = Data("""
        {"key": "g/p!2", "title": "t", "url": "https://x", "draft": false, "author": {"username": "a", "name": "A"}, "reviewers": []}
        """.utf8)
    #expect(try JSONDecoder().decode(ReviewSummary.self, from: older).agentReviewPosted == false)
}



@MainActor @Test func idleAutomaticRefreshesReuseDetailsUntilThirtySeconds() async throws {
    let client = FakeReviewsClient(lists: Array(repeating: .success(list("g/p!1")), count: 11))
    await client.setDetail("g/p!1", .success(try detail("g/p!1", ["pipeline": NSNull()])))
    let clock = Mutex(Date(timeIntervalSince1970: 0))
    let model = ReviewsModel(client: client, now: { clock.withLock { $0 } })

    await model.refresh(reason: .automatic)
    for second in stride(from: 3, through: 27, by: 3) {
        clock.withLock { $0 = Date(timeIntervalSince1970: TimeInterval(second)) }
        await model.refresh(reason: .automatic)
    }
    #expect(await client.detailCalls == ["g/p!1"])

    clock.withLock { $0 = Date(timeIntervalSince1970: 30) }
    await model.refresh(reason: .automatic)
    #expect(await client.detailCalls == ["g/p!1", "g/p!1"])
}

@MainActor @Test func activePipelineAutomaticRefreshesReuseDetailsUntilTenSeconds() async throws {
    let client = FakeReviewsClient(lists: Array(repeating: .success(list("g/p!1")), count: 3))
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let clock = Mutex(Date(timeIntervalSince1970: 0))
    let model = ReviewsModel(client: client, now: { clock.withLock { $0 } })

    await model.refresh(reason: .automatic)
    for second in [3, 6, 9] {
        clock.withLock { $0 = Date(timeIntervalSince1970: TimeInterval(second)) }
        await model.refresh(reason: .automatic)
    }
    #expect(await client.detailCalls == ["g/p!1"])

    clock.withLock { $0 = Date(timeIntervalSince1970: 10) }
    await model.refresh(reason: .automatic)
    #expect(await client.detailCalls == ["g/p!1", "g/p!1"])
}

@MainActor @Test func manualRefreshBypassesDetailFreshness() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1")), .success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1", ["pipeline": NSNull()])))
    let clock = Mutex(Date(timeIntervalSince1970: 0))
    let model = ReviewsModel(client: client, now: { clock.withLock { $0 } })

    await model.refresh(reason: .automatic)
    clock.withLock { $0 = Date(timeIntervalSince1970: 1) }
    await model.refresh(reason: .manual)
    #expect(await client.detailCalls == ["g/p!1", "g/p!1"])
}

@MainActor @Test func overlappingRefreshesShareReads() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let model = ReviewsModel(client: client)
    async let a: Void = model.refresh()
    async let b: Void = model.refresh()
    async let c: Void = model.refresh()
    _ = await (a, b, c)
    #expect(await client.listCalls == 1)
    #expect(await client.detailCalls == ["g/p!1"])
}

@MainActor @Test func actionQueuesOneTrailingRead() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let model = ReviewsModel(client: client)
    await model.refresh()
    await model.refresh(reason: .action)
    #expect(await client.detailCalls.count == 2)
}

@MainActor @Test func detailsCacheRemainsBounded() async throws {
    let keys = (1...10).map { "g/p!\($0)" }
    let client = FakeReviewsClient(lists: [.success(list(keys[0]))])
    for key in keys { await client.setDetail(key, .success(try detail(key))) }
    let model = ReviewsModel(client: client)
    await model.refresh()
    for key in keys.dropFirst() { await model.select(key) }
    #expect(model.details.count <= 8)
}

@MainActor @Test func threeForcedSameKeyJoinsProduceOneTrailingRead() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    let old = try detail("g/p!1")
    let replacement = try detail("g/p!1", ["title": "trailing"])
    await client.setDetail("g/p!1", .success(old))
    let model = ReviewsModel(client: client)
    await model.refresh()

    let gate = Gate()
    await client.setDetail("g/p!1", .success(replacement), gate: gate)
    let first = Task { await model.loadDetail("g/p!1") }
    while await client.detailCalls.count < 2 { await Task.yield() }
    let second = Task { await model.loadDetail("g/p!1") }
    let third = Task { await model.loadDetail("g/p!1") }
    await Task.yield()
    await gate.open()
    _ = await (first.value, second.value, third.value)

    #expect(await client.detailCalls.count == 3)
    #expect(model.details["g/p!1"]?.title == "trailing")
    #expect(model.loadingKeys.isEmpty)
}


@MainActor @Test func stoppedListRefreshDoesNotStartNewDetailRead() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    let gate = Gate()
    await client.setListGate(gate)
    let model = ReviewsModel(client: client)

    let refresh = Task { await model.refresh() }
    while await client.listCalls < 1 { await Task.yield() }
    model.stopRefreshing()
    await gate.open()
    await refresh.value

    #expect(await client.detailCalls.isEmpty)
    #expect(model.loadingKeys.isEmpty)
    #expect(!model.loadingList)

    await model.show(.reviewing)
    await model.refresh()
    #expect(await client.detailCalls == ["g/p!1"])
}

@MainActor @Test func aDelayedPreviousSelectionCannotReplaceTheCurrentSelection() async throws {
    let client = FakeReviewsClient(lists: [.success(list("g/p!1", "g/p!2"))])
    await client.setDetail("g/p!1", .success(try detail("g/p!1")))
    await client.setDetail("g/p!2", .success(try detail("g/p!2")))
    let model = ReviewsModel(client: client)
    await model.refresh()

    let gate = Gate()
    await client.setDetail("g/p!1", .success(try detail("g/p!1")), gate: gate)
    let delayedA = Task { await model.loadDetail("g/p!1") }
    while await client.detailCalls.count < 2 { await Task.yield() }

    await model.select("g/p!2")
    #expect(model.selectedKey == "g/p!2")
    #expect(model.selectedDetail?.key == "g/p!2")
    #expect(model.loadingKeys == ["g/p!1"])

    await gate.open()
    await delayedA.value
    #expect(model.selectedKey == "g/p!2")
    #expect(model.selectedDetail?.key == "g/p!2")
    #expect(model.details["g/p!1"] != nil)
    #expect(model.details.count <= 8)
    #expect(model.loadingKeys.isEmpty)
}
