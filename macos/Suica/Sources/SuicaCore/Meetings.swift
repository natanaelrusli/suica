import Foundation
import Observation

/// One recorded meeting, as `suica meetings … --json` sends it.
public struct Meeting: Decodable, Equatable, Identifiable, Sendable {
    public enum State: String, Sendable {
        case recording, queued, transcribing, summarizing, ready, failed
        /// Sent by a newer agent.
        case unknown

        /// The agent still has to do something, so the page keeps asking.
        public var isWorking: Bool { self == .queued || self == .transcribing || self == .summarizing }
    }

    public let id: String
    public let title: String
    public let participants: String
    public let language: String
    /// Epoch milliseconds.
    public let createdAt: Int
    public let updatedAt: Int
    public let durationSeconds: Int?
    public let status: String
    /// Why it failed; empty otherwise.
    public let detail: String

    public var state: State { State(rawValue: status) ?? .unknown }
    public var date: Date { Date(timeIntervalSince1970: Double(createdAt) / 1000) }
}

/// Whether this Mac can transcribe yet.
public struct MeetingEngine: Decodable, Equatable, Sendable {
    /// Where `whisper-cli` is; nil when it is not installed.
    public let cliPath: String?
    public let modelReady: Bool
    public let downloadedBytes: Int
    public let totalBytes: Int

    public var isReady: Bool { cliPath != nil && modelReady }
    public var progress: Double { totalBytes > 0 ? Double(downloadedBytes) / Double(totalBytes) : 0 }
}

/// The reply of every `suica meetings` command; each fills in what it has.
public struct MeetingReply: Decodable, Equatable, Sendable {
    public let status: String
    public let message: String?
    public let meeting: Meeting?
    public let meetings: [Meeting]?
    public let audioPath: String?
    public let transcript: String?
    public let minutes: String?
    public let folder: String?
    public let engine: MeetingEngine?
}

public struct MeetingDraft: Encodable, Equatable, Sendable {
    public let title: String
    public let participants: String
    /// `id`, `en` or `auto`.
    public let language: String

    public init(title: String, participants: String, language: String) {
        self.title = title
        self.participants = participants
        self.language = language
    }
}

public protocol MeetingsClient: Sendable {
    /// Runs `suica meetings <arguments> --json`.
    func meetings(_ arguments: [String], draft: MeetingDraft?) async throws(AgentError) -> MeetingReply
}

@MainActor public protocol MeetingRecording: AnyObject {
    /// Called when the recording ends without `stop`: the microphone went away or the disk is full.
    var onInterrupted: (() -> Void)? { get set }
    func requestPermission() async -> Bool
    func start(at path: String) throws
    func stop()
    /// The loudest sound just now, in dBFS (0 is the loudest); nil while nothing is being recorded.
    func peak() -> Float?
}

/// Records meetings and follows what the agent makes of them.
@MainActor @Observable
public final class MeetingsModel {
    public private(set) var meetings: [Meeting] = []
    public private(set) var engine: MeetingEngine?
    /// The meeting this app records now.
    public private(set) var recording: Meeting?
    public private(set) var recordingSince: Date?
    public private(set) var selectedId: String?
    /// Texts of the selected meeting.
    public private(set) var selection: MeetingReply?
    public private(set) var downloading = false
    public private(set) var permissionRefused = false
    public private(set) var errorText: String?
    /// The microphone has heard nothing for a while: muted, or the wrong one.
    public private(set) var isSilent = false
    /// From the press on Record until the recorder runs.
    public private(set) var starting = false
    /// Called when a recording ended without the Owner, who sits in a meeting and does not look at the page.
    @ObservationIgnored public var onStoppedByItself: (() -> Void)?
    /// A quiet room is about -60 dBFS, talk across a table above -40.
    private static let quiet: Float = -50
    private static let silentAfter: TimeInterval = 30
    /// Checks in a row, a second apart; a Mac that just woke up needs a moment.
    private static let stillLimit = 5
    @ObservationIgnored private var heardAt = Date.distantPast
    @ObservationIgnored private var still = 0
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private let client: any MeetingsClient
    @ObservationIgnored private let recorder: any MeetingRecording

