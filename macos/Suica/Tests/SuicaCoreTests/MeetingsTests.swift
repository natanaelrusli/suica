import Foundation
import Testing

@testable import SuicaCore

private func reply(_ json: String) -> Result<CommandResult, AgentError> {
    .success(CommandResult(exitCode: 0, stdout: Data(json.utf8), stderr: Data()))
}

private func record(_ id: String, _ status: String) -> String {
    #"{"version":1,"id":"\#(id)","title":"Sprint planning","participants":"Budi","language":"id","createdAt":1798428766281,"updatedAt":1798428767917,"durationSeconds":null,"status":"\#(status)","detail":""}"#
}

private let created = reply(#"{"status":"ok","meeting":\#(record("a", "recording")),"audioPath":"/x/a/audio.caf"}"#)
private let queued = reply(#"{"status":"ok","meeting":\#(record("a", "queued"))}"#)
private let ok = reply(#"{"status":"ok"}"#)

private func list(_ records: String...) -> Result<CommandResult, AgentError> {
    reply(#"{"status":"ok","meetings":[\#(records.joined(separator: ","))]}"#)
}

private let engine = reply(
    #"{"status":"ok","engine":{"cliPath":null,"modelReady":false,"downloadedBytes":5,"totalBytes":10}}"#)

@MainActor private final class FakeRecorder: MeetingRecording {
    var allowed = true
    var fails = false
    var path: String?
    var stops = 0
    var onInterrupted: (() -> Void)?

    func requestPermission() async -> Bool { allowed }
    func start(at path: String) throws {
        if fails { throw CocoaError(.fileWriteUnknown) }
        self.path = path
    }
    func stop() { stops += 1 }
    var level: Float? = -20
    func peak() -> Float? { level }
}

@MainActor private func make(
    _ script: [Result<CommandResult, AgentError>]
) -> (MeetingsModel, FakeRunner, FakeRecorder) {
    let runner = FakeRunner(script)
    let recorder = FakeRecorder()
    let client = CLIAgentClient(config: AgentConfig(cliPath: "/bin/suica", searchPath: "/usr/bin"), runner: runner)
    return (MeetingsModel(client: client, recorder: recorder), runner, recorder)
}

private func commands(_ runner: FakeRunner) async -> [String] {
    await runner.invocations.map { $0.arguments.dropFirst().dropLast().joined(separator: " ") }
}

@MainActor @Test func loadDecodesTheMeetingsContract() async throws {
    let (model, _, _) = make([list(record("b", "ready"), record("a", "failed")), engine])
    await model.load()
    #expect(model.meetings.map(\.id) == ["b", "a"])
    #expect(model.meetings.map(\.state) == [.ready, .failed])
    #expect(model.engine?.cliPath == nil && model.engine?.progress == 0.5)
    #expect(model.errorText == nil && !model.isWorking)
}

@MainActor @Test func aStatusOfANewerAgentDoesNotBreakTheList() async throws {
    let (model, _, _) = make([list(record("b", "translating")), engine])
    await model.load()
    #expect(model.meetings.first?.state == .unknown)
}

@MainActor @Test func refusedPermissionMakesNoMeeting() async throws {
    let (model, runner, recorder) = make([])
    recorder.allowed = false
    #expect(await model.start(title: "x", participants: "", language: "id") == false)
    #expect(model.permissionRefused && model.recording == nil)
    #expect(await runner.invocations.isEmpty)
}

@MainActor @Test func failedStartDeletesTheMeeting() async throws {
    let (model, runner, recorder) = make([created, ok])
    recorder.fails = true
    #expect(await model.start(title: "x", participants: "", language: "id") == false)
    #expect(await commands(runner) == ["create", "delete a"])
    #expect(model.recording == nil && model.errorText != nil)
}

@MainActor @Test func stopFinishesTheMeeting() async throws {
    let shown = reply(#"{"status":"ok","meeting":\#(record("a", "queued")),"transcript":null,"minutes":null,"folder":"/x/a"}"#)
    let (model, runner, recorder) = make([created, queued, list(record("a", "queued")), engine, shown])
    #expect(await model.start(title: "Sprint", participants: "Budi", language: "id"))
    #expect(recorder.path == "/x/a/audio.caf" && model.recording?.id == "a" && model.recordingSince != nil)
    let body = try #require(await runner.invocations.first?.stdin)
    #expect(try JSONDecoder().decode([String: String].self, from: body)
        == ["title": "Sprint", "participants": "Budi", "language": "id"])
    await model.stop()
    #expect(recorder.stops == 1 && model.recording == nil && model.recordingSince == nil)
    #expect(await commands(runner) == ["create", "finish a", "list", "engine", "show a"])
    #expect(model.selectedId == "a" && model.selection?.folder == "/x/a" && model.isWorking)
    #expect(model.errorText == nil)
}

@MainActor @Test func aSecondStartDoesNotReplaceTheRecording() async throws {
    let (model, runner, _) = make([created])
    #expect(await model.start(title: "x", participants: "", language: "id"))
    #expect(await model.start(title: "y", participants: "", language: "id") == false)
    #expect(await commands(runner) == ["create"])
}

@MainActor @Test func aRecorderThatStopsByItselfFinishesTheMeetingAndSaysSo() async throws {
    let (model, runner, recorder) = make([created, queued, list(record("a", "queued")), engine])
    #expect(await model.start(title: "x", participants: "", language: "id"))
    recorder.onInterrupted?()
    let deadline = ContinuousClock.now + .seconds(5)
    while model.errorText != Copy.meetingInterrupted, ContinuousClock.now < deadline { await Task.yield() }
    #expect(await commands(runner).contains("finish a"))
    #expect(model.errorText == Copy.meetingInterrupted)
}

@MainActor @Test func aMicrophoneThatHearsNothingIsReported() async throws {
    let (model, _, recorder) = make([created])
    #expect(await model.start(title: "x", participants: "", language: "id"))
    let since = try #require(model.recordingSince)
    recorder.level = -90
    model.check(now: since + 29)
    #expect(!model.isSilent)
    model.check(now: since + 30)
    #expect(model.isSilent)
    recorder.level = -20
    model.check(now: since + 31)
    #expect(!model.isSilent)
}

@MainActor @Test func aRecorderThatStandsStillIsAnInterruption() async throws {
    let shown = reply(#"{"status":"ok","meeting":\#(record("a", "queued"))}"#)
    let (model, _, recorder) = make([created, queued, list(record("a", "queued")), engine, shown])
    var told = 0
    model.onStoppedByItself = { told += 1 }
    #expect(await model.start(title: "x", participants: "", language: "id"))
    recorder.level = nil
    for second in 1...4 { model.check(now: Date() + Double(second)) }
    // A Mac that just woke up needs a moment.
    recorder.level = -20
    model.check(now: Date())
    recorder.level = nil
    for second in 1...5 { model.check(now: Date() + Double(second)) }
    let deadline = ContinuousClock.now + .seconds(5)
    while told == 0, ContinuousClock.now < deadline { await Task.yield() }
    #expect(told == 1 && model.recording == nil && model.errorText == Copy.meetingInterrupted)
}

@MainActor @Test func recoverFinishesARecordingLeftByAnEarlierRun() async throws {
    let (model, runner, _) = make([list(record("a", "recording"), record("b", "ready")), queued])
    await model.recover()
    #expect(await commands(runner) == ["list", "finish a"])
}

@MainActor @Test func recoverDeletesALeftoverOnlyWhenItHasNoAudio() async throws {
    let (empty, emptyRunner, _) = make([list(record("a", "recording")), reply(#"{"status":"no-audio"}"#), ok])
    await empty.recover()
    #expect(await commands(emptyRunner) == ["list", "finish a", "delete a"])
    let refused = reply(#"{"status":"bad-request","message":"x"}"#)
    let (model, runner, _) = make([list(record("a", "recording")), refused])
    await model.recover()
    #expect(await commands(runner) == ["list", "finish a"])
}

@MainActor @Test func recoverLeavesTheCurrentRecordingAlone() async throws {
    let (model, runner, _) = make([created, list(record("a", "recording"))])
    #expect(await model.start(title: "x", participants: "", language: "id"))
    await model.recover()
    #expect(await commands(runner) == ["create", "list"])
}

@MainActor @Test func quittingClosesTheFileAtOnce() async throws {
    let (model, _, recorder) = make([created])
    #expect(await model.start(title: "x", participants: "", language: "id"))
    model.stopForQuit()
    #expect(recorder.stops == 1)
}

@Test func theModelDownloadMayTakeLong() async throws {
    let runner = FakeRunner([engine, engine])
    let client = CLIAgentClient(config: AgentConfig(cliPath: "/bin/suica", searchPath: "/usr/bin"), runner: runner)
    _ = try await client.meetings(["download"], draft: nil)
    _ = try await client.meetings(["engine"], draft: nil)
    #expect(await runner.invocations.map(\.timeout) == [3600, 20])
}
