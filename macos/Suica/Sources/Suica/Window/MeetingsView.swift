import AppKit
import SuicaCore
import SwiftUI

/// Recorded meetings: a list with Record, and the minutes and transcript of the picked one.
struct MeetingsView: View {
    let model: MeetingsModel
    @State private var asking = false
    @State private var deleting: Meeting?

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 220, idealWidth: 270, maxWidth: 360)
            VStack(spacing: 0) {
                notices
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        // Asks again only while the page is open and something changes by itself.
        .task(id: model.isWorking || model.downloading) {
            await model.load()
            while model.isWorking || model.downloading {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                await model.load()
            }
        }
        .sheet(isPresented: $asking) { NewMeetingSheet(model: model) }
        .confirmationDialog(
            Copy.deleteMeetingTitle(deleting?.title ?? ""),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
        ) { meeting in
            Button(Copy.deleteForGood, role: .destructive) { Task { await model.delete(meeting.id) } }
        } message: { _ in Text(Copy.deleteMeetingMessage) }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Group {
                if let since = model.recordingSince {
                    StopRecordingButton(model: model, since: since).controlSize(.large)
                } else {
                    Button { asking = true } label: {
                        Label(Copy.recordMeeting, systemImage: "record.circle").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .disabled(!model.canRecord)
                }
            }
            .padding(12)
            List(selection: Binding(get: { model.selectedId }, set: { id in Task { await model.select(id) } })) {
                ForEach(model.meetings) { MeetingRow(meeting: $0, isLive: $0.id == model.recording?.id).tag($0.id) }
            }
            .listStyle(.sidebar)
        }
    }

    @ViewBuilder private var notices: some View {
        VStack(spacing: 8) {
            if model.permissionRefused {
                HStack {
                    Text(Copy.microphoneRefused).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    Button(Copy.openMicrophoneSettings) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .padding(8)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }
            if model.isSilent { NoticeBox(text: Copy.meetingSilent, tint: .orange, closable: false) }
            if let error = model.errorText { NoticeBox(text: error, tint: .red, onClose: model.dismissError) }
            if let engine = model.engine, !engine.isReady { SpeechSetup(model: model, engine: engine) }
        }
        .padding([.horizontal, .top], 16)
    }

    @ViewBuilder private var detail: some View {
        if let meeting = model.selected {
            MeetingDetail(model: model, meeting: meeting) { deleting = meeting }.id(meeting.id)
        } else {
            ContentUnavailableView(
                model.meetings.isEmpty ? Copy.noMeetings : Copy.selectMeeting,
                systemImage: WindowSection.meetings.symbol, description: Text(Copy.meetingsPrivacy))
        }
    }
}

/// Ends the recording and shows how long it runs; the popover and the notch have it too.
struct StopRecordingButton: View {
    let model: MeetingsModel
    let since: Date

    var body: some View {
        Button { Task { await model.stop() } } label: {
            HStack(spacing: 5) {
                Image(systemName: "stop.circle.fill")
                Text(Copy.stopRecording)
                Text(since, style: .timer).monospacedDigit()
            }
            .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .fixedSize()
    }
}

private struct MeetingRow: View {
    let meeting: Meeting
    let isLive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(DisplayText.clean(meeting.title, max: 200)).lineLimit(1)
            HStack(spacing: 4) {
                Text(meeting.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(Copy.meetingState(meeting.state, isLive: isLive)).foregroundStyle(color)
            }
            .font(.caption)
            .lineLimit(1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch meeting.state {
        case .failed: .red
        case .recording: isLive ? .red : .orange
        case .ready: .secondary
        default: .accentColor
        }
    }
}

private struct MeetingDetail: View {
    private enum Tab { case minutes, transcript }

    let model: MeetingsModel
    let meeting: Meeting
    let delete: () -> Void
    @State private var tab = Tab.minutes
    @State private var copied: Tab?

