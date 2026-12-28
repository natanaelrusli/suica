import AppKit
import SuicaCore
import SwiftUI

/// What the panel's window, its view and the menu bar icon share.
@MainActor @Observable final class NotchState {
    var expanded = false
    /// The card's tab, kept while the app runs.
    var tab = NotchTab.mergeRequests
    var notch = CGSize.zero
    /// True while the panel shows.
    var active = false
    /// True once the menu bar label has handed over the action that opens the window.
    var canOpenWindow = false
    /// The open card's height as drawn; nil until it has been laid out.
    var openHeight: CGFloat?
    /// How far a wing with words reaches.
    var wideWing: CGFloat = 0

    func wing(for status: NotchStatus) -> CGFloat {
        status == .idle ? 0 : status.caption == nil ? NotchGeometry.wing : wideWing
    }

    /// The panel stands in for the menu bar icon, but only once it can open the window itself: without that,
    /// hiding the icon would leave no way in.
    var hidesMenuBarIcon: Bool { active && canOpenWindow }
}

/// The panel around the MacBook's notch: an icon on each side of it for the agent's status, a running fix named
/// beside it, and a card with status and shortcuts when the pointer rests on it (a click, while Suica only polls or reviews).
/// Design: docs/superpowers/specs/2026-12-24-notch-ui-design.md.
@MainActor
final class NotchController {
    /// Kept for the life of the app.
    static var shared: NotchController?

    /// How long the view takes to close, with the slow end of its curve; the window shrinks after it, or that end would
    /// be cut off as a jump.
    private static let settle = Duration.seconds(1)

    private let panel: NSPanel
    private let container = NotchContainer()
    private let state: NotchState
    private let model: MenuModel
    private let attention: AttentionModel
    private let settings: AppearanceSettings
    private let meetings: MeetingsModel
    private var geometry: NotchGeometry?
    private var hoverTask: Task<Void, Never>?
    private var shrinkTask: Task<Void, Never>?
    /// False for a card opened without the pointer (VoiceOver), which must not close for want of it.
    private var pointerInside = false

    var hidesMenuBarIcon: Bool { state.hidesMenuBarIcon }

    private var status: NotchStatus {
        NotchStatus(menu: model, attention: attention, isRecording: meetings.recording != nil, isSilent: meetings.isSilent)
    }

    init(
        state: NotchState, model: MenuModel, attention: AttentionModel, settings: AppearanceSettings,
        navigator: Navigator, reviews: ReviewsModel, meetings: MeetingsModel, office: OfficeModel
    ) {
        self.state = state
        self.model = model
        self.attention = attention
        self.settings = settings
        self.meetings = meetings
        panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Above the menu bar, on every Space and beside full-screen apps, and never the app's main window.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.setAccessibilityLabel(Copy.notchPanel)

        let host = NotchHost(
            rootView: NotchView(
                state: state, model: model, attention: attention, settings: settings, navigator: navigator,
                reviews: reviews, meetings: meetings, office: office
            ) { [weak self] open in
                self?.setExpanded(open, after: .zero)
            }
            .appearance(settings))
        // The container sets the view's size; the content must not.
        host.sizingOptions = []
        container.onHover = { [weak self] inside in
            guard let self else { return }
            pointerInside = inside
            if inside, !status.opensOnHover { return }
            // A short dwell, so a pointer crossing to a menu does not open the panel.
            setExpanded(inside, after: inside ? .milliseconds(120) : .milliseconds(220))
        }
        container.addSubview(host)
        panel.contentView = container

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        track()
    }

