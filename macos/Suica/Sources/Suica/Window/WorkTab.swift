import AppKit
import SuicaCore
import SwiftUI

/// The checkouts with work that is on no remote, and a standup draft from the same repositories.
struct WorkTab: View {
    let window: WindowModel
    let repositories: [String]
    @State private var work: WorkDocument?
    @State private var standup = ""
    @State private var showsStandup = false
    @State private var copied = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let work {
                    Text(verbatim: "\(work.checkouts.count) of \(work.scanned) checkouts have work that is only on this Mac")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
                Button("Standup Draft", systemImage: "text.badge.checkmark") { Task { await draftStandup() } }
                    .help("Your commits and reviews since the last working day, and what is left")
                    .disabled(busy || repositories.isEmpty)
                    .popover(isPresented: $showsStandup, arrowEdge: .bottom) { standupEditor }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .labelStyle(.iconOnly).help("Check the repositories again").disabled(busy || repositories.isEmpty)
                    .keyboardShortcut("r", modifiers: .command)
            }
            if let error { NoticeBox(text: error, tint: .red) { self.error = nil } }
            if let work {
                if !work.failed.isEmpty {
                    NoticeBox(text: "Git could not read \(work.failed.joined(separator: ", ")).", tint: .orange)
                }
                if work.checkouts.isEmpty {
                    ContentUnavailableView(
                        "Everything is pushed", systemImage: "checkmark.seal",
                        description: Text("No checkout has changes or commits that are only on this Mac."))
                } else {
                    List(work.checkouts) { row($0) }.listStyle(.inset)
                    Text("As of your last fetch. Suica only reads here: it never commits, pushes or deletes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if repositories.isEmpty {
                ContentUnavailableView(
                    "No repositories yet", systemImage: "folder.badge.plus",
                    description: Text("Add your repositories under Worktrees first."))
            } else if busy {
                ProgressView("Checking your repositories…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: repositories) { await refresh() }
    }

    private func row(_ checkout: UnfinishedCheckout) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: checkout.changed > 0 ? "pencil.circle.fill" : "arrow.up.circle.fill")
                .font(.title3)
                .foregroundStyle(checkout.probablyMerged ? Color.secondary : checkout.changed > 0 ? .orange : .blue)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(checkout.name).font(.headline).lineLimit(1)
                    Text(checkout.branch ?? "Detached HEAD")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Text(checkout.summary).font(.callout).foregroundStyle(checkout.probablyMerged ? .secondary : .primary)
                if let date = checkout.lastCommitDate {
                    Text("Last commit \(date.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Reveal", systemImage: "folder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: checkout.path)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show \(checkout.path) in Finder")
        }
        .padding(.vertical, 4)
        .contextMenu { Button("Copy Path") { copy(checkout.path) } }
    }

    private var standupEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Standup draft").font(.headline)
            TextEditor(text: $standup)
                .font(.body)
                .frame(width: 460, height: 280)
                .accessibilityLabel("Standup draft")
            HStack {
                Text("Edit it here, then paste it where you need it.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "Copied" : "Copy") { copy(standup); copied = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .onChange(of: standup) { copied = false }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func refresh() async {
        guard !repositories.isEmpty else { work = nil; return }
        busy = true
        defer { busy = false }
        do {
            work = try await window.unfinishedWork(repos: repositories)
            error = nil
        } catch { self.error = MenuModel.message(for: error) }
    }

    private func draftStandup() async {
        busy = true
        defer { busy = false }
        do {
            standup = try await window.standup(repos: repositories).text
            copied = false
            showsStandup = true
            error = nil
        } catch { self.error = MenuModel.message(for: error) }
    }
}