    private var text: String? {
        guard model.selection?.meeting?.id == meeting.id else { return nil }
        return tab == .minutes ? model.selection?.minutes : model.selection?.transcript
    }
    private var isLive: Bool { model.recording?.id == meeting.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayText.clean(meeting.title, max: 200)).font(.title2.weight(.semibold)).lineLimit(2)
                Text(Copy.meetingFacts(meeting)).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Picker(Copy.meetings, selection: $tab) {
                    Text(Copy.meetingMinutes).tag(Tab.minutes)
                    Text(Copy.meetingTranscript).tag(Tab.transcript)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button(copied == tab ? Copy.copied : Copy.copy) {
                    guard let text else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = tab
                }
                .disabled(text == nil)
                Menu {
                    Button(Copy.showInFinder) {
                        guard let folder = model.selection?.folder else { return }
                        NSWorkspace.shared.open(URL(fileURLWithPath: folder))
                    }
                    .disabled(model.selection?.folder == nil)
                    Button(Copy.writeMinutesAgain) { Task { await model.retry(meeting.id) } }
                        .disabled(meeting.state != .ready)
                    Divider()
                    Button(Copy.deleteMeeting, role: .destructive, action: delete)
                        .disabled(isLive || meeting.state == .transcribing || meeting.state == .summarizing)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Copy.skillActions)
            }
            state
            if let text {
                ScrollView {
                    Group {
                        if tab == .minutes { MarkdownText(source: text) } else { TranscriptLines(text: text) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 16)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .onChange(of: tab) { copied = nil }
    }

    @ViewBuilder private var state: some View {
        switch meeting.state {
        case .failed:
            HStack {
                Text(meeting.detail).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                Button(Copy.tryAgain) { Task { await model.retry(meeting.id) } }
            }
            .padding(8)
            .background(.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
        case .queued, .transcribing, .summarizing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Copy.meetingProgress(meeting.state)).font(.callout).foregroundStyle(.secondary)
            }
        case .recording where isLive:
            Text(Copy.meetingRecordingHint).font(.callout).foregroundStyle(.secondary)
        case .recording:
            HStack {
                Text(Copy.meetingLeftOver).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                Button(Copy.useRecording) { Task { await model.recover(); await model.load() } }
            }
            .padding(8)
            .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
        case .ready, .unknown: EmptyView()
        }
    }
}

/// `[00:01:12] text` lines. Lazy: a long meeting has thousands.
private struct TranscriptLines: View {
    let text: String

    var body: some View {
        let lines = text.split(separator: "\n")
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(lines.indices, id: \.self) { index in
                let parts = lines[index].split(separator: " ", maxSplits: 1)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(parts.first?.trimmingCharacters(in: ["[", "]"]) ?? "")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(parts.count > 1 ? String(parts[1]) : "")
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// What is missing before this Mac can transcribe. Recording works without it.
private struct SpeechSetup: View {
    private static let command = "brew install whisper.cpp"
    let model: MeetingsModel
    let engine: MeetingEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Copy.speechSetupTitle).font(.headline)
            Text(Copy.speechSetupDetail).font(.callout).foregroundStyle(.secondary)
            if engine.cliPath == nil {
                HStack {
                    Text(Self.command).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button(Copy.copy) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.command, forType: .string)
                    }
                    Button(Copy.checkAgain) { Task { await model.load() } }
                }
            }
            if model.downloading {
                ProgressView(value: engine.progress) { Text(Copy.downloadingSpeechModel).font(.callout) }
            } else if !engine.modelReady {
                Button(Copy.downloadSpeechModel(engine.totalBytes)) { Task { await model.download() } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct NewMeetingSheet: View {
    let model: MeetingsModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("meetingLanguage") private var language = "id"
    @State private var title = Copy.defaultMeetingTitle(Date())
    @State private var participants = ""

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Copy.newMeeting).font(.title2.weight(.semibold))
            Form {
                TextField(Copy.meetingTitleField, text: $title)
                TextField(Copy.meetingParticipants, text: $participants, prompt: Text(Copy.meetingParticipantsHint))
                Picker(Copy.meetingLanguage, selection: $language) {
                    Text("Indonesian, also mixed with English").tag("id")
                    Text("English").tag("en")
                    Text("Detect").tag("auto")
                }
            }
            Label(Copy.meetingConsent, systemImage: "person.2.wave.2").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(Copy.cancel, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    // It could not take back a recording that is about to begin.
                    .disabled(model.starting)
                Spacer()
                Button {
                    Task {
                        // Closed either way: the page behind it says what went wrong.
                        _ = await model.start(title: trimmed, participants: participants, language: language)
                        await model.load()
                        dismiss()
                    }
                } label: { Label(Copy.startRecording, systemImage: "record.circle") }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canRecord || trimmed.isEmpty || title.count > 200 || participants.count > 1000)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
