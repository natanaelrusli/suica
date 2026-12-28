import AVFoundation
import SuicaCore

/// Records the built-in or chosen microphone to a file.
@MainActor
final class MeetingRecorder: NSObject, MeetingRecording, AVAudioRecorderDelegate {
    /// What speech recognition needs, about 115 MB an hour. In a CAF: unlike a WAV it stays readable when the app dies.
    private static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
    ]

    var onInterrupted: (() -> Void)?
    private var recorder: AVAudioRecorder?
    /// Where the recording was at the last `peak`: it stands still when the recorder does.
    private var position: TimeInterval = 0
    private var awake: (any NSObjectProtocol)?

    func requestPermission() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    func start(at path: String) throws {
        let recorder = try AVAudioRecorder(url: URL(fileURLWithPath: path), settings: Self.settings)
        recorder.delegate = self
        recorder.isMeteringEnabled = true
        guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
        self.recorder = recorder
        position = 0
        awake = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated], reason: "Recording a meeting")
    }

    func stop() {
        let ending = recorder
        // First, so that the delegate does not take this for an interruption.
        recorder = nil
        ending?.stop()
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
    }

    func peak() -> Float? {
        guard let recorder, recorder.isRecording, recorder.currentTime > position else { return nil }
        position = recorder.currentTime
        recorder.updateMeters()
        return recorder.peakPower(forChannel: 0)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let id = ObjectIdentifier(recorder)
        Task { @MainActor in self.ended(id) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        let id = ObjectIdentifier(recorder)
        Task { @MainActor in self.ended(id) }
    }

    /// Only the current recorder counts: the last one may still report its own end after a new one began.
    private func ended(_ id: ObjectIdentifier) {
        if let recorder, ObjectIdentifier(recorder) == id { onInterrupted?() }
    }
}
