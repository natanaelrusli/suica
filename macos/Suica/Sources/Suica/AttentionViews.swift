import AppKit
import SuicaCore
import SwiftUI

/// Brings T3 Code to the front. It has no link to one thread that other apps can open, so the row names the thread.
@MainActor func openT3Code() {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") else { return }
    NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
}

private func date(_ milliseconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000) }

/// A session that waits for the Owner: what it asks and since when. A click goes to it.
struct WaitingRow: View {
    let session: WaitingSession
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: session.kind == "question" ? "questionmark.bubble.fill" : "hand.raised.fill")
                    .foregroundStyle(.orange)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(DisplayText.clean(session.title, max: 80)).fontWeight(.medium).lineLimit(1)
                    if !session.detail.isEmpty {
                        Text(DisplayText.clean(session.detail, max: 160)).lineLimit(1).foregroundStyle(.secondary)
                    }
                    TimelineView(.everyMinute) { _ in
                        Text(Copy.waitingSince(session.kind, date(session.since).formatted(.relative(presentation: .named))))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(session.source == "t3" ? Copy.openT3Code : Copy.openSection(WindowSection.office.title))
    }
}

/// A thread whose turn just ended.
struct FinishedRow: View {
    let run: FinishedRun

    var body: some View {
        Button(action: openT3Code) {
            HStack(spacing: 8) {
                Image(systemName: run.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(run.failed ? .red : .green)
                    .frame(width: 16)
                Text(Copy.notchFinished(run)).lineLimit(1)
                Spacer(minLength: 4)
                Text(date(run.at).formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
            }
            .font(.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Copy.openT3Code)
    }
}

/// An MR the agent reviewed; a click opens it in the window.
struct ReviewedRow: View {
    let review: RecentReview
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: review.posted ? "checkmark.bubble.fill" : "tray.full.fill")
                    .foregroundStyle(review.posted ? .green : .orange)
                    .frame(width: 16)
                    .accessibilityLabel(review.posted ? Copy.notchReviewPosted : Copy.notchReviewReady)
                    .help(review.posted ? Copy.notchReviewPosted : Copy.notchReviewReady)
                Text(DisplayText.clean(review.mrTitle ?? review.mrKey, max: 120)).lineLimit(1)
                Spacer(minLength: 4)
                TimelineView(.everyMinute) { _ in
                    Text(date(review.at).formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                }
                .fixedSize()
            }
            .font(.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Copy.openSection(WindowSection.reviews.title))
    }
}

/// How much of Claude's 5-hour and weekly limits is used, and when each starts again.
struct LimitsRow: View {
    let limits: [UsageLimit]
    let readAt: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 14) {
                ForEach(limits, id: \.window) { limit in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(Copy.limitWindow(limit.window))
                            Spacer(minLength: 4)
                            Text("\(limit.percent)%").monospacedDigit().foregroundStyle(tint(limit))
                        }
                        // Drawn by hand: a ProgressView is grey in a window that is not active, as the panel never is.
                        Capsule().fill(.quaternary).frame(height: 4).overlay(alignment: .leading) {
                            Capsule().fill(tint(limit))
                                .scaleEffect(x: Double(limit.percent) / 100, anchor: .leading)
                        }
                        .clipShape(Capsule())
                        Text(Copy.limitResets(resetTime(limit))).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            // Only Claude Code refreshes them, so an idle day leaves old figures.
            if let readAt, date(readAt) < .now.addingTimeInterval(-3600) {
                Text(Copy.limitsReadAt(date(readAt).formatted(.relative(presentation: .named)))).foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
    }

    private func resetTime(_ limit: UsageLimit) -> String {
        let at = date(limit.resetsAt)
        return Calendar.current.isDateInToday(at)
            ? at.formatted(date: .omitted, time: .shortened)
            : at.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private func tint(_ limit: UsageLimit) -> Color {
        limit.percent >= 95 ? .red : (limit.percent >= UsageLimit.warnAt ? .orange : .green)
    }
}
