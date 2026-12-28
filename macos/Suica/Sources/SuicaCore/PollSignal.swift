import Darwin
import Foundation
import notify

/// The background agent says when a poll starts and ends (`src/poll-signal.ts`), as the state of a Darwin notification.
public enum PollSignal {
    /// Keep the same as in `src/poll-signal.ts`.
    public static let name = "com.madhani.suica.polling"

    /// Calls `onChange` for every start and end, for as long as the app runs.
    public static func listen(name: String = name, _ onChange: @escaping @MainActor @Sendable (Bool) -> Void) {
        var token: Int32 = 0
        notify_register_dispatch(name, &token, .main) { token in
            var polling: UInt64 = 0
            guard notify_get_state(token, &polling) == UInt32(NOTIFY_STATUS_OK) else { return }
            MainActor.assumeIsolated { onChange(polling != 0) }
        }
    }
}
