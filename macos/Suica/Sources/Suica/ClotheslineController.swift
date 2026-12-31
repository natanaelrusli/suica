import AppKit
import Carbon.HIToolbox
import SuicaCore
import SwiftUI

/// What the two clothesline windows show.
@MainActor @Observable final class ClotheslineState {
    /// The short look at a new copy.
    var peeking = false
    /// What hangs on it: first the clips before the new one, then the new one too.
    var hung: [Clip] = []
    /// The clothesline opened with the shortcut.
    var open = false
    var selected: Clip.ID?

    /// The picked clip, or the newest when that one is no longer on the line.
    func current(on line: [Clip]) -> Int? {
        line.firstIndex { $0.id == selected } ?? line.indices.first
    }
}

/// The clothesline outside the main window: it drops in under the menu bar for a moment on each copy, and ⌃⌘V opens it
/// over any app to take a copy from.
@MainActor
final class ClotheslineController {
    /// Kept for the life of the app.
    static var shared: ClotheslineController?
    static let shortcut = "⌃⌘V"
    /// macOS did not give Suica the shortcut, so the page does not promise it.
    private(set) static var shortcutFailed = false

    private let model: ClipboardModel
    private let settings: AppearanceSettings
    private let state = ClotheslineState()
    private let peek: ClotheslinePanel
    private let panel: ClotheslinePanel
    private var hidePeek: Task<Void, Never>?
    private var seen: Int
    private var hotKey: EventHotKeyRef?

    init(model: ClipboardModel, settings: AppearanceSettings, navigator: Navigator) {
        self.model = model
        self.settings = settings
        seen = model.copies
        peek = ClotheslinePanel(size: CGSize(width: 480, height: 150))
        peek.ignoresMouseEvents = true
        // Best effort to keep a copy out of a shared screen; newer capture tools may ignore it.
        peek.sharingType = .none
        panel = ClotheslinePanel(size: OpenClothesline.window)
        panel.takesKeys = true
        panel.sharingType = .none
        peek.show(PeekView(state: state).appearance(settings))
        panel.show(
            OpenClothesline(
                model: model, state: state, pick: { [weak self] in self?.pick($0) },
                showList: { [weak self] in
                    self?.close()
                    navigator.selection = .section(.clipboard)
                    LinkDelegate.openMainWindow()
                }
            ).appearance(settings))
        panel.setAccessibilityLabel(Copy.clipboard)
        panel.onKey = { [weak self] in self?.press($0) ?? false }
        panel.onResign = { [weak self] in self?.close() }
        listenForShortcut()
        track()
    }

    private func track() {
        withObservationTracking {
            if model.copies != seen {
                seen = model.copies
                showPeek()
            }
            // Nothing of a cleared history stays on screen.
            if model.clips.isEmpty { state.hung = [] }
            holdShortcut(model.isOn)
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
    }

    private func showPeek() {
        // The open line shows the new copy itself.
        guard model.showsCopies, settings.motion != .off, !state.open else { return }
        hidePeek?.cancel()
        place(peek)
        peek.orderFrontRegardless()
        if !state.peeking { state.hung = Array(model.clips.dropFirst().prefix(2)) }
        state.peeking = true
        hidePeek = Task { [weak self] in
            // The line comes in first, then the new copy is hung on it.
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            if let self { state.hung = Array(model.clips.prefix(3)) }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.state.peeking = false
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            self?.peek.orderOut(nil)
            self?.state.hung = []
        }
    }

    func toggle() {
        guard !state.open else { return close() }
        hidePeek?.cancel()
        state.peeking = false
        peek.orderOut(nil)
        state.hung = []
        model.checkPermission()
        let newest = model.clips.first?.id
        state.selected = newest
        state.open = true
        // What was copied just now belongs on the line too.
        Task {
            await model.check()
            if state.selected == newest { state.selected = model.clips.first?.id }
        }
        place(panel)
        // Takes the keys while the app in front stays in front, so ⌘V goes there afterwards.
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard state.open else { return }
        state.open = false
        panel.orderOut(nil)
    }

    private func pick(_ clip: Clip) {
        Task {
            // The line stays, with the clip marked, when its files are gone.
            if await model.copy(clip) { close() } else { NSSound.beep() }
        }
    }

    private func select(_ clip: Clip) {
        state.selected = clip.id
        AccessibilityNotification.Announcement(Copy.clipTitle(clip)).post()
    }

    /// True when the key was the clothesline's.
    private func press(_ event: NSEvent) -> Bool {
        let clips = Array(model.clips.prefix(Clothesline.shown))
        let index = state.current(on: clips)
        switch Int(event.keyCode) {
        case kVK_Escape: close()
        case kVK_LeftArrow: if let index, index > 0 { select(clips[index - 1]) }
        case kVK_RightArrow: if let index, index + 1 < clips.count { select(clips[index + 1]) }
        case kVK_Return, kVK_ANSI_KeypadEnter: if let index { pick(clips[index]) }
        default: return false
        }
        return true
    }

    /// Under the menu bar of the screen the pointer is on.
    private func place(_ window: NSWindow) {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let width = min(window === panel ? OpenClothesline.window.width : 480, area.width)
        // A panel does not follow the views' preferred colour scheme.
        window.appearance =
            switch settings.mode {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        window.setFrame(
            CGRect(x: (area.midX - width / 2).rounded(), y: area.maxY - window.frame.height, width: width, height: window.frame.height),
            display: true)
    }

    /// Carbon's hot keys need no Accessibility permission, unlike a global event monitor. Two apps with the same one
    /// both get it, and neither is told.
    private func listenForShortcut() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ in
                MainActor.assumeIsolated { ClotheslineController.shared?.toggle() }
                return noErr
            }, 1, &pressed, nil, nil)
    }

    /// Only while the history is on: other apps can have the keys otherwise.
    private func holdShortcut(_ hold: Bool) {
        if hold, hotKey == nil {
            let status = RegisterEventHotKey(
                UInt32(kVK_ANSI_V), UInt32(controlKey | cmdKey), EventHotKeyID(signature: 0x5355_4943, id: 1),
                GetApplicationEventTarget(), 0, &hotKey)
            Self.shortcutFailed = status != noErr
        } else if !hold, let hotKey {
            UnregisterEventHotKey(hotKey)
            self.hotKey = nil
        }
    }
}

