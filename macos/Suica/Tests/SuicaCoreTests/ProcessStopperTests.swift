import Darwin
import Foundation
import Synchronization
import Testing
@testable import SuicaCore

private struct Sent: Equatable, Sendable {
    let pid: Int32
    let signal: Int32
}

private func process(
    _ pid: Int32, uid: UInt32 = 501, parent: Int32 = 1, name: String = "/usr/local/bin/node",
    started: String = "Fri Dec 4 19:18:57 2026"
) -> ProcessUsage {
    ProcessUsage(pid: pid, cpu: 1, memory: 1, name: name, uid: uid, parentPID: parent, started: started)
}

/// Each lookup returns the next snapshot; the last one repeats.
private func lookups(_ snapshots: [[ProcessUsage]]) -> ProcessStopper.Lookup {
    let remaining = Mutex(snapshots)
    return {
        remaining.withLock { snapshots in snapshots.count > 1 ? snapshots.removeFirst() : snapshots[0] }
    }
}

/// Records every signal sent. `signal(_:)` answers each call with `result` (errno, 0 for success).
private final class SignalLog: Sendable {
    private let entries = Mutex<[Sent]>([])

    var sent: [Sent] { entries.withLock { $0 } }

    func signal(_ result: Int32 = 0) -> ProcessStopper.Signal {
        { [self] pid, number in
            entries.withLock { $0.append(Sent(pid: pid, signal: number)) }
            return result
        }
    }
}

private func stopper(
    _ snapshots: [[ProcessUsage]], signal: @escaping ProcessStopper.Signal = SignalLog().signal()
) -> ProcessStopper {
    ProcessStopper(
        lookup: lookups(snapshots), commandLine: { _ in "/usr/local/bin/node worker.js" }, signal: signal,
        pause: { _ in }, selfPID: 900, uid: 501)
}

@Test func refusesKernelOtherUsersSessionProcessesAndSuicaAndItsChildren() {
    let suica = process(900, name: "/Applications/Suica.app/Contents/MacOS/Suica")
    let child = process(901, parent: 900)
    let grandchild = process(902, parent: 901, name: "/usr/local/bin/claude")
    let table = [
        suica, child, grandchild, process(950, parent: 1),
        process(1, uid: 0, parent: 0, name: "/sbin/launchd"),
        process(70, uid: 0, name: "/usr/bin/some-root-daemon"),
        process(80, name: "loginwindow"),
    ]
    func reason(_ target: ProcessUsage) -> ProcessRefusal? {
        ProcessStopper.refusal(for: target, among: table, selfPID: 900, uid: 501)
    }
    #expect(reason(table[4]) == .system)
    #expect(reason(process(0, uid: 0)) == .system)
    #expect(reason(table[5]) == .otherUser)
    #expect(reason(table[6]) == .session)
    #expect(reason(suica) == .suica)
    #expect(reason(child) == .suica)
    #expect(reason(grandchild) == .suica)
    #expect(reason(table[3]) == nil)
}

@Test func quitsTheSameProcessWithSIGTERMAndReportsStopped() async {
    let target = process(555)
    let log = SignalLog()
    let signal = log.signal()
    #expect(await stopper([[target], [process(2, uid: 0, parent: 0, name: "kernel")]], signal: signal).stop(target, force: false) == .stopped)
    #expect(log.sent == [Sent(pid: 555, signal: SIGTERM)])
}

@Test func forceQuitSendsSIGKILL() async {
    let target = process(555)
    let log = SignalLog()
    let signal = log.signal()
    #expect(await stopper([[target], [process(2, uid: 0, parent: 0, name: "kernel")]], signal: signal).stop(target, force: true) == .stopped)
    #expect(log.sent == [Sent(pid: 555, signal: SIGKILL)])
}

@Test func reportsStillRunningWhenTheProcessSurvivesSIGTERM() async {
    let target = process(555)
    #expect(await stopper([[target]]).stop(target, force: false) == .stillRunning)
}