    /// Places the panel now and again whenever something `place` read has changed.
    private func track() {
        withObservationTracking {
            place()
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
    }

    /// `settled` once the view has had time to close: only then may the window shrink.
    private func place(settled: Bool = false) {
        // The built-in display is the only one with a notch; with the lid closed there is none, and no panel.
        let screen = NSScreen.screens.first { $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil }
        geometry = screen.flatMap {
            NotchGeometry(screen: $0.frame, left: $0.auxiliaryTopLeftArea, right: $0.auxiliaryTopRightArea)
        }
        guard settings.showsNotch, let geometry else {
            shrinkTask?.cancel()
            state.expanded = false
            state.active = false
            panel.orderOut(nil)
            return
        }
        state.notch = geometry.notch.size
        container.openSize = geometry.expanded.size
        state.wideWing = geometry.wideWing
        state.active = true
        let status = status
        let frame =
            state.expanded
            ? geometry.expanded(height: state.openHeight)
            : geometry.collapsed(wing: state.wing(for: status))
        shrinkTask?.cancel()
        if settled || !panel.isVisible || frame.contains(panel.frame) {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            // A window that shrank away from under the pointer is not told that the pointer left.
            if pointerInside, state.expanded, !frame.contains(NSEvent.mouseLocation) { setExpanded(false, after: .milliseconds(220)) }
        } else {
            shrinkTask = Task { [weak self] in
                try? await Task.sleep(for: Self.settle)
                guard !Task.isCancelled else { return }
                self?.place(settled: true)
            }
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func setExpanded(_ open: Bool, after delay: Duration) {
        hoverTask?.cancel()
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            if state.expanded != open { state.openHeight = nil }
            if open, !state.expanded {
                if let tab = status.tab { state.tab = tab }
                Task { await attention.refresh() }
            }
            state.expanded = open
            // Now, not on the next turn: the window has grown before the view opens into it.
            place()
        }
    }
}

/// The panel's view, clickable while another app is active: Suica is seldom the active one.
private final class NotchHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Holds the panel's view at its full, open size, centred at the top, whatever the window shows of it. The view never
/// sees the window change size, so an animation cannot carry that change along and drift away from the notch.
/// Also reports the pointer entering and leaving, while another app is active too.
private final class NotchContainer: NSView {
    var onHover: (Bool) -> Void = { _ in }
    var openSize = CGSize.zero { didSet { if openSize != oldValue { needsLayout = true } } }
    private var area: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        subviews.first?.frame = CGRect(
            x: (bounds.width - openSize.width) / 2, y: 0, width: openSize.width, height: openSize.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let new = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(new)
        area = new
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }

    override func mouseExited(with event: NSEvent) { onHover(false) }
}

/// The notch's outline carried on: the top corners curve out into the menu bar, the bottom ones are rounded.
private struct NotchShape: Shape {
    var ear: CGFloat
    var radius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, radius) }
        set {
            ear = newValue.first
            radius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let left = rect.minX + ear
        let right = rect.maxX - ear
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + ear), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: left + radius, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: right - radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - radius), control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: right, y: rect.minY + ear))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// The black shape that continues the notch: as wide as the notch and its wings when closed, and a card when open.
struct NotchView: View {
    let state: NotchState
    let model: MenuModel
    let attention: AttentionModel
    let settings: AppearanceSettings
    let navigator: Navigator
    let reviews: ReviewsModel
    let meetings: MeetingsModel
    /// The panel's own: the Office page animates from what its model's last reading changed.
    let office: OfficeModel
    /// Opens the card on a click, and closes it after one of its buttons opened the window.
    let setExpanded: (Bool) -> Void
    @Environment(\.motionLevel) private var motion

    private var status: NotchStatus {
        NotchStatus(menu: model, attention: attention, isRecording: meetings.recording != nil, isSilent: meetings.isSilent)
    }
    private var running: [RunningReview] { model.state?.agentReview?.allRunning ?? [] }
    private var fixing: [RunningFix] { model.state?.runningFixes ?? [] }
    private var wings: Bool { state.expanded || status != .idle }
    /// Open, the wings stay as they are, so nothing beside the notch jumps.
    private var side: CGFloat { state.expanded ? max(state.wing(for: status), NotchGeometry.wing) : state.wing(for: status) }
    private var ear: CGFloat { wings ? NotchGeometry.ear : 0 }