/// A clear, borderless window over the other apps that never makes Suica the active one.
private final class ClotheslinePanel: NSPanel {
    var takesKeys = false
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onResign: () -> Void = {}

    init(size: CGSize) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    /// The window sets the view's size, not the other way round. As the content view itself, the host would shrink the
    /// window to nothing while the line is closed, whatever its sizing options.
    func show(_ view: some View) {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let container = NSView(frame: CGRect(origin: .zero, size: frame.size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        contentView = container
    }

    override var canBecomeKey: Bool { takesKeys }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey(event) { return }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        onResign()
    }
}

/// The newest three copies, for the two seconds after one.
private struct PeekView: View {
    let state: ClotheslineState
    @Environment(\.motionLevel) private var motion

    var body: some View {
        ZStack(alignment: .top) {
            if state.peeking {
                Clothesline(clips: state.hung, card: CGSize(width: 128, height: 92), hasPoles: false)
                    .transition(motion == .full ? .offset(y: -150).combined(with: .opacity) : .opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .animation(Motion.animation(.smooth(duration: 0.35), motion), value: state.peeking)
        .accessibilityHidden(true)
    }
}

private struct OpenClothesline: View {
    /// Room for the glass's shadow, which the window would cut off.
    private static let margins = EdgeInsets(top: 8, leading: 40, bottom: 48, trailing: 40)
    static let window = CGSize(width: 924 + margins.leading + margins.trailing, height: 216 + margins.top + margins.bottom)
    private static let shape = RoundedRectangle(cornerRadius: 18)

    let model: ClipboardModel
    let state: ClotheslineState
    let pick: (Clip) -> Void
    let showList: () -> Void
    @Environment(\.glassTintOpacity) private var glassTintOpacity

    var body: some View {
        // Built anew each time it opens, so the line is strung again.
        if state.open {
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Text(Copy.clipboard).font(.headline)
                    Text(model.needsPermission ? Copy.clipboardNeedsPermission : Copy.clipboardKeys)
                        .font(.caption)
                        .foregroundStyle(model.needsPermission ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    Spacer()
                    Button(action: showList) {
                        // The accent colour is lost on dark glass.
                        Label(Copy.clipboardList, systemImage: "list.bullet").foregroundStyle(Color.primary)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                if model.clips.isEmpty {
                    EmptyLine(model: model)
                } else {
                    let line = Array(model.clips.prefix(Clothesline.shown))
                    Clothesline(clips: line, selected: state.current(on: line).map { line[$0].id }, pick: pick)
                }
            }
            .clipShape(Self.shape)
            // After the clip, which would cut off the light on the glass's edge.
            .glass(in: Self.shape)
            // Glass draws its own edge.
            .overlay { if glassTintOpacity == nil { Self.shape.strokeBorder(.separator) } }
            .padding(Self.margins)
        }
    }
}

/// The line with nothing on it, and why.
struct EmptyLine: View {
    let model: ClipboardModel

    var body: some View {
        ZStack {
            Clothesline(clips: []).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(model.isOn ? Copy.clipboardEmpty : Copy.clipboardOff).font(.headline)
                if model.isOn { Text(Copy.clipboardEmptyHint).font(.callout).foregroundStyle(.secondary) }
            }
            .padding(.top, 24)
        }
    }
}
