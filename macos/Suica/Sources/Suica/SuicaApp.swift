import AppKit
import SuicaCore
import SwiftUI

/// Used when the bundle does not name the CLI (for example `swift run`): every call reports unreachable.
private struct UnconfiguredClient: AgentClient {
    func state() async throws(AgentError) -> AgentState { throw AgentError.launchFailed }
    func send(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func skip(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func retry(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func clear(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func clearRecent(_ group: MessageGroup?) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func setPaused(_ paused: Bool) async throws(AgentError) { throw AgentError.launchFailed }
}

extension UnconfiguredClient: DashboardClient {
    func status() async throws(AgentError) -> StatusDocument { throw AgentError.launchFailed }
    func stats() async throws(AgentError) -> StatsDocument { throw AgentError.launchFailed }
    func usage() async throws(AgentError) -> UsageDocument { throw AgentError.launchFailed }
    func agentUsage() async throws(AgentError) -> AgentUsageDocument { throw AgentError.launchFailed }
    func config() async throws(AgentError) -> ConfigDocument { throw AgentError.launchFailed }
    func saveConfig(base: String?, edits: [ConfigEditRequest]) async throws(AgentError) -> SaveResult {
        throw AgentError.launchFailed
    }
    func restartAgent() async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func cleanUp() async throws(AgentError) -> CleanupResult { throw AgentError.launchFailed }
}

extension UnconfiguredClient: ReviewsClient {
    func reviews() async throws(AgentError) -> ReviewListDocument { throw AgentError.launchFailed }
    func mergeRequest(key: String) async throws(AgentError) -> MergeRequestDetail { throw AgentError.launchFailed }
    func queueAgentReview(key: String, choice: ReviewChoice) async throws(AgentError) -> ActionResult {
        throw AgentError.launchFailed
    }
    func reviewOptions(cli: String?) async throws(AgentError) -> ReviewOptions { throw AgentError.launchFailed }
    func postAgentReview(id: Int, inline: Bool) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func discardAgentReview(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func cancelAgentReview(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func approve(key: String, sha: String) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func teamsMessage(key: String, request: TeamsMessageRequest) async throws(AgentError) -> TeamsMessageReply {
        throw AgentError.launchFailed
    }
}

extension UnconfiguredClient: FixesClient {
    func fixes() async throws(AgentError) -> FixListDocument { throw AgentError.launchFailed }
    func queueFix(key: String) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func queuePipelineFix(key: String) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func setWatched(key: String, watched: Bool) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func confirmFix(id: Int, edits: ConfirmEdits) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func retryFix(id: Int, note: String) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func discardFix(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func cancelFix(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func postMissingReplies(id: Int) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func comment(key: String, body: String) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
    func merge(key: String, sha: String, choice: MergeChoice) async throws(AgentError) -> ActionResult {
        throw AgentError.launchFailed
    }
    func close(key: String) async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
}

extension UnconfiguredClient: AttentionClient {
    func attention() async throws(AgentError) -> AttentionDocument { throw AgentError.launchFailed }
}

extension UnconfiguredClient: OfficeClient {
    func office() async throws(AgentError) -> OfficeDocument { throw AgentError.launchFailed }
    func chat(agent: String, sessionId: String) async throws(AgentError) -> OfficeChatDocument {
        throw AgentError.launchFailed
    }
    func send(agent: String, sessionId: String, message: String) async throws(AgentError) -> ActionResult {
        throw AgentError.launchFailed
    }
}

extension UnconfiguredClient: SetupClient {
    func checkGitlab(host: String) async throws(AgentError) -> GitlabCheck { throw AgentError.launchFailed }
    func installAgent() async throws(AgentError) -> ActionResult { throw AgentError.launchFailed }
}

extension UnconfiguredClient: UpdatesClient {
    func checkUpdate() async throws(AgentError) -> UpdateCheck { throw AgentError.launchFailed }
    func applyUpdate() async throws(AgentError) -> UpdateApplied { throw AgentError.launchFailed }
}

extension UnconfiguredClient: LessonsClient {
    func lessons() async throws(AgentError) -> LessonListDocument { throw AgentError.launchFailed }
    func lesson(id: Int) async throws(AgentError) -> LessonDetailDocument? { throw AgentError.launchFailed }
    func archiveLesson(id: Int) async throws(AgentError) -> LessonChangeOutcome { throw AgentError.launchFailed }
    func mergeLessons(keep: Int, gone: Int) async throws(AgentError) -> LessonChangeOutcome {
        throw AgentError.launchFailed
    }
    func lessonsStatus() async throws(AgentError) -> LessonsSetupStatus { throw AgentError.launchFailed }
    func lessonsUsage() async throws(AgentError) -> LessonUsageDocument { throw AgentError.launchFailed }
    func installLessons(confirm: Bool) async throws(AgentError) -> LessonsInstallReply { throw AgentError.launchFailed }
    func uninstallLessons() async throws(AgentError) -> LessonsUninstallReply { throw AgentError.launchFailed }
    func exportLessons(zipTo: String?) async throws(AgentError) -> LessonsExportReply { throw AgentError.launchFailed }
}
extension UnconfiguredClient: IdeasClient {
    func ideas(archived: Bool) async throws(AgentError) -> IdeaListDocument { throw AgentError.launchFailed }
    func createIdea(text: String, projectPath: String?) async throws(AgentError) -> IdeaMutationDocument { throw AgentError.launchFailed }
    func updateIdea(id: Int, revision: Int, text: String, projectPath: String?) async throws(AgentError) -> IdeaMutationDocument { throw AgentError.launchFailed }
    func setIdeaArchived(id: Int, archived: Bool) async throws(AgentError) -> IdeaMutationDocument { throw AgentError.launchFailed }
    func addIdeaNote(id: Int, text: String) async throws(AgentError) -> IdeaMutationDocument { throw AgentError.launchFailed }
    func linkIdeaPlan(id: Int, path: String) async throws(AgentError) -> IdeaMutationDocument { throw AgentError.launchFailed }
    func linkIdeaSession(id: Int, agent: String, sessionId: String) async throws(AgentError) -> IdeaMutationDocument { throw AgentError.launchFailed }
    func ideaPrompt(ids: [Int], question: String?) async throws(AgentError) -> IdeaPromptDocument { throw AgentError.launchFailed }
}

extension UnconfiguredClient: MeetingsClient {
    func meetings(_ arguments: [String], draft: MeetingDraft?) async throws(AgentError) -> MeetingReply {
        throw AgentError.launchFailed
    }
}

extension UnconfiguredClient: TemplatesClient {
    func templates() async throws(AgentError) -> TemplatesDocument { throw AgentError.launchFailed }
    func saveTemplate(name: String, text: String?) async throws(AgentError) -> TemplateSaveResult {
        throw AgentError.launchFailed
    }
}

private let refreshInterval: Duration = .seconds(30)
/// Shorter: an agent that waits for an answer stands still until the Owner sees it.
private let attentionInterval: Duration = .seconds(20)

/// Hands the staged app to the swap script, which waits for this process to exit, then quit.
@MainActor private func relaunchAfterUpdate(_ applied: UpdateApplied) -> Bool {
    guard let script = applied.swapScript, let staged = applied.staged, let target = applied.target else { return false }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: script)
    process.arguments = [String(ProcessInfo.processInfo.processIdentifier), staged, target]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    LinkDelegate.quit()
    return true
}

/// Receives `suica://` links. SwiftUI would open them by building the window's content again, so the
/// window scene turns that off (`handlesExternalEvents`) and the links come here instead.
@MainActor
final class LinkDelegate: NSObject, NSApplicationDelegate {
    /// Set when the app starts, before the system can deliver the link that launched it.
    static var window: WindowModel?
    /// The scenes' own action, kept by the menu bar label when the app starts: it opens the window from outside a
    /// scene (the notch panel) and while the label is hidden.
    static var openWindow: OpenWindowAction?
    /// How many of `window.linksReceived` have opened the window. Here, not in the label: the label comes and goes
    /// with the notch panel and would open the window again for every old link.
    static var linksHandled = 0
    /// Set with `window`; its Drafts are what quitting asks about.
    static var documents: DocumentsModel?
    /// Set with `window`; its recording is closed when the app quits.
    static var meetings: MeetingsModel?
    private var asking = false
    /// Set by `quit()`, for the one quit it asks for.
    private static var quitRequested = false

    /// Every quit of the app's own goes through here, see `applicationShouldTerminate`.
    static func quit() {
        quitRequested = true
        NSApp.terminate(nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let link = urls.compactMap(DeepLink.init(url:)).last, let window = Self.window else { return }
        window.receive(link)
        // The label opens the window for a link; hidden behind the notch panel, it cannot.
        if NotchController.shared?.hidesMenuBarIcon == true {
            Self.linksHandled = window.linksReceived
            Self.openMainWindow()
        }
    }

    static func openMainWindow() {
        // As Open Suica… does: the window sets the Dock icon up when it appears.
        openWindow?(id: "main")
        NSApp.activate()
    }

    /// Quit, the menu's and the updater's alike, with Drafts asks first. The saves are async, so the answer comes later.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let requested = Self.quitRequested || NSAppleEventManager.shared().currentAppleEvent != nil
        Self.quitRequested = false
        // macOS quits an app whose menu bar icon goes away, also when it only makes room for the notch panel. A real
        // quit comes from `quit()` or, from the Dock, a logout or a script, as an Apple event.
        if !requested, NotchController.shared?.hidesMenuBarIcon == true { return .terminateCancel }
        if Self.meetings?.recording != nil, !Self.quitsRecording() { return .terminateCancel }
        guard let documents = Self.documents, !documents.unsavedPaths.isEmpty else { return .terminateNow }
        guard !asking else { return .terminateCancel }
        asking = true
        Task { @MainActor in
            // The alert is the app's only window here; a quit from the popover must not hide it behind others.
            NSApp.activate()
            let quit = await documents.shouldQuit(ask: Self.ask, explain: Self.explain)
            asking = false
            NSApp.reply(toApplicationShouldTerminate: quit)
        }
        return .terminateLater
    }

    private static func quitsRecording() -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = Copy.quitWhileRecording
        alert.informativeText = Copy.quitWhileRecordingDetail
        alert.addButton(withTitle: Copy.keepRecording)  // first: Return
        alert.addButton(withTitle: Copy.stopAndQuit)
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Here, not where the quit is asked for: a quit the Owner takes back must not end the recording.
    func applicationWillTerminate(_ notification: Notification) { Self.meetings?.stopForQuit() }

    private static func ask(_ paths: [String]) -> QuitChoice {
        let alert = NSAlert()
        alert.messageText = Copy.unsavedQuitMessage(count: paths.count)
        alert.informativeText = Copy.unsavedQuitDetail(paths: paths)
        alert.addButton(withTitle: Copy.saveAllDocuments)  // first: Return
        alert.addButton(withTitle: Copy.discardDrafts)
        alert.addButton(withTitle: Copy.cancel).keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .saveAll
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    private static func explain(_ failures: [(path: String, reason: String)]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Copy.quitStopped
        alert.informativeText = Copy.quitStoppedDetail(failures)
        alert.runModal()
    }
}

/// Opens the window for each link received. It sits on the menu bar label, the one view that exists
/// from launch to quit: the window's own scene is gone while the window is closed.
private struct OpenWindowOnLink: ViewModifier {
    let window: WindowModel
    let notch: NotchState
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onChange(of: window.linksReceived, initial: true) { _, count in
            LinkDelegate.openWindow = openWindow
            notch.canOpenWindow = true
            guard count > LinkDelegate.linksHandled else { return }
            LinkDelegate.linksHandled = count
            LinkDelegate.openMainWindow()
        }
    }
}

@main
@MainActor
enum SuicaEntry {
    static func main() {
        if CommandLine.arguments.contains("--review-ui-fixture") {
            ReviewFixtureApp.main()
        } else if CommandLine.arguments.contains("--development-cleanup-ui-fixture") {
            DevelopmentCleanupFixtureApp.main()
        } else {
            SuicaApp.main()
        }
    }
}

/// Read-only UI fixture that copies the installed repository preference into an isolated defaults suite.
private struct DevelopmentCleanupFixtureApp: App {
    @State private var window: WindowModel
    private let fixtureDefaults: UserDefaults

    init() {
        let client = UnconfiguredClient()
        let menu = MenuModel(client: client)
        _window = State(initialValue: WindowModel(client: client, menu: menu))
        let defaults = UserDefaults(suiteName: "com.madhani.suica.cleanup-review-fixture")!
        if let saved = UserDefaults.standard.string(forKey: "developmentCleanup.repositories") {
            defaults.set(saved, forKey: "developmentCleanup.repositories")
        }
        fixtureDefaults = defaults
    }

    var body: some Scene {
        Window("Repository List Fixture", id: "development-cleanup-fixture") {
            DevelopmentCleanupView(window: window)
                .defaultAppStorage(fixtureDefaults)
                .frame(minWidth: 760, minHeight: 600)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                        guard let window = NSApp.windows.first(where: { $0.title == "Repository List Fixture" }) ?? NSApp.keyWindow else { return }
                        let capture: (String) -> Void = { name in
                            guard let content = window.contentView else { return }
                            let bounds = content.bounds
                            guard let bitmap = content.bitmapImageRepForCachingDisplay(in: bounds) else { return }
                            content.cacheDisplay(in: bounds, to: bitmap)
                            if let image = bitmap.representation(using: .png, properties: [:]) {
                                try? image.write(to: URL(fileURLWithPath: "/tmp/suica-development-cleanup-\(name).png"))
                            }
                        }
                        capture("wide")
                        var frame = window.frame
                        frame.size = NSSize(width: 820, height: 900)
                        window.setFrame(frame, display: true)
                        window.contentView?.layoutSubtreeIfNeeded()
                        window.displayIfNeeded()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { capture("narrow") }
                    }
                }
        }
        .defaultSize(width: 1600, height: 1000)
    }
}

struct SuicaApp: App {
    @NSApplicationDelegateAdaptor(LinkDelegate.self) private var linkDelegate
    @State private var model: MenuModel
    @State private var window: WindowModel
    @State private var editor: ConfigEditorModel
    @State private var reviews: ReviewsModel
    @State private var fixes: FixesModel
    @State private var templates: TemplateEditorModel
    @State private var office: OfficeModel
    @State private var onboarding: OnboardingModel
    @State private var lessons: LessonsModel
    @State private var updates: UpdatesModel
    @State private var ideas: IdeasModel
    @State private var meetings: MeetingsModel
    @State private var clipboard: ClipboardModel
    @State private var plans: PlansModel
    @State private var documents: DocumentsModel
    @State private var appearance: AppearanceSettings
    @State private var navigator: Navigator
    @State private var notch = NotchState()
    @State private var attention: AttentionModel
    @State private var celebrations = CelebrationCounter()

    /// Updates need the agent the bundle names; a bare `swift run` has none, so nothing is offered.
    private var updatesOffered: UpdatesModel? { AgentConfig.fromBundle(.main) == nil ? nil : updates }

    init() {
        let agent: any AgentClient
        let dashboard: any DashboardClient
        let reviewsClient: any ReviewsClient
        let fixesClient: any FixesClient
        let templatesClient: any TemplatesClient
        let officeClient: any OfficeClient
        let setupClient: any SetupClient
        let lessonsClient: any LessonsClient
        let ideasClient: any IdeasClient
        let meetingsClient: any MeetingsClient
        let updatesClient: any UpdatesClient
        let attentionClient: any AttentionClient
        if let config = AgentConfig.fromBundle(.main) {
            let client = CLIAgentClient(config: config, runner: ProcessRunner())
            agent = client
            dashboard = client
            reviewsClient = client
            fixesClient = client
            templatesClient = client
            officeClient = client
            setupClient = client
            lessonsClient = client
            ideasClient = client
            meetingsClient = client
            updatesClient = client
            attentionClient = client
        } else {
            agent = UnconfiguredClient()
            dashboard = UnconfiguredClient()
            reviewsClient = UnconfiguredClient()
            fixesClient = UnconfiguredClient()
            templatesClient = UnconfiguredClient()
            officeClient = UnconfiguredClient()
            setupClient = UnconfiguredClient()
            lessonsClient = UnconfiguredClient()
            ideasClient = UnconfiguredClient()
            meetingsClient = UnconfiguredClient()
            updatesClient = UnconfiguredClient()
            attentionClient = UnconfiguredClient()
        }
        let model = MenuModel(client: agent)
        _model = State(initialValue: model)
        // The window reuses the popover's model, so an action started in one blocks the other.
        let window = WindowModel(client: dashboard, menu: model)
        _window = State(initialValue: window)
        LinkDelegate.window = window
        _editor = State(initialValue: ConfigEditorModel(client: dashboard))
        _fixes = State(initialValue: FixesModel(client: fixesClient))
        _templates = State(initialValue: TemplateEditorModel(client: templatesClient))
        _office = State(initialValue: OfficeModel(client: officeClient))
        _lessons = State(initialValue: LessonsModel(client: lessonsClient))
        _ideas = State(initialValue: IdeasModel(client: ideasClient))
        let meetingsModel = MeetingsModel(client: meetingsClient, recorder: MeetingRecorder())
        _meetings = State(initialValue: meetingsModel)
        LinkDelegate.meetings = meetingsModel
        meetingsModel.onStoppedByItself = {
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = Copy.meetingInterruptedTitle
            alert.informativeText = Copy.meetingInterrupted
            alert.addButton(withTitle: Copy.ok)
            alert.runModal()
        }
        Task { @MainActor in await meetingsModel.recover() }
        // Documents reads the Plan folders, so both share one PlansModel.
        let plansModel = PlansModel(store: UserDefaults.standard)
        _plans = State(initialValue: plansModel)
        let documentsModel = DocumentsModel(plans: plansModel)
        _documents = State(initialValue: documentsModel)
        LinkDelegate.documents = documentsModel
        // The swap script gives up waiting for the quit after about 30 s, so it never starts while a Draft could still
        // make the quit ask (and be cancelled): false shows the install failure, and Retry stages again once none is left.
        let updatesModel = UpdatesModel(
            client: updatesClient, store: UserDefaults.standard, now: Date.init,
            relaunch: { applied in
                let unsaved = documentsModel.unsavedPaths
                let isRecording = meetingsModel.recording != nil
                if unsaved.isEmpty, !isRecording { return relaunchAfterUpdate(applied) }
                NSApp.activate()
                let alert = NSAlert()
                alert.messageText = isRecording ? Copy.installNeedsNoRecording : Copy.installNeedsSavedDocuments
                if !unsaved.isEmpty { alert.informativeText = Copy.unsavedQuitMessage(count: unsaved.count) }
                alert.addButton(withTitle: Copy.ok)
                alert.runModal()
                return false
            })
        _updates = State(initialValue: updatesModel)
        let onboardingModel = OnboardingModel(dashboard: dashboard, setup: setupClient)
        _onboarding = State(initialValue: onboardingModel)
        let reviewsModel = ReviewsModel(client: reviewsClient)
        _reviews = State(initialValue: reviewsModel)
        Task { @MainActor in
            await onboardingModel.checkNeeded()
            // Opening the app runs the re-reviews that only wait for a push to settle.
            if !onboardingModel.needsSetup { await reviewsModel.runWaitingRereviews() }
        }
        // Its own task: a slow network must not delay the launch work above.
        if AgentConfig.fromBundle(.main) != nil { Task { @MainActor in await updatesModel.checkIfDue() } }
        Task { @MainActor in await model.runRefreshLoop(every: refreshInterval) }
        PollSignal.listen { model.pollChanged(running: $0) }
        // The notch panel is a plain AppKit window, outside the scenes below, so it gets the models here.
        let appearance = AppearanceSettings()
        _appearance = State(initialValue: appearance)
        let navigator = Navigator()
        _navigator = State(initialValue: navigator)
        // In a task: the panel needs the app object, which exists once the launch has gone on.
        let attention = AttentionModel(client: attentionClient)
        _attention = State(initialValue: attention)
        Task { @MainActor in await attention.runRefreshLoop(every: attentionInterval) }
        let clipboard = ClipboardModel()
        _clipboard = State(initialValue: clipboard)
        Task { @MainActor in await clipboard.run() }
        let notch = NotchState()
        _notch = State(initialValue: notch)
        Task { @MainActor in
            ClotheslineController.shared = ClotheslineController(
                model: clipboard, settings: appearance, navigator: navigator)
            NotchController.shared = NotchController(
                state: notch, model: model, attention: attention, settings: appearance, navigator: navigator,
                reviews: reviewsModel, meetings: meetingsModel, office: OfficeModel(client: officeClient))
        }
    }

    var body: some Scene {
        // The notch panel stands in for the icon while it shows. Read here, so the scenes follow it.
        let iconShown = !notch.hidesMenuBarIcon
        MenuBarExtra(isInserted: .constant(iconShown)) {
            MenuView(
                model: model, window: window, reviews: reviews, settings: appearance, navigator: navigator,
                onboarding: onboarding, updates: updatesOffered, ideas: ideas, meetings: meetings, attention: attention)
                .modifier(Celebrations(model: model, reviews: reviews, settings: appearance, counter: celebrations))
                .appearance(appearance)
        } label: {
            MenuBarIconView(icon: appearance.menuBarIcon, emoji: appearance.menuBarEmoji)
                .modifier(OpenWindowOnLink(window: window, notch: notch))
            if let badge = appearance.menuBarBadge.label(for: model.badgeCount + attention.waiting.count) { Text(badge) }
        }
        .menuBarExtraStyle(.window)

        Window(Copy.appName, id: "main") {
            MainWindow(
                window: window, editor: editor, reviews: reviews, fixes: fixes, templates: templates,
                office: office, lessons: lessons, ideas: ideas, meetings: meetings, clipboard: clipboard, plans: plans, documents: documents, updates: updatesOffered,
                onboarding: onboarding, settings: appearance, navigator: navigator
            )
            .modifier(Celebrations(model: model, reviews: reviews, settings: appearance, counter: celebrations))
            .appearance(appearance)
        }
        .defaultSize(width: 1100, height: 720)
        .handlesExternalEvents(matching: [])
        .commands {
            SidebarCommands()
            NavigationCommands(navigator: navigator, updatesOffered: updatesOffered != nil)
            CommandGroup(replacing: .appTermination) {
                Button("\(Copy.quit) \(Copy.appName)") { LinkDelegate.quit() }.keyboardShortcut("q")
            }
        }
    }
}

/// Confetti and sound for a message sent, an MR approved and inbox zero, in the popover and the
/// window alike; Appearance's Try it reaches the counter through the environment.
private struct Celebrations: ViewModifier {
    let model: MenuModel
    let reviews: ReviewsModel
    let settings: AppearanceSettings
    let counter: CelebrationCounter

    func body(content: Content) -> some View {
        content
            .celebrating(settings, trigger: model.sentCount + reviews.approvedCount + counter.value)
            .onChange(of: model.badgeCount, initial: true) { _, count in counter.badgeChanged(to: count) }
            .environment(counter)
    }
}
