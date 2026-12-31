import SuicaCore
import SwiftUI

/// What was copied lately: the clothesline on top, and under it the list to search, with the picked copy in full.
struct ClipboardView: View {
    @Bindable var model: ClipboardModel
    @State private var selected: Clip.ID?
    @Environment(\.motionLevel) private var motion

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.clips.isEmpty {
                EmptyLine(model: model).frame(height: 190)
                Spacer(minLength: 0)
            } else {
                Clothesline(clips: Array(model.clips.prefix(Clothesline.shown)), selected: selected) { copy($0) }
                    .frame(height: 178)
                    // The list has the same copies, with more to do.
                    .accessibilityHidden(true)
                Divider()
                HSplitView {
                    list.frame(minWidth: 300, idealWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    detail.frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear { model.checkPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkPermission()
        }
        .searchable(text: $model.query, placement: .toolbar, prompt: Copy.searchClipboard)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.needsPermission {
                HStack {
                    Text(Copy.clipboardNeedsPermission).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    Button(Copy.openPrivacySettings) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .padding(8)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }
            HStack(spacing: 16) {
                Toggle(Copy.clipboardOn, isOn: $model.isOn)
                Toggle(Copy.clipboardShowsCopies, isOn: $model.showsCopies).disabled(!model.isOn)
                Spacer(minLength: 0)
                Button(Copy.clipboardClear, role: .destructive) { model.clear() }.disabled(model.clips.isEmpty)
            }
            Text((hasShortcut ? Copy.clipboardShortcut(ClotheslineController.shortcut) + " " : "") + Copy.clipboardPrivacy).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }

    private var hasShortcut: Bool { model.isOn && !ClotheslineController.shortcutFailed }

    private var list: some View {
        let found = model.found
        return List(found, selection: $selected) { clip in
            ClipRow(clip: clip, copy: { copy(clip) }, delete: { model.delete(clip.id) })
        }
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: Clip.ID.self) { ids in
            Button(Copy.copy) { copy(ids) }.disabled(ids.isEmpty)
            Button(Copy.clipDelete, role: .destructive) { ids.forEach(model.delete) }.disabled(ids.isEmpty)
        } primaryAction: { copy($0) }
        .onDeleteCommand { if let selected { model.delete(selected) } }
        .overlay { if found.isEmpty { ContentUnavailableView(Copy.clipboardNoMatch, systemImage: "magnifyingglass") } }
        .motion(value: model.clips.map(\.id))
    }

    private func copy(_ ids: Set<Clip.ID>) {
        if let clip = model.clips.first(where: { ids.contains($0.id) }) { copy(clip) }
    }

    private func copy(_ clip: Clip) {
        Task { if await !model.copy(clip) { NSSound.beep() } }
    }

    @ViewBuilder private var detail: some View {
        if let clip = model.clips.first(where: { $0.id == selected }) {
            ClipDetail(clip: clip) { copy(clip) }.id(clip.id)
        } else {
            ContentUnavailableView(
                Copy.selectClip, systemImage: WindowSection.clipboard.symbol, description: Text(Copy.clipboardPick))
        }
    }
}

private struct ClipRow: View {
    let clip: Clip
    let copy: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail = clip.thumbnail {
                    Image(decorative: thumbnail, scale: 2).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: clip.symbol).foregroundStyle(.secondary)
                }
            }
            .frame(width: 34, height: 34)
            .background(.quaternary.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(Copy.clipTitle(clip)).lineLimit(1)
                ClipFacts(clip: clip)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                Button(Copy.copy, systemImage: "doc.on.doc", action: copy).help(Copy.copy)
                Button(Copy.clipDelete, systemImage: "trash", action: delete).help(Copy.clipDelete)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            // Kept in place, so the row does not change its width; VoiceOver has them in the context menu too.
            .opacity(hovering ? 1 : 0)
        }
        .padding(.vertical, 3)
        .onHover { hovering = $0 }
    }
}

private struct ClipFacts: View {
    let clip: Clip

    var body: some View {
        HStack(spacing: 4) {
            if let app = clip.app { Text("\(app) ·") }
            Text(clip.date, format: .relative(presentation: .named))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

private struct ClipDetail: View {
    /// More makes SwiftUI's text slow; copying always gives all of it.
    private static let shownCharacters = 20_000

    let clip: Clip
    let copy: () -> Void
    @State private var picture: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ClipFacts(clip: clip)
                Spacer()
                if let link = clip.link { Link(Copy.openLink, destination: link) }
                Button(Copy.copy, action: copy).buttonStyle(.borderedProminent)
            }
            ScrollView {
                Group {
                    switch clip.content {
                    case .text(let text, _):
                        let start = text.prefix(Self.shownCharacters)
                        Text(start.endIndex < text.endIndex ? start + "…" : start)
                            .font(.callout.monospaced())
                    case .image:
                        if let image = picture ?? clip.thumbnail {
                            Image(image, scale: 2, label: Text(Copy.clipTitle(clip))).resizable().scaledToFit()
                        }
                    case .files(let urls):
                        Text(urls.prefix(200).map { DisplayText.clean($0.path, max: 1_000) }.joined(separator: "\n") + (urls.count > 200 ? "\n…" : ""))
                            .font(.callout)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(16)
        .task { picture = await clip.picture() }
    }
}

extension Clip {
    var symbol: String {
        switch content {
        case .text: link == nil ? "text.alignleft" : "link"
        case .image: "photo"
        case .files: "doc"
        }
    }
}