    var body: some View {
        let shape = NotchShape(ear: ear, radius: state.expanded ? 24 : 11)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // An empty wing still takes its width, so the notch stays in the middle.
                Color.clear.frame(width: side).overlay { leading }
                Color.clear.frame(width: state.notch.width)
                Color.clear.frame(width: side).overlay { trailing }
            }
            .frame(height: state.notch.height)
            if state.expanded {
                details.transition(content)
            }
        }
        .padding(.horizontal, ear)
        .background(.black, in: shape)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
            // The window then shrinks to the card, so the room under it takes no pointer or clicks.
            if state.expanded { state.openHeight = height }
        }
        // What comes in stays inside the outline while it grows.
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture { if !state.expanded { setExpanded(true) } }
        .accessibilityAction(named: Copy.notchPanel) { setExpanded(!state.expanded) }
        // The notch is black whatever the Appearance mode.
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.animation(Self.glide, motion), value: state.expanded)
        .animation(Motion.animation(Motion.layout, motion), value: state.tab)
        .animation(Motion.animation(Self.glide, motion), value: wings)
        .animation(Motion.animation(Self.glide, motion), value: side)
        .animation(Motion.animation(Motion.content, motion), value: icon)
    }

    /// One curve for width, height and corners, both ways, so they move as one: it starts and ends gently, never
    /// bounces, and turns around smoothly when the pointer leaves half way.
    private static let glide = Animation.smooth(duration: 0.6)

    /// The content fades in once the outline has made room, and is gone before it closes.
    private var content: AnyTransition {
        switch motion {
        case .full:
            .asymmetric(
                insertion: .opacity.combined(with: .offset(y: -6)).animation(.smooth(duration: 0.4).delay(0.14)),
                removal: .opacity.combined(with: .offset(y: -6)).animation(.smooth(duration: 0.3)))
        case .reduced: .opacity
        case .off: .identity
        }
    }

    /// The old tab goes at once and the new one fades in once the buttons below have moved, so nothing overlaps.
    private var tabContent: AnyTransition {
        switch motion {
        case .full: .asymmetric(insertion: .opacity.animation(.smooth(duration: 0.25).delay(0.2)), removal: .identity)
        case .reduced: .asymmetric(insertion: .opacity, removal: .identity)
        case .off: .identity
        }
    }

    /// Which icons the wings show, so that they change over softly.
    private var icon: Int {
        switch status {
        case .idle: 0
        case .waiting: 1
        case .unreachable: 2
        case .reviewing: 3
        case .finished: 4
        case .paused: 5
        case .polling: 6
        case .needsYou: 7
        case .fixing: 8
        case .recording: 9
        }
    }

    /// A wing's icon comes in from the notch as the wing slides out, and goes back into it.
    private func wingIcon(from edge: UnitPoint) -> AnyTransition {
        switch motion {
        case .full:
            .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.8, anchor: edge))
                    .animation(.smooth(duration: 0.4).delay(0.16)),
                removal: .opacity.combined(with: .scale(scale: 0.8, anchor: edge)).animation(.smooth(duration: 0.4)))
        case .reduced: .opacity
        case .off: .identity
        }
    }

    private var pulse: LoopingSymbol.Loop { motion == .full ? .pulse : .none }
    private var spin: LoopingSymbol.Loop { motion == .full ? .spin : .none }

    /// Left of the notch: what goes on.
    @ViewBuilder private var leading: some View {
        if wings {
            HStack(spacing: 5) {
                switch status {
                case .recording(let isSilent):
                    // Still, also with full motion: it may stay for hours.
                    Image(systemName: isSilent ? "mic.slash.fill" : "record.circle")
                        .foregroundStyle(isSilent ? .yellow : .red)
                        .accessibilityLabel(isSilent ? Copy.meetingSilent : Copy.recordingMeeting)
                case .waiting(let sessions):
                    LoopingSymbol(name: "hand.raised.fill", color: .orange, loop: pulse)
                        .accessibilityElement()
                        .accessibilityLabel(sessions.first.map(Copy.notchWaiting) ?? "")
                case .unreachable(let error):
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .accessibilityLabel(error)
                case .reviewing(let reviews):
                    LoopingSymbol(name: "text.magnifyingglass", color: settings.accent ?? .accentColor, loop: pulse)
                        .accessibilityElement()
                        .accessibilityLabel(Copy.notchReviewing(reviews.count))
                case .fixing:
                    LoopingSymbol(name: "wrench.and.screwdriver.fill", color: settings.accent ?? .accentColor, loop: pulse)
                        .accessibilityElement()
                        .accessibilityLabel(Copy.notchFixing(status.caption?.subject ?? ""))
                case .finished(let run):
                    Image(systemName: run.failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(run.failed ? .red : .green)
                        .accessibilityLabel(Copy.notchFinished(run))
                case .paused:
                    Image(systemName: "pause.fill").foregroundStyle(.orange).accessibilityLabel(Copy.paused)
                case .needsYou:
                    // The count on the right says it.
                    Image(systemName: "tray.full.fill").foregroundStyle(.orange).accessibilityHidden(true)
                case .polling, .idle:
                    LoopingSymbol(
                        name: "dot.radiowaves.left.and.right", color: status == .polling ? .green : .gray,
                        loop: status == .polling ? pulse : .none
                    )
                    .accessibilityElement()
                    .accessibilityLabel(Copy.running)
                }
                if let caption = status.caption {
                    words(caption.what).foregroundStyle(.white).accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, status.caption == nil ? 0 : 8)
            .transition(wingIcon(from: .trailing))
        }
    }

    /// Right of the notch: with whom, and a figure when there is one: what needs the Owner first, then a limit that
    /// runs out.
    @ViewBuilder private var trailing: some View {
        if wings {
            let needsYou = model.badgeCount + attention.waiting.count
            HStack(spacing: 5) {
                if let caption = status.caption {
                    Spacer(minLength: 0)
                    words(caption.subject).foregroundStyle(.white.opacity(0.85)).help(caption.subject)
                }
                if needsYou > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "bubble.left.fill").font(.system(size: 10))
                        Text("\(needsYou)")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(needsYou)))
                    }
                    .fixedSize()
                    .foregroundStyle(.orange)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Copy.notchNeedsYou(needsYou))
                } else if !running.isEmpty || !fixing.isEmpty {
                    LoopingSymbol(name: "progress.indicator", color: .white.opacity(0.8), loop: spin)
                        .accessibilityHidden(true)
                } else if let limit = attention.limitWarning {
                    Text("\(limit.percent)%")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .fixedSize()
                        .foregroundStyle(limit.percent >= 95 ? .red : .orange)
                        .accessibilityLabel(Copy.notchLimit(limit))
                } else if status == .polling {
                    LoopingSymbol(
                        name: "arrow.triangle.2.circlepath", color: .white.opacity(0.7), size: 12, loop: spin
                    )
                    .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, status.caption == nil ? 0 : 8)
            .transition(wingIcon(from: .leading))
        }
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .contentTransition(.opacity)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(NotchTab.allCases, id: \.self, content: tabButton)
                Spacer(minLength: 0)
                Text(model.isPaused ? Copy.paused : Copy.running).font(.caption).foregroundStyle(.secondary)
                chip(nil, "power", help: Copy.quit) { LinkDelegate.quit() }
            }
            if let since = meetings.recordingSince { StopRecordingButton(model: meetings, since: since) }
            if let error = model.errorText {
                Text(error).font(.caption).foregroundStyle(.yellow).lineLimit(2)
            }
            // On every tab: the Agents one cannot count threads it does not see.
            if attention.document?.t3Readable == false {
                Text(Copy.t3Unreadable).font(.caption).foregroundStyle(.yellow).lineLimit(2)
            }
            VStack(alignment: .leading, spacing: 10) {
                switch state.tab {
                case .mergeRequests: mergeRequests
                case .agents: agents
                case .system: NotchSystem { open(.section(.system)) }
                }
            }
            // Read only while the tab is open; the id starts this again for each one.
            .task { if state.tab == .agents { await office.runPollLoop(every: .seconds(5)) } }
            .id(state.tab)
            .transition(tabContent)
            HStack(spacing: 6) {
                chip(Copy.notchMessages(model.badgeCount), "bubble.left.and.bubble.right") { open(.section(.messages)) }
                chip(Copy.notchToReview(model.state?.reviewRequested ?? 0), "checklist") { open(.section(.reviews)) }
                Spacer(minLength: 0)
                chip(
                    model.isPaused ? Copy.resumeShort : Copy.pauseShort, model.isPaused ? "play.fill" : "pause.fill"
                ) {
                    Task { await model.togglePause() }
                }
                chip(Copy.openShort, "macwindow") { open(nil) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .frame(width: NotchGeometry.expandedSize.width - 2 * NotchGeometry.ear, alignment: .leading)
    }

    /// Drawn by hand: a segmented picker is grey in a window that is not active, as the panel never is.
    private func tabButton(_ tab: NotchTab) -> some View {
        let selected = state.tab == tab
        let waiting = tab == .agents ? attention.waiting.count : 0
        return Button { state.tab = tab } label: {
            HStack(spacing: 4) {
                Text(Copy.notchTab(tab))
                if waiting > 0 { Text("\(waiting)").monospacedDigit().foregroundStyle(.orange) }
            }
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(.white.opacity(selected ? 1 : 0.6))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.white.opacity(selected ? 0.2 : 0), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(waiting > 0 ? "\(Copy.notchTab(tab)), \(Copy.notchNeedsYou(waiting))" : Copy.notchTab(tab))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// What Suica does with MRs. Two of each at most: the panel is a glance, and the window lists the rest.
    @ViewBuilder private var mergeRequests: some View {
        let reviewed = model.state?.recentReviews ?? []
        ForEach(running.prefix(2), id: \.id) { review in
            ReviewingNow(
                running: review,
                queued: review.id == running.prefix(2).last?.id ? model.state?.agentReview?.queued.count ?? 0 : 0)
        }
        ForEach(fixing.prefix(2), id: \.id) { fix in
            Label(
                Copy.notchFixing(DisplayText.clean(fix.mrTitle ?? fix.mrKey, max: 120)),
                systemImage: "wrench.and.screwdriver"
            )
            .font(.callout)
            .lineLimit(2)
        }
        if !reviewed.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(Copy.notchReviewed).font(.caption).foregroundStyle(.secondary)
                ForEach(reviewed.prefix(2), id: \.id) { review in
                    ReviewedRow(review: review) {
                        Task { await reviews.select(review.mrKey) }
                        open(.section(.reviews))
                    }
                }
            }
        } else if running.isEmpty, fixing.isEmpty {
            empty(Copy.notchNoReviews)
        }
    }

    /// The Coding Agents of this Mac: who waits, who works, who just ended, and Claude's limits.
    @ViewBuilder private var agents: some View {
        let shown = NotchAgents(
            attention: attention.document, sessions: office.errorText == nil ? office.sessions : nil)
        ForEach(shown.waiting) { session in
            WaitingRow(session: session) {
                if session.source == "t3" {
                    openT3Code()
                    setExpanded(false)
                } else {
                    open(.section(.office))
                }
            }
        }
        ForEach(shown.sessions) { session in WorkingRow(session: session) { open(.section(.office)) } }
        ForEach(shown.finished) { FinishedRow(run: $0) }
        if let error = office.errorText {
            // The same one already shows above the tab.
            if error != model.errorText { Text(error).font(.caption).foregroundStyle(.yellow).lineLimit(2) }
        } else if shown.isEmpty {
            empty(office.loaded ? Copy.notchNoAgents : Copy.loading)
        }
        if let document = attention.document, !document.limits.isEmpty {
            LimitsRow(limits: document.limits, readAt: document.limitsAt)
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func chip(_ title: String?, _ symbol: String, help: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let title { Label(title, systemImage: symbol) } else { Image(systemName: symbol) }
            }
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(.white.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverLift(cornerRadius: 12)
        .help(help ?? title ?? "")
        .accessibilityLabel(title ?? help ?? "")
    }

    /// Opens the window on `item`, or where it would open anyway, and closes the panel.
    private func open(_ item: SidebarItem?) {
        if let item { navigator.selection = item }
        LinkDelegate.openMainWindow()
        setExpanded(false)
    }
}
