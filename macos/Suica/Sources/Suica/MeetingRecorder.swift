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
    private var awake: (any NSObjectProtocol)?

    func requestPermission() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    func start(at path: String) throws {
        let recorder = try AVAudioRecorder(url: URL(fileURLWithPath: path), settings: Self.settings)
        recorder.delegate = self
        guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
        self.recorder = recorder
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

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in self.ended() }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        Task { @MainActor in self.ended() }
    }

    private func ended() {
        if recorder != nil { onInterrupted?() }
    }
}