    public init(client: any MeetingsClient, recorder: any MeetingRecording) {
        self.client = client
        self.recorder = recorder
        recorder.onInterrupted = { [weak self] in
            Task { @MainActor in await self?.interrupted() }
        }
    }

    private func interrupted() async {
        guard recording != nil else { return }
        await stop()
        errorText = Copy.meetingInterrupted
        onStoppedByItself?()
    }

    /// Runs every second of a recording: is it still recording, and does it hear anything?
    func check(now: Date) {
        guard recording != nil else { return }
        guard let peak = recorder.peak() else {
            still += 1
            if still == Self.stillLimit { Task { await interrupted() } }
            return
        }
        still = 0
        if peak > Self.quiet { heardAt = now }
        let silent = now.timeIntervalSince(heardAt) >= Self.silentAfter
        if isSilent != silent { isSilent = silent }
    }

    public var isWorking: Bool { meetings.contains { $0.state.isWorking } }
    public var canRecord: Bool { recording == nil && !starting }
    public var selected: Meeting? { meetings.first { $0.id == selectedId } }

    public func dismissError() {
        errorText = nil
        permissionRefused = false
    }

    /// Nil, with `errorText` set, unless the command went well.
    private func run(_ arguments: [String], draft: MeetingDraft? = nil) async -> MeetingReply? {
        do {
            let reply = try await client.meetings(arguments, draft: draft)
            if reply.status == "ok" { return reply }
            errorText = reply.message ?? Copy.meetingFailed
        } catch { errorText = MenuModel.message(for: error) }
        return nil
    }

    public func load() async {
        if let fresh = await run(["list"])?.meetings, fresh != meetings { meetings = fresh }
        if let fresh = await run(["engine"])?.engine, fresh != engine { engine = fresh }
        if let selected, selection?.meeting != selected { await loadSelection() }
    }

    public func select(_ id: String?) async {
        selectedId = id
        selection = nil
        await loadSelection()
    }

    private func loadSelection() async {
        guard let id = selectedId, let reply = await run(["show", id]), id == selectedId else { return }
        selection = reply
    }

    /// Finishes what an earlier run of the app left behind when it was quit or crashed while recording.
    public func recover() async {
        guard let left = try? await client.meetings(["list"], draft: nil).meetings else { return }
        for meeting in left where meeting.state == .recording && meeting.id != recording?.id && !starting {
            let reply = try? await client.meetings(["finish", meeting.id], draft: nil)
            // Only this answer says that there is nothing to lose.
            if reply?.status == "no-audio" { _ = try? await client.meetings(["delete", meeting.id], draft: nil) }
        }
    }

    public func start(title: String, participants: String, language: String) async -> Bool {
        guard canRecord else { return false }
        starting = true
        defer { starting = false }
        dismissError()
        guard await recorder.requestPermission() else {
            permissionRefused = true
            return false
        }
        let draft = MeetingDraft(title: title, participants: participants, language: language)
        guard let reply = await run(["create"], draft: draft), let meeting = reply.meeting,
            let path = reply.audioPath
        else { return false }
        do {
            try recorder.start(at: path)
        } catch {
            _ = try? await client.meetings(["delete", meeting.id], draft: nil)
            errorText = Copy.meetingNotStarted
            return false
        }
        let now = Date()
        recording = meeting
        recordingSince = now
        heardAt = now
        still = 0
        watch = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(1))) != nil { self?.check(now: Date()) }
        }
        return true
    }

    public func stop() async {
        guard let meeting = recording else { return }
        stopForQuit()
        dismissError()
        guard await run(["finish", meeting.id]) != nil else { return }
        await load()
        await select(meeting.id)
    }

    /// Closes the file and nothing else: the next start finishes the meeting.
    public func stopForQuit() {
        guard recording != nil else { return }
        recording = nil
        recordingSince = nil
        isSilent = false
        watch?.cancel()
        recorder.stop()
    }

    public func retry(_ id: String) async {
        dismissError()
        if await run(["retry", id]) != nil { await load() }
    }

    public func delete(_ id: String) async {
        dismissError()
        guard await run(["delete", id]) != nil else { return }
        if selectedId == id { await select(nil) }
        await load()
    }

    public func download() async {
        guard !downloading else { return }
        downloading = true
        defer { downloading = false }
        dismissError()
        if let fresh = await run(["download"])?.engine { engine = fresh }
    }
}
