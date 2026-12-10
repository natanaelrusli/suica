import Darwin
import Foundation

/// Why the System page will not signal a process. The page shows the reason instead of a Quit button.
public enum ProcessRefusal: Equatable, Sendable {
    /// The kernel and launchd (PID 0 and 1). Signalling PID 0 or -1 would reach a whole group.
    case system
    /// Another user's process; the kernel would refuse anyway, and the page says why first.
    case otherUser
    /// Stopping one ends the login session or the screen.
    case session
    /// Suica itself, its background agent, or a process it started. The agent runs under launchd,
    /// so it is recognised by its command line, as the Ports page does.
    case suica
    /// The command line could not be read, so Suica cannot tell what the process is.
    case unknown
}

public enum ProcessStopOutcome: Equatable, Sendable {
    case refused(ProcessRefusal)
    /// The PID now belongs to a different process, so nothing was sent.
    case changed
    /// The process was already gone.
    case gone
    /// macOS did not allow the signal.
    case denied
    /// Still there after the signal's grace period.
    case stillRunning
    case stopped
    /// The signal was sent, but the process table could not be read to confirm the result.
    case unconfirmed
    case failed(Int32)
}

/// Sends SIGTERM, then SIGKILL on request, to a process the user picked on the System page. It
/// re-reads the process table and the command line first, and signals only if the PID is still the
/// same process.
public struct ProcessStopper: Sendable {
    public typealias Lookup = @Sendable () async -> [ProcessUsage]
    public typealias CommandLine = @Sendable (Int32) async -> String?
    /// Sends a signal and returns `errno`, 0 on success.
    public typealias Signal = @Sendable (Int32, Int32) -> Int32
    public typealias Pause = @Sendable (Duration) async -> Void

    /// Processes whose loss ends the session or the screen. Compared by name, as `ps -c` gives it.
    public static let sessionProcesses: Set<String> = ["launchd", "loginwindow", "WindowServer", "kernel_task"]

    private let lookup: Lookup
    private let commandLine: CommandLine
    private let signal: Signal
    private let pause: Pause
    private let selfPID: Int32
    private let uid: UInt32

    public init(
        lookup: @escaping Lookup,
        commandLine: CommandLine? = nil,
        signal: @escaping Signal = { pid, number in kill(pid, number) == 0 ? 0 : errno },
        pause: @escaping Pause = { duration in try? await Task.sleep(for: duration) },
        selfPID: Int32 = getpid(), uid: UInt32 = getuid()
    ) {
        self.lookup = lookup
        self.commandLine = commandLine ?? { pid in await SystemReader.commandLine(of: pid) }
        self.signal = signal
        self.pause = pause
        self.selfPID = selfPID
        self.uid = uid
    }

    /// Why `process` may not be signalled, or nil when it may. `processes` is the whole table, used
    /// to tell whether `process` is a descendant of Suica. `command` is its command line, when read;
    /// without it the Suica check by command line is skipped.
    public static func refusal(
        for process: ProcessUsage, among processes: [ProcessUsage], command: String? = nil,
        selfPID: Int32 = getpid(), uid: UInt32 = getuid()
    ) -> ProcessRefusal? {
        if process.pid < 2 { return .system }
        if process.uid != uid { return .otherUser }
        if sessionProcesses.contains(process.displayName) { return .session }
        if process.pid == selfPID || isDescendant(process, of: selfPID, among: processes) { return .suica }
        if process.displayName.lowercased().contains("suica") { return .suica }
        if let command, isSuicaCommand(command) { return .suica }
        return nil
    }

    /// True for Suica's app bundle and for the agent's entry script (`.../suica/src/main.ts` or `cli.ts`),
    /// matching the rule the Ports page uses.
    public static func isSuicaCommand(_ command: String) -> Bool {
        let lower = command.lowercased()
        return lower.contains("suica.app/")
            || lower.range(of: #"/suica/src/(main|cli)\.ts(\s|$)"#, options: .regularExpression) != nil
    }

    /// Walks the parent links up from `process`. The walk is capped, so a stale or looping table ends it.
    static func isDescendant(_ process: ProcessUsage, of ancestor: Int32, among processes: [ProcessUsage]) -> Bool {
        let parents = Dictionary(processes.map { ($0.pid, $0.parentPID) }, uniquingKeysWith: { first, _ in first })
        var current = process.parentPID
        for _ in 0..<64 {
            if current == ancestor { return true }
            guard current > 1, let next = parents[current] else { return false }
            current = next
        }
        return false
    }

    /// Sends SIGTERM, or SIGKILL when `force`, and reports what happened after a second.
    public func stop(_ target: ProcessUsage, force: Bool) async -> ProcessStopOutcome {
        let before = await lookup()
        guard let current = before.first(where: { $0.pid == target.pid }) else { return .gone }
        guard current.isSameProcess(as: target) else { return .changed }
        let command = await commandLine(target.pid)
        if let refusal = Self.refusal(for: current, among: before, command: command, selfPID: selfPID, uid: uid) {
            return .refused(refusal)
        }
        if command == nil { return .refused(.unknown) }
        // Checked again at the call: a PID of 0 or -1 would signal a group, not one process.
        guard target.pid > 1 else { return .refused(.system) }
        switch signal(target.pid, force ? SIGKILL : SIGTERM) {
        case 0: break
        case ESRCH: return .gone
        case EPERM: return .denied
        case let code: return .failed(code)
        }
        await pause(.seconds(1))
        let after = await lookup()
        // A real table always lists processes, so an empty one means the read failed.
        guard !after.isEmpty else { return .unconfirmed }
        return after.contains(where: { $0.pid == target.pid && $0.isSameProcess(as: target) }) ? .stillRunning : .stopped
    }
}