@Test func reportsUnconfirmedWhenTheProcessTableCannotBeReadAfterTheSignal() async {
    let target = process(555)
    #expect(await stopper([[target], []]).stop(target, force: false) == .unconfirmed)
}

@Test func refusesWhenTheCommandLineCannotBeRead() async {
    let target = process(555)
    let log = SignalLog()
    let blind = ProcessStopper(
        lookup: lookups([[target]]), commandLine: { _ in nil }, signal: log.signal(), pause: { _ in },
        selfPID: 900, uid: 501)
    #expect(await blind.stop(target, force: false) == .refused(.unknown))
    #expect(log.sent.isEmpty)
}

@Test func recognisesSuicaByItsBundleAndAgentScriptLikeThePortsPage() {
    #expect(ProcessStopper.isSuicaCommand("/Applications/Suica.app/Contents/MacOS/Suica"))
    #expect(ProcessStopper.isSuicaCommand("/usr/local/bin/node /Users/me/project/suica/src/cli.ts agent"))
    #expect(ProcessStopper.isSuicaCommand("node /Users/me/project/suica/src/main.ts"))
    #expect(!ProcessStopper.isSuicaCommand("node /Users/me/project/other/src/cli.ts"))
    #expect(!ProcessStopper.isSuicaCommand("/bin/sleep 60"))
}

@Test func refusesTheAgentByCommandLineEvenUnderLaunchd() {
    let agent = process(777, parent: 1, name: "node")
    #expect(ProcessStopper.refusal(for: agent, among: [agent], command: "node /Users/me/project/suica/src/cli.ts agent", selfPID: 900, uid: 501) == .suica)
    #expect(ProcessStopper.refusal(for: agent, among: [agent], command: "node /Users/me/other/cli.ts", selfPID: 900, uid: 501) == nil)
}

/// Spawns a real `sleep`, so the real table, command line and signal are all exercised.
@Test func stopsARealChildAndRefusesItWhenSuicaStartedIt() async throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["60"]
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let pid = child.processIdentifier
    let table = await SystemReader.processes()
    guard let target = table.first(where: { $0.pid == pid }) else {
        Issue.record("the spawned sleep is not in the process table")
        return
    }
    // The test process is the child's parent, so from Suica's side (selfPID = this process) it is Suica's.
    let asSuica = ProcessStopper(lookup: { await SystemReader.processes() })
    #expect(await asSuica.stop(target, force: false) == .refused(.suica))
    // Not Suica's: SIGTERM really ends it.
    let elsewhere = ProcessStopper(lookup: { await SystemReader.processes() }, selfPID: 2)
    #expect(await elsewhere.stop(target, force: false) == .stopped)
}

@Test func doesNotSignalWhenThePIDNowBelongsToAnotherProcess() async {
    let target = process(555, started: "Fri Dec 4 19:18:57 2026")
    let reused = process(555, started: "Thu Dec 10 09:00:00 2026")
    let log = SignalLog()
    let signal = log.signal()
    #expect(await stopper([[reused]], signal: signal).stop(target, force: false) == .changed)
    #expect(log.sent.isEmpty)
}

@Test func reportsGoneWhenTheProcessHasAlreadyExited() async {
    let log = SignalLog()
    let signal = log.signal()
    #expect(await stopper([[]], signal: signal).stop(process(555), force: false) == .gone)
    #expect(log.sent.isEmpty)
}

@Test func mapsSignalErrorsToOutcomes() async {
    let target = process(555)
    let cases: [(Int32, ProcessStopOutcome)] = [(ESRCH, .gone), (EPERM, .denied), (EINVAL, .failed(EINVAL))]
    for (code, expected) in cases {
        let signal = SignalLog().signal(code)
        #expect(await stopper([[target]], signal: signal).stop(target, force: false) == expected)
    }
}

@Test func neverSignalsAKernelOrSuicaProcess() async {
    let launchd = process(1, uid: 0, parent: 0, name: "/sbin/launchd")
    let log = SignalLog()
    let signal = log.signal()
    #expect(await stopper([[launchd]], signal: signal).stop(launchd, force: true) == .refused(.system))
    #expect(log.sent.isEmpty)
}
