import AppKit
import SwiftUI
import SidemoonCompanion
import SidemoonCore

/// A stand-in engine for previews: one session whose answers take a while.
final class PreviewEngine: CompanionEngine, @unchecked Sendable {
    static let answerDelay: TimeInterval = 30
    static let session: Session = {
        var s = Session(id: "00000000-0000-4000-8000-000000000001")
        s.name = "website-redesign"
        s.cwd = "/tmp/preview"
        s.channelConnected = true
        s.lastEventAt = Date()
        s.lastReply = "Open the billing page and show me what plan you are on."
        return s
    }()

    /// A handful of sessions in different states, for the picker.
    static let several: [Session] = {
        func make(_ suffix: String, _ name: String, _ folder: String, _ state: SessionState, _ kind: SessionKind, age: TimeInterval) -> Session {
            var s = Session(id: "00000000-0000-4000-8000-0000000000\(suffix)")
            s.name = name
            s.cwd = "/Users/me/Projects/\(folder)"
            s.state = state
            s.kind = kind
            s.lastEventAt = Date().addingTimeInterval(-age)
            return s
        }
        return [
            session,
            make("02", "API-SERVER", "api-server", .working, .background, age: 20),
            make("03", "mobile app redesign", "Projects", .idle, .background, age: 60),
            make("04", "Notes - Revisit", "notes", .needsInput, .background, age: 90),
            make("05", "scratch terminal", "notes", .idle, .interactive, age: 120),
        ]
    }()

    /// Sessions Claude Code would not reopen, next to ones that are fine, for the greyed rows of the picker.
    static let withUnreachable: [Session] = {
        func make(_ suffix: String, _ name: String, _ cwd: String, _ blocker: ResumeBlocker?, age: TimeInterval) -> Session {
            var s = Session(id: "00000000-0000-4000-8000-0000000001\(suffix)")
            s.name = name
            s.cwd = cwd
            s.kind = .background
            s.blocker = blocker
            s.lastEventAt = Date().addingTimeInterval(-age)
            return s
        }
        return [
            session,
            make("02", "api-server", "/Users/me/Projects/api-server", nil, age: 30),
            make("03", "quick question", "/Users/me", .homeFolder, age: 60),
            make("04", "billing-service", "/Users/me/Projects/billing-service", .loginNeeded, age: 90),
            make("05", "design-notes", "/Users/me/Projects/design-notes", .noTranscript, age: 120),
            make("06", "general-scrolling", "/Users/me/Projects/general-scrolling", .waitingInTerminal, age: 150),
        ]
    }()

    /// A background session whose folder was deleted.
    static let goneFolder = "/Users/me/Projects/old-prototype"
    static let folderGone: Session = {
        var s = Session(id: "00000000-0000-4000-8000-000000000201")
        s.name = "old-prototype"
        s.cwd = goneFolder
        s.kind = .background
        s.lastEventAt = Date().addingTimeInterval(-15)
        return s
    }()

    /// A terminal session started with plain claude.
    static let plainTerminal: Session = {
        var s = Session(id: "00000000-0000-4000-8000-000000000202")
        s.name = "notes"
        s.cwd = "/Users/me/Projects/notes"
        s.kind = .interactive
        s.lastEventAt = Date().addingTimeInterval(-10)
        return s
    }()

    private let list: [Session]
    private let delay: TimeInterval
    private let failureLock = NSLock()
    private var failureNow: DeliveryError?
    /// Every send fails this way while set; a preview can clear it to let the next one through.
    var failure: DeliveryError? {
        get { failureLock.withLock { failureNow } }
        set { failureLock.withLock { failureNow = newValue } }
    }
    /// `failure`: every send fails this way at once, with Claude Code's words as the detail.
    init(sessions: [Session], delay: TimeInterval = PreviewEngine.answerDelay, failure: DeliveryError? = nil) {
        list = sessions
        self.delay = delay
        self.failureNow = failure
    }

    func start() throws -> EngineStartOutcome { .running }
    func stop() {}
    func sessions() -> [Session] { list + chatsLock.withLock { started } }
    func stop(_ sessionId: String) -> Engine.StopOutcome { .stopped }
    private let chatsLock = NSLock()
    private var started: [Session] = []
    func newChat(name: String) -> String {
        var s = Session(id: UUID().uuidString.lowercased())
        s.kind = .chat
        s.name = name
        s.lastEventAt = Date()
        chatsLock.withLock { started.append(s) }
        return s.id
    }
    func subscribe(_ handler: @escaping @Sendable (Session) -> Void) {}
    func send(_ request: SendRequest) -> SendResult {
        if let failure {
            var r = SendResult(ok: false, sessionId: request.session, route: .background, reply: nil,
                               error: failure.description, detail: Preview.refusalDetail)
            r.failure = failure
            return r
        }
        Thread.sleep(forTimeInterval: delay)
        return SendResult(ok: true, sessionId: request.session, route: .channel, reply: "Team.", error: nil, detail: nil)
    }

    /// What starting a new session does in the previews: fails this way, or takes `delay` and starts nothing.
    var startFailure: NewSessionError?
    var homeRefused = false
    func startSession(_ request: NewSessionRequest) -> NewSessionResult {
        if let startFailure { return NewSessionResult(sessionId: nil, failure: startFailure, detail: Preview.startDetail) }
        Thread.sleep(forTimeInterval: delay)
        return NewSessionResult(sessionId: nil, failure: .notConfirmed, detail: nil)
    }
    func homeFolderRefused() -> Bool { homeRefused }
}

/// Stand-ins for the setup's side effects, so previews never touch the real system.
struct PreviewClaudeFinder: ClaudeFinder {
    /// False: only the login shell finds `claude`, somewhere the engine does not look, and ~/.local/bin is not on PATH.
    let usual: Bool
    func lookup() -> ClaudeLookup {
        usual
            ? ClaudeLookup(enginePath: "/Users/me/.local/bin/claude", loginShellPath: nil, pathEntries: ["/Users/me/.local/bin", "/usr/bin"])
            : ClaudeLookup(enginePath: nil, loginShellPath: "/Users/me/.npm-global/bin/claude", pathEntries: ["/Users/me/.npm-global/bin"])
    }
}

struct PreviewHooks: HooksService {
    enum Mode { case none, ours, otherCopy }
    let mode: Mode
    let settingsPath = "/Users/me/.claude/settings.json"
    func status() throws -> HooksInstaller.Status {
        switch mode {
        case .none: return .init(installed: [], missing: Constants.Hooks.events, commands: [])
        case .ours: return .init(installed: Constants.Hooks.events, missing: [], commands: [command(for: Preview.helper)])
        case .otherCopy:
            return .init(installed: Constants.Hooks.events, missing: [], commands: [command(for: "/Users/me/.local/bin/sidemoon")])
        }
    }
    func install(helper: String) throws -> HooksInstaller.Outcome { .init(changed: false, backupPath: nil) }
    func uninstall() throws -> HooksInstaller.Outcome { .init(changed: false, backupPath: nil) }
    func command(for helper: String) -> String { HooksInstaller(settingsPath: settingsPath, executablePath: helper).hookCommand }
}

struct PreviewFiles: SetupFiles {
    let contents: [String: Data]
    func exists(_ path: String) -> Bool { contents[path] != nil }
    func isExecutable(_ path: String) -> Bool { path.hasPrefix("/Users/me/.local/bin") }
    func read(_ path: String) -> Data? { contents[path] }
    func createDirectory(_ path: String, permissions: Int) throws {}
    func write(_ data: Data, to path: String, permissions: Int) throws {}
}

struct PreviewPermission: ScreenCapturePermission {
    let granted: Bool
    func isGranted() -> Bool { granted }
    func request() {}
    func openSettings() {}
}

struct PreviewRelauncher: AppRelauncher {
    var canRelaunch: Bool { true }
    func relaunch() {}
}

/// `SidemoonApp --render-preview <directory>` writes PNGs of the mascot states and a formatted reply,
/// in light and dark, so the design can be checked without running the companion.
@MainActor
enum Preview {
    static let settleTime: TimeInterval = 0.4
    /// Set to render only the badge sheet (quick checks of the badge).
    static let badgesOnlyVariable = "SIDEMOON_PREVIEW_BADGES_ONLY"
    /// Set to render only the kept-captures previews (quick checks of failed sends).
    static let keptOnlyVariable = "SIDEMOON_PREVIEW_KEPT_ONLY"
    /// Set to render only the model previews (the setting, /model in a chat, models in the list and the header).
    static let modelsOnlyVariable = "SIDEMOON_PREVIEW_MODELS_ONLY"
    /// Set to render only the session details previews (the card under the header, and in the list).
    static let infoOnlyVariable = "SIDEMOON_PREVIEW_INFO_ONLY"
    /// Set to render only the Stop previews.
    static let stopOnlyVariable = "SIDEMOON_PREVIEW_STOP_ONLY"
    /// How long the preview's held captures wait before counting on: longer than the whole render.
    static let heldStill: TimeInterval = 3600
    /// The longest a preview waits for a send to finish.
    static let sendSettleLimit: TimeInterval = 5
    static let largeMascot: CGFloat = 128
    static let sample = """
    # Next step
    Open **Settings**, then choose *Privacy & Security*. The switch you want is `Screen Recording`; see [the guide](https://example.com).

    ## What I can see
    - The sign-up form is filled in
      - except the phone number
    - The **Continue** button is disabled

    1. Enter the phone number
    2. Tick the terms box
    3. Press Continue

    > If a code is sent to your phone, show me the next screen.

    ```sh
    open ~/Applications/Sidemoon.app
    ```

    | Field | State |
    |---|---|
    | Email | filled |
    | Phone | **missing** |

    ---
    ### Note
    Nothing was sent to the site yet.
    """

    /// The waiting badge on the mascot panel: counts 1, 2, the cap and one above it, at the smallest, standard and
    /// largest size, at rest and fully swollen, each panel outlined so clipping shows, on a light and a dark desktop.
    static func renderBadges(to dir: URL) {
        let m = Design.Mascot.self
        let counts = [1, 2, m.badgeMaxCount, m.badgeMaxCount + 1]
        let zooms = [Design.Zoom.minimum, Design.Zoom.standard, Design.Zoom.maximum]
        for dark in [false, true] {
            for zoom in zooms {
                Design.zoom = zoom
                let panel = CompanionConstants.Layout.mascotSize
                let sheet = VStack(alignment: .leading, spacing: Design.Space.l) {
                    ForEach([CGFloat(1), m.badgePulseScale], id: \.self) { scale in
                        HStack(spacing: Design.Space.l) {
                            ForEach(counts, id: \.self) { count in
                                MascotPanelContent(figure: MascotFigure(state: .idle, countdown: nil), badge: count, stillBadgeScale: scale)
                                    .overlay(Rectangle().strokeBorder(Color.red.opacity(previewOutlineOpacity), lineWidth: 1))
                                    .frame(width: panel, height: panel)
                                    .clipped()
                            }
                        }
                    }
                }
                .padding(Design.Space.xl)
                .background(dark ? Color(white: previewDarkDesktop) : Color(white: previewLightDesktop))
                snapshot(sheet, dark: dark, to: dir.appendingPathComponent("badge-\(zoom)-\(dark ? "dark" : "light").png"))
            }
        }
        Design.zoom = Design.Zoom.standard
    }
    /// The panel outline in the badge sheet, and the two desktops behind it.
    static let previewOutlineOpacity = 0.5
    static let previewLightDesktop = 0.93
    static let previewDarkDesktop = 0.12

    static func render(to directory: String) {
        let dir = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment[keptOnlyVariable] != nil { renderKeptCaptures(to: dir); return }
        if ProcessInfo.processInfo.environment[modelsOnlyVariable] != nil { renderModels(to: dir); return }
        if ProcessInfo.processInfo.environment[infoOnlyVariable] != nil { renderNewSessionAndHidden(to: dir); return }
        if ProcessInfo.processInfo.environment[stopOnlyVariable] != nil { renderStop(to: dir); return }
        renderBadges(to: dir)
        if ProcessInfo.processInfo.environment[badgesOnlyVariable] != nil { return }
        var halfway = NoteCountdown()
        for _ in 0..<(halfway.totalTicks / 3) { halfway.tick() }
        let states: [MascotState] = [.idle, .capturing, .holding, .sending, .waiting, .reply, .error]

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            let mascots = VStack(spacing: Design.Space.xxl) {
                HStack(spacing: Design.Space.xl) {
                    ForEach(states, id: \.label) { MascotFigure(state: $0, countdown: $0 == .holding ? halfway : nil) }
                }
                HStack(spacing: Design.Space.xl) {
                    ForEach(states, id: \.label) {
                        MascotFigure(state: $0, countdown: $0 == .holding ? halfway : nil, side: largeMascot)
                    }
                }
            }
            .padding(Design.Space.xxl)
            .background(Color(nsColor: .windowBackgroundColor))
            snapshot(mascots, dark: dark, to: dir.appendingPathComponent("mascot-\(suffix).png"))

            let reply = MarkdownView(sample)
                .padding(.horizontal, Design.Space.bubbleHorizontal)
                .padding(.vertical, Design.Space.bubbleVertical)
                .frame(width: Design.Bubble.width)
                .background(Color.paper)
            snapshot(reply, dark: dark, to: dir.appendingPathComponent("reply-\(suffix).png"))

            let now = Date()
            let entries = [
                ThreadEntry(role: .session, text: "Open the billing page and show me what plan you are on.", date: now),
                ThreadEntry(role: .you, text: "", attachments: [CompanionConstants.Messages.captureAttachmentName], date: now),
                ThreadEntry(role: .session, text: "You are on **Starter**. Click `Upgrade`, then pick *Team*:\n\n1. Choose yearly billing\n2. Show me the summary before you pay", date: now),
                ThreadEntry(role: .you, text: "is this the right invoice?", attachments: ["invoice-november.pdf", "terms.txt"], date: now,
                            delivery: .sending),
                ThreadEntry(role: .you, text: "and this one", date: now, delivery: .failed(CompanionError.busy.title)),
            ]
            let thread = VStack(alignment: .leading, spacing: Design.Bubble.entrySpacing) {
                ForEach(entries) { ThreadEntryView(entry: $0, sessionName: "website-redesign") }
            }
            .padding(.horizontal, Design.Space.bubbleHorizontal)
            .padding(.vertical, Design.Space.bubbleVertical)
            .frame(width: Design.Bubble.width)
            .background(Color.paper)
            snapshot(thread, dark: dark, to: dir.appendingPathComponent("thread-\(suffix).png"))

            let noop = BubbleActions(showMenu: {}, copyReply: {}, capture: {}, submitNote: {}, cancelNote: {}, close: {},
                                     dropFiles: { _ in })
            let scratch = CaptureStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("sidemoon-preview-\(UUID().uuidString)", isDirectory: true))

            let empty = CompanionModel(engine: PreviewEngine(sessions: []), capture: ScreencaptureProvider(), store: scratch)
            bubbleSnapshot(empty, actions: noop, dark: dark, to: dir.appendingPathComponent("bubble-empty-\(suffix).png"))

            let picking = CompanionModel(engine: PreviewEngine(sessions: PreviewEngine.several), capture: ScreencaptureProvider(),
                                         store: scratch)
            picking.startEngine()
            picking.selectTarget(PreviewEngine.session.id)
            let picker = SessionPicker(model: picking) {}
                .padding(.horizontal, Design.Space.bubbleHorizontal)
                .padding(.vertical, Design.Space.bubbleVertical)
                .frame(width: Design.Bubble.width)
                .background(Color.paper)
            snapshot(picker, dark: dark, to: dir.appendingPathComponent("picker-\(suffix).png"))

            // A wide table with long last-column notes, the case that used to overlap.
            let wide = """
            | Name | .ai | .com | .dev | .app | Notes |
            |---|---|---|---|---|---|
            | **Quasimoon** | free | taken | free | free | Best story, fits the mascot, no GitHub collision |
            | **Coorbit** | free | taken | free | free | Shares your orbit. Short and techy, but spelling it aloud is awkward |
            | **Minimoon** | free | taken | taken | taken | Good name, but only one ending is open |
            """
            for theme in Design.Theme.allCases {
                picking.setTheme(theme)
                let table = MarkdownView(wide)
                    .padding(.horizontal, Design.Space.bubbleHorizontal)
                    .padding(.vertical, Design.Space.bubbleVertical)
                    .frame(width: Design.Bubble.width)
                    .background(Color.paper)
                snapshot(table, dark: dark, to: dir.appendingPathComponent("table-\(theme.rawValue)-\(suffix).png"))
                let settings = SettingsView(model: picking)
                    .padding(.horizontal, Design.Space.bubbleHorizontal)
                    .padding(.vertical, Design.Space.bubbleVertical)
                    .frame(width: Design.Bubble.width)
                    .background(Color.paper)
                snapshot(settings, dark: dark, to: dir.appendingPathComponent("settings-\(theme.rawValue)-\(suffix).png"))
            }
            picking.setTheme(.paper)

            // The real bubble in the middle of a send: the sent message and the working row must both show.
            let live = CompanionModel(engine: PreviewEngine(sessions: [PreviewEngine.session]), capture: ScreencaptureProvider(),
                                      store: scratch)
            live.startEngine()
            live.selectTarget(PreviewEngine.session.id)
            Task { await live.sendMessage("Which plan should I pick for a team of five?") }
            bubbleSnapshot(live, actions: noop, dark: dark, to: dir.appendingPathComponent("bubble-sending-\(suffix).png"))

            // The setup window: a fresh Mac, one that needs attention, and one where everything is done.
            for variant in SetupVariant.allCases {
                let setup = setupModel(variant)
                RunLoop.current.run(until: Date().addingTimeInterval(settleTime))
                snapshot(SetupContent(model: setup, actions: SetupActions(openURL: { _ in }, copy: { _ in }, start: {})),
                         dark: dark, to: dir.appendingPathComponent("setup-\(variant.rawValue)-\(suffix).png"))
            }
        }
        renderReachability(to: dir)
        renderNewSessionAndHidden(to: dir)
        renderChats(to: dir)
        renderKeptCaptures(to: dir)
        renderModels(to: dir)
        renderStop(to: dir)
        // Terminal is always dark, whatever the system.
        let theme = Design.theme
        Design.theme = .terminal
        let setup = setupModel(.done)
        RunLoop.current.run(until: Date().addingTimeInterval(settleTime))
        snapshot(SetupContent(model: setup, actions: SetupActions(openURL: { _ in }, copy: { _ in }, start: {})),
                 dark: true, to: dir.appendingPathComponent("setup-done-terminal.png"))
        Design.theme = theme
    }

    // MARK: Sessions that cannot be reached, and the guide

    /// What Claude Code said, as the Details of a refused send show it.
    nonisolated static let refusalDetail = "resume exited 1: Workspace not trusted. The home directory is trusted one session at a time."
    /// What `claude --bg` printed, as the new-session form's Details show it.
    nonisolated static let startDetail = "claude --bg exited 1\nError: Workspace not trusted. Run claude in this folder once to trust it."

    /// The error cards, the greyed picker rows, the guide (fresh, half done, done) and the empty conversation,
    /// in each theme. Paper is drawn light, Terminal dark, Mono both.
    private static func renderReachability(to dir: URL) {
        let looks: [(Design.Theme, Bool)] = [(.paper, false), (.terminal, true), (.mono, false), (.mono, true)]
        let noop = BubbleActions(showMenu: {}, copyReply: {}, capture: {}, submitNote: {}, cancelNote: {}, close: {},
                                 dropFiles: { _ in })
        let scratch = CaptureStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("sidemoon-preview-\(UUID().uuidString)", isDirectory: true))
        let session = PreviewEngine.session.id

        /// A model on its own settings, so a preview never writes to the app's.
        func model(_ engine: PreviewEngine, theme: Design.Theme, guide: Bool = false,
                   checks: PathChecks = .everythingExists) -> CompanionModel {
            let defaults = UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard
            let m = CompanionModel(engine: engine, capture: ScreencaptureProvider(), store: scratch, defaults: defaults,
                                   pathChecks: checks)
            m.setTheme(theme)
            m.startEngine()
            if !guide { m.dismissGuide() }
            m.openBubble()
            return m
        }
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(settleTime)) }

        for (theme, dark) in looks {
            let look = theme == .mono ? "mono-\(dark ? "dark" : "light")" : theme.rawValue

            // Each refusal as the card shows it after a failed send.
            let cases: [(String, ResumeBlocker, Bool, Bool)] = [
                ("home", .homeFolder, true, true), ("untrusted", .untrustedFolder, false, true),
                ("never-answered", .noTranscript, true, true), ("login", .loginNeeded, false, true),
                ("install", .homeFolder, false, false), ("waiting-in-terminal", .waitingInTerminal, false, true),
            ]
            for (name, blocker, saved, installed) in cases {
                let m = model(PreviewEngine(sessions: [PreviewEngine.session],
                                            failure: .cannotResume(blocker, messageSaved: saved)), theme: theme)
                m.terminalCommandInstalled = installed
                m.selectTarget(session)
                Task { await m.sendMessage("Which plan should I pick for a team of five?") }
                settle()
                bubbleSnapshot(m, actions: noop, dark: dark, to: dir.appendingPathComponent("error-\(name)-\(look).png"))
            }

            // A session whose folder was deleted: greyed in the list, and the card that explains it.
            let goneChecks = PathChecks(folderExists: { $0 != PreviewEngine.goneFolder }, isExecutable: { _ in true })
            let gone = model(PreviewEngine(sessions: PreviewEngine.withUnreachable + [PreviewEngine.folderGone]), theme: theme,
                             checks: goneChecks)
            gone.selectTarget(session)
            gone.openSessionList()
            bubbleSnapshot(gone, actions: noop, dark: dark, to: dir.appendingPathComponent("picker-folder-gone-\(look).png"))
            gone.pickSession(PreviewEngine.folderGone.id)
            bubbleSnapshot(gone, actions: noop, dark: dark, to: dir.appendingPathComponent("error-folder-gone-\(look).png"))

            // A plain-claude terminal session while "Connect every claude" is off: the switch is offered.
            let plain = model(PreviewEngine(sessions: [PreviewEngine.session, PreviewEngine.plainTerminal]), theme: theme)
            plain.connectsEveryClaude = false
            plain.selectTarget(session)
            plain.pickSession(PreviewEngine.plainTerminal.id)
            bubbleSnapshot(plain, actions: noop, dark: dark, to: dir.appendingPathComponent("error-plain-claude-\(look).png"))

            // The picker with the sessions that cannot be reached greyed out.
            let picking = model(PreviewEngine(sessions: PreviewEngine.withUnreachable), theme: theme)
            picking.selectTarget(session)
            picking.openSessionList()
            bubbleSnapshot(picking, actions: noop, dark: dark, to: dir.appendingPathComponent("picker-unreachable-\(look).png"))
            // Choosing one of them explains instead.
            if let blocked = PreviewEngine.withUnreachable.first(where: { $0.blocker == .homeFolder }) {
                picking.pickSession(blocked.id)
                bubbleSnapshot(picking, actions: noop, dark: dark, to: dir.appendingPathComponent("picker-chose-unreachable-\(look).png"))
            }

            // The guide: nothing done, the session picked, everything done.
            let fresh = model(PreviewEngine(sessions: [PreviewEngine.session], delay: 0), theme: theme, guide: true)
            bubbleSnapshot(fresh, actions: noop, dark: dark, to: dir.appendingPathComponent("guide-fresh-\(look).png"))
            fresh.selectTarget(session)
            bubbleSnapshot(fresh, actions: noop, dark: dark, to: dir.appendingPathComponent("guide-half-\(look).png"))
            let capture = scratch.newFileURL()
            try? scratch.prepare()
            try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: capture)
            Task {
                await fresh.send(imageAt: capture, note: nil)
                await fresh.sendMessage("Done, what next?")
            }
            settle()
            bubbleSnapshot(fresh, actions: noop, dark: dark, to: dir.appendingPathComponent("guide-done-\(look).png"))

            // The offer to move into Applications, and the same after a failed move.
            let offer = MoveState()
            snapshot(MoveView(state: offer, move: {}, notNow: {}), dark: dark, to: dir.appendingPathComponent("move-\(look).png"))
            offer.problem = Design.Copy.Move.noWritableFolder
            snapshot(MoveView(state: offer, move: {}, notNow: {}), dark: dark, to: dir.appendingPathComponent("move-failed-\(look).png"))

            // Settings, with the screen recording switch.
            let settings = model(PreviewEngine(sessions: [PreviewEngine.session]), theme: theme)
            snapshot(SettingsView(model: settings)
                .padding(.horizontal, Design.Space.bubbleHorizontal)
                .padding(.vertical, Design.Space.bubbleVertical)
                .frame(width: Design.Bubble.width)
                .background(Color.paper), dark: dark, to: dir.appendingPathComponent("settings-recording-\(look).png"))

            // Three active-window captures waiting in one message, the countdown held still; then a pasted image
            // waiting with the question typed so far.
            let image = scratch.directory.appendingPathComponent("preview-source.png")
            try? scratch.prepare()
            try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)
            let still: Sleeper = { _ in try? await Task.sleep(for: .seconds(Preview.heldStill)) }
            let held = CompanionModel(engine: PreviewEngine(sessions: [PreviewEngine.session]), capture: InjectedImageCapture(source: image),
                                      windowCapture: InjectedImageCapture(source: image), store: scratch,
                                      defaults: UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard,
                                      sleeper: still)
            held.setTheme(theme)
            held.startEngine()
            held.dismissGuide()
            held.selectTarget(session)
            for _ in 0..<3 {
                Task { await held.captureActiveWindowAndSend() }
                settle()
            }
            bubbleSnapshot(held, actions: noop, dark: dark, to: dir.appendingPathComponent("held-captures-\(look).png"))
            held.discardHeldCapture()
            settle()
            held.noteDraft = "What does this error mean?"
            if let pasted = try? held.newCaptureFile() {
                try? FileManager.default.copyItem(at: image, to: pasted)
                Task { await held.pasteImage(at: pasted) }
                settle()
            }
            bubbleSnapshot(held, actions: noop, dark: dark, to: dir.appendingPathComponent("pasted-image-\(look).png"))
            held.discardHeldCapture()

            // A conversation with nothing in it yet.
            var quiet = PreviewEngine.session
            quiet.lastReply = nil
            let empty = model(PreviewEngine(sessions: [quiet]), theme: theme)
            empty.selectTarget(session)
            bubbleSnapshot(empty, actions: noop, dark: dark, to: dir.appendingPathComponent("empty-\(look).png"))
        }
        Design.theme = .paper
    }

    // MARK: New session and hidden sessions

    /// The "+" and a row's actions, the new-session form in each state, Undo after hiding, the list with hidden
    /// sessions shown, and the empty states, in each theme.
    /// The Stop control while a message is on its way and another waits its turn, then the waiting one cancelled.
    private static func renderStop(to dir: URL) {
        let noop = BubbleActions(showMenu: {}, copyReply: {}, capture: {}, submitNote: {}, cancelNote: {}, close: {},
                                 dropFiles: { _ in })
        let scratch = CaptureStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("sidemoon-preview-\(UUID().uuidString)", isDirectory: true))
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(settleTime)) }
        for (theme, dark) in [(Design.Theme.paper, false), (.terminal, true)] {
            let look = theme.rawValue
            let m = CompanionModel(engine: PreviewEngine(sessions: [PreviewEngine.session]), capture: ScreencaptureProvider(),
                                   store: scratch, defaults: UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard,
                                   sleeper: { _ in try? await Task.sleep(for: .seconds(Preview.heldStill)) })
            m.setTheme(theme)
            m.startEngine()
            m.dismissGuide()
            m.openBubble()
            m.selectTarget(PreviewEngine.session.id)
            Task { await m.sendMessage("great, lets release the new version") }
            settle()
            Task { await m.sendMessage("/model opus") }
            settle()
            bubbleSnapshot(m, actions: noop, dark: dark, to: dir.appendingPathComponent("stop-control-\(look).png"))
            Task { await m.interrupt() }
            settle()
            bubbleSnapshot(m, actions: noop, dark: dark, to: dir.appendingPathComponent("stop-cancelled-\(look).png"))
        }
        Design.theme = .paper
    }

    /// The Chat model setting; /model typed in General and its answer; the session list and the header with the model
    /// each session answers with, at the standard size and at the narrowest window at the smallest size.
    private static func renderModels(to dir: URL) {
        let noop = BubbleActions(showMenu: {}, copyReply: {}, capture: {}, submitNote: {}, cancelNote: {}, close: {},
                                 dropFiles: { _ in })
        let scratch = CaptureStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("sidemoon-preview-\(UUID().uuidString)", isDirectory: true))
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(settleTime)) }
        var general = Session(id: Constants.Chat.generalId)
        general.kind = .chat
        general.lastEventAt = Date().addingTimeInterval(-9000)
        let models = ["claude-opus-5-5", "claude-sonnet-5-5-20261001", "claude-haiku-5-5", "claude-fable-5-2", nil, "claude-opus-5-5"]
        let sessions = [general] + PreviewEngine.several.enumerated().map { index, session in
            var s = session
            s.model = models[index % models.count]
            return s
        }
        func model(theme: Design.Theme) -> CompanionModel {
            let m = CompanionModel(engine: PreviewEngine(sessions: sessions, delay: 0), capture: ScreencaptureProvider(), store: scratch,
                                   defaults: UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard)
            m.setTheme(theme)
            m.startEngine()
            m.dismissGuide()
            m.openBubble()
            return m
        }
        for (theme, dark) in [(Design.Theme.paper, false), (.terminal, true)] {
            let look = theme.rawValue
            for narrow in [false, true] {
                let size = narrow ? "narrow" : "standard"
                let m = model(theme: theme)
                if narrow {
                    m.setZoom(Design.Zoom.minimum)
                    m.resizeBubble(to: Design.Bubble.customMinimum)
                }
                m.setChatModel(ChatModel(alias: CompanionConstants.Chat.modelAliases[0]))
                // A project session chosen: its model next to the state; then the list.
                m.selectTarget(PreviewEngine.several[0].id)
                bubbleSnapshot(m, actions: noop, dark: dark, to: dir.appendingPathComponent("model-header-\(size)-\(look).png"))
                m.openSessionList()
                bubbleSnapshot(m, actions: noop, dark: dark, to: dir.appendingPathComponent("model-list-\(size)-\(look).png"))
                m.closeSessionList()
                // General: /model typed, and Sidemoon's answer.
                m.selectTarget(Constants.Chat.generalId)
                Task { await m.sendMessage("/model sonnet") }
                settle()
                bubbleSnapshot(m, actions: noop, dark: dark, to: dir.appendingPathComponent("model-command-\(size)-\(look).png"))
                m.resetBubbleSize()
                m.resetZoom()
            }
            let settings = model(theme: theme)
            settings.setChatModel(ChatModel(alias: CompanionConstants.Chat.modelAliases[1]))
            snapshot(SettingsView(model: settings)
                .padding(.horizontal, Design.Space.bubbleHorizontal)
                .padding(.vertical, Design.Space.bubbleVertical)
                .frame(width: Design.Bubble.width)
                .background(Color.paper), dark: dark, to: dir.appendingPathComponent("model-settings-\(look).png"))
        }
        Design.theme = .paper
    }

    /// A failed message that kept its three screenshots, with Retry; then Retry after the screenshots were gone, with
    /// words (sent alone, with the note) and without (nothing sent).
    private static func renderKeptCaptures(to dir: URL) {
        let noop = BubbleActions(showMenu: {}, copyReply: {}, capture: {}, submitNote: {}, cancelNote: {}, close: {},
                                 dropFiles: { _ in })
        let scratch = CaptureStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("sidemoon-preview-\(UUID().uuidString)", isDirectory: true))
        let image = scratch.root.appendingPathComponent("preview-source.png")
        try? scratch.prepare()
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(settleTime)) }
        /// Runs until the conversation's last message is no longer on its way (a send goes through a few hops).
        func settled(_ m: CompanionModel) {
            let deadline = Date().addingTimeInterval(Preview.sendSettleLimit)
            repeat { settle() } while Date() < deadline && m.thread.contains { $0.delivery == .sending || $0.delivery == .queued }
        }
        for (theme, dark) in [(Design.Theme.paper, false), (.terminal, true)] {
            let look = theme.rawValue
            for withWords in [true, false] {
                let engine = PreviewEngine(sessions: [PreviewEngine.session], delay: 0,
                                           failure: .channel("the channel server did not confirm delivery"))
                let m = CompanionModel(engine: engine, capture: InjectedImageCapture(source: image),
                                       windowCapture: InjectedImageCapture(source: image), store: scratch,
                                       defaults: UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard,
                                       sleeper: { _ in try? await Task.sleep(for: .seconds(Preview.heldStill)) })
                m.setTheme(theme)
                m.startEngine()
                m.dismissGuide()
                m.openBubble()
                m.selectTarget(PreviewEngine.session.id)
                for _ in 0..<3 {
                    Task { await m.captureActiveWindowAndSend() }
                    settle()
                }
                if withWords { m.noteDraft = "Which of these plans is cheaper?" }
                m.submitHeldCapture()
                settled(m)
                if withWords {
                    m.dismissError()
                    bubbleSnapshot(m, actions: noop, dark: dark, to: dir.appendingPathComponent("kept-retry-\(look).png"))
                }
                // The screenshots are gone (a relaunch, say) when Retry is pressed.
                scratch.files().forEach(scratch.remove)
                engine.failure = nil
                if let entry = m.thread.last(where: { $0.role == .you }) {
                    Task { await m.retry(entry.id) }
                    settled(m)
                }
                m.dismissError()
                bubbleSnapshot(m, actions: noop, dark: dark,
                               to: dir.appendingPathComponent("kept-gone-\(withWords ? "words" : "nothing")-\(look).png"))
            }
        }
        Design.theme = .paper
    }

    /// General, chats and the new + form: General chosen with nothing said yet, the list with General first and two
    /// chats, and the form as a chat and with "Work in a folder…" open. In each theme.
    private static func renderChats(to dir: URL) {
        let looks: [(Design.Theme, Bool)] = [(.paper, false), (.terminal, true)]
        let noop = BubbleActions(showMenu: {}, copyReply: {}, capture: {}, submitNote: {}, cancelNote: {}, close: {},
                                 dropFiles: { _ in })
        let scratch = CaptureStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("sidemoon-preview-\(UUID().uuidString)", isDirectory: true))
        func chat(_ id: String, _ name: String?, age: TimeInterval, reply: String? = nil) -> Session {
            var s = Session(id: id)
            s.kind = .chat
            s.name = name
            s.lastReply = reply
            s.lastEventAt = Date().addingTimeInterval(-age)
            return s
        }
        let general = chat(Constants.Chat.generalId, nil, age: 9000)
        let chats = [
            general,
            chat("00000000-0000-4000-8000-0000000003c1", "what does this reddit post mean?", age: 40, reply: "It is sarcasm."),
            chat("00000000-0000-4000-8000-0000000003c2", "check this invoice", age: 400, reply: "The total is right."),
        ]
        final class NoChooser: FolderChooser {
            func chooseFolder(startingAt: String?) async -> String? { nil }
        }
        let chooser = NoChooser()
        func model(_ sessions: [Session], theme: Design.Theme) -> CompanionModel {
            let defaults = UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard
            let m = CompanionModel(engine: PreviewEngine(sessions: sessions), capture: ScreencaptureProvider(), store: scratch,
                                   defaults: defaults)
            m.homeFolder = "/Users/me"
            m.folderChooser = chooser
            m.setTheme(theme)
            m.startEngine()
            m.dismissGuide()
            m.openBubble()
            return m
        }
        for (theme, dark) in looks {
            let look = theme.rawValue
            // First launch: nothing chosen, so General, with nothing said yet.
            let fresh = model([general] + PreviewEngine.several, theme: theme)
            bubbleSnapshot(fresh, actions: noop, dark: dark, to: dir.appendingPathComponent("general-empty-\(look).png"))
            // The list: General first, then the chats and sessions by activity.
            let listed = model(chats + PreviewEngine.several, theme: theme)
            listed.openSessionList()
            bubbleSnapshot(listed, actions: noop, dark: dark, to: dir.appendingPathComponent("chats-list-\(look).png"))
            // The + form: a chat, then with Work in a folder… open.
            let form = model(chats + PreviewEngine.several, theme: theme)
            form.openNewSession()
            form.newSessionMessage = "What does this post mean?"
            bubbleSnapshot(form, actions: noop, dark: dark, to: dir.appendingPathComponent("plus-chat-\(look).png"))
            form.setNewSessionInFolder(true)
            bubbleSnapshot(form, actions: noop, dark: dark, to: dir.appendingPathComponent("plus-folder-\(look).png"))
        }
        Design.theme = .paper
    }

    private static func renderNewSessionAndHidden(to dir: URL) {
        let looks: [(Design.Theme, Bool)] = [(.paper, false), (.terminal, true), (.mono, false), (.mono, true)]
        let noop = BubbleActions(showMenu: {}, copyReply: {}, capture: {}, submitNote: {}, cancelNote: {}, close: {},
                                 dropFiles: { _ in })
        let scratch = CaptureStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("sidemoon-preview-\(UUID().uuidString)", isDirectory: true))
        let session = PreviewEngine.session.id
        let hovered = PreviewEngine.several[2].id
        let home = "/Users/me"

        final class NoChooser: FolderChooser {
            func chooseFolder(startingAt: String?) async -> String? { nil }
        }
        let chooser = NoChooser()

        func model(_ engine: PreviewEngine, theme: Design.Theme) -> CompanionModel {
            let defaults = UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard
            let m = CompanionModel(engine: engine, capture: ScreencaptureProvider(), store: scratch, defaults: defaults)
            m.homeFolder = home
            m.folderChooser = chooser
            m.setTheme(theme)
            m.startEngine()
            m.dismissGuide()
            m.openBubble()
            return m
        }
        func settle() { RunLoop.current.run(until: Date().addingTimeInterval(settleTime)) }
        func picker(_ m: CompanionModel, hoveredRow: String? = nil) -> some View {
            SessionPicker(model: m, hoveredRow: hoveredRow) {}
                .padding(.horizontal, Design.Space.bubbleHorizontal)
                .padding(.vertical, Design.Space.bubbleVertical)
                .frame(width: Design.Bubble.width)
                .background(Color.paper)
        }

        for (theme, dark) in looks {
            let look = theme == .mono ? "mono-\(dark ? "dark" : "light")" : theme.rawValue

            // The list with its "+", and the actions of the row under the pointer.
            let listed = model(PreviewEngine(sessions: PreviewEngine.several), theme: theme)
            listed.selectTarget(session)
            snapshot(picker(listed, hoveredRow: hovered), dark: dark, to: dir.appendingPathComponent("new-picker-hover-\(look).png"))

            // The (i): a background session's details in the list, then an ended one's under the header.
            listed.openSessionList()
            listed.toggleInfo(hovered)
            snapshot(picker(listed, hoveredRow: hovered), dark: dark, to: dir.appendingPathComponent("info-row-\(look).png"))
            listed.closeSessionList()
            listed.selectTarget(PreviewEngine.several[1].id)
            listed.toggleHeaderInfo()
            bubbleSnapshot(listed, actions: noop, dark: dark, to: dir.appendingPathComponent("info-header-\(look).png"))
            listed.selectTarget(session)
            if ProcessInfo.processInfo.environment[infoOnlyVariable] != nil { continue }

            // Just hidden: Undo at the top. Then the list with the hidden ones shown.
            listed.openSessionList()
            listed.hideSession(PreviewEngine.several[3].id)
            listed.hideSession(hovered)
            bubbleSnapshot(listed, actions: noop, dark: dark, to: dir.appendingPathComponent("hidden-undo-\(look).png"))
            listed.showHidden = true
            bubbleSnapshot(listed, actions: noop, dark: dark, to: dir.appendingPathComponent("hidden-shown-\(look).png"))

            // No sessions at all: the guide, the companion and the list offer starting one.
            let guided = CompanionModel(engine: PreviewEngine(sessions: []), capture: ScreencaptureProvider(), store: scratch,
                                        defaults: UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard)
            guided.setTheme(theme)
            guided.startEngine()
            guided.openBubble()
            bubbleSnapshot(guided, actions: noop, dark: dark, to: dir.appendingPathComponent("new-none-guide-\(look).png"))
            let none = model(PreviewEngine(sessions: []), theme: theme)
            bubbleSnapshot(none, actions: noop, dark: dark, to: dir.appendingPathComponent("new-none-\(look).png"))
            none.openSessionList()
            bubbleSnapshot(none, actions: noop, dark: dark, to: dir.appendingPathComponent("new-none-list-\(look).png"))

            // The form: empty (nothing to offer yet), then filled with the recent folders.
            none.openNewSession()
            bubbleSnapshot(none, actions: noop, dark: dark, to: dir.appendingPathComponent("new-form-empty-\(look).png"))
            let filled = model(PreviewEngine(sessions: PreviewEngine.several, delay: PreviewEngine.answerDelay), theme: theme)
            filled.openNewSession()
            filled.newSessionMessage = "Find out why the sign-up test fails and fix it"
            bubbleSnapshot(filled, actions: noop, dark: dark, to: dir.appendingPathComponent("new-form-filled-\(look).png"))
            // The home folder: a caution, or not allowed where this Mac refuses it.
            filled.chooseNewSessionFolder(home)
            bubbleSnapshot(filled, actions: noop, dark: dark, to: dir.appendingPathComponent("new-form-home-\(look).png"))
            let refusing = PreviewEngine(sessions: PreviewEngine.several)
            refusing.homeRefused = true
            let refused = model(refusing, theme: theme)
            refused.openNewSession()
            refused.chooseNewSessionFolder(home)
            refused.newSessionMessage = "Tidy my downloads"
            bubbleSnapshot(refused, actions: noop, dark: dark, to: dir.appendingPathComponent("new-form-home-refused-\(look).png"))
            // Starting.
            filled.chooseNewSessionFolder(PreviewEngine.several[1].cwd ?? home)
            Task { await filled.startNewSession() }
            settle()
            bubbleSnapshot(filled, actions: noop, dark: dark, to: dir.appendingPathComponent("new-form-starting-\(look).png"))

            // Each way it can fail, with Details open on the first.
            let failures: [(String, NewSessionError)] = [
                ("untrusted", .refused(.untrustedFolder)), ("login", .refused(.loginNeeded)), ("home", .homeFolderRefused),
                ("not-found", .claudeNotFound), ("folder-missing", .folderMissing("/Users/me/Projects/old")),
                ("timed-out", .timedOut), ("not-confirmed", .notConfirmed), ("failed", .failed(status: 1)),
            ]
            for (name, failure) in failures {
                let engine = PreviewEngine(sessions: PreviewEngine.several)
                engine.startFailure = failure
                let m = model(engine, theme: theme)
                m.openNewSession()
                m.newSessionMessage = "Find out why the sign-up test fails and fix it"
                Task { await m.startNewSession() }
                settle()
                bubbleSnapshot(m, actions: noop, dark: dark, to: dir.appendingPathComponent("new-error-\(name)-\(look).png"))
            }
        }
        Design.theme = .paper
    }

    // MARK: Setup

    nonisolated static let helper = "/Applications/Sidemoon.app/Contents/Helpers/sidemoon"

    /// `diskImage`: opened straight from the disk image, so the steps that change things point to the move.
    /// `shellOff` and `shellOn`: everything done, with "Connect every claude" off and on (in a scratch home folder).
    enum SetupVariant: String, CaseIterable { case fresh, attention, done, diskImage, shellOff, shellOn }

    /// A scratch home folder with a .zshrc and fish's folder, as on a Mac that has both shells.
    static func scratchHome() -> String {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("sidemoon-preview-home-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: home + "/.config/fish", withIntermediateDirectories: true)
        try? "export PATH=\"$HOME/.local/bin:$PATH\"\n".write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)
        return home
    }

    private static func setupModel(_ variant: SetupVariant) -> SetupModel {
        let paths = SetupPaths(home: "/Users/me", channelConfig: "/Users/me/Library/Application Support/Sidemoon/channel-mcp.json",
                               launcher: "/Users/me/.local/bin/sidemoon-claude")
        let launcher = Data(LauncherScript.content(configPath: paths.channelConfig, helper: helper, home: paths.home).utf8)
        let files: [String: Data]
        let hooks: PreviewHooks.Mode
        switch variant {
        case .fresh:
            files = [:]
            hooks = .none
        case .attention:
            files = [paths.launcher: Data("#!/bin/sh\nexec something-else\n".utf8)]
            hooks = .otherCopy
        case .done, .shellOff, .shellOn:
            files = [paths.launcher: launcher, paths.channelConfig: Data(ChannelServer.mcpConfig(executablePath: helper).utf8)]
            hooks = .ours
        case .diskImage:
            files = [:]
            hooks = .none
        }
        // The switch writes real files, so it gets a scratch home; the paths shown are still "~/…".
        var shell: ShellIntegration?
        if variant == .shellOff || variant == .shellOn {
            let scratch = scratchHome()
            shell = ShellIntegration(home: scratch, loginShell: "/bin/zsh", launcher: scratch + "/.local/bin/sidemoon-claude",
                                     fileSystem: SystemShellFileSystem())
        }
        let shown = shell.map { SetupPaths(home: $0.home, channelConfig: $0.home + "/Library/Application Support/Sidemoon/channel-mcp.json",
                                          launcher: $0.launcher) } ?? paths
        let shownFiles = shell == nil ? files : [
            shown.launcher: Data(LauncherScript.content(configPath: shown.channelConfig, helper: helper, home: shown.home).utf8),
            shown.channelConfig: Data(ChannelServer.mcpConfig(executablePath: helper).utf8),
        ]
        let model = SetupModel(helper: .found(helper), paths: shown, finder: PreviewClaudeFinder(usual: variant != .attention),
                               hooks: PreviewHooks(mode: hooks), files: PreviewFiles(contents: shownFiles),
                               permission: PreviewPermission(granted: variant != .fresh && variant != .attention && variant != .diskImage),
                               relauncher: PreviewRelauncher(),
                               defaults: UserDefaults(suiteName: "sidemoon-preview-\(UUID().uuidString)") ?? .standard,
                               location: variant == .diskImage ? .diskImage("/Volumes/Sidemoon/Sidemoon.app") : .applications,
                               shell: shell)
        if variant == .shellOn { model.setConnectsEveryClaude(true) }
        if variant == .attention { model.requestCapture() }
        Task { await model.refresh() }
        return model
    }

    /// Renders the bubble the way the panel hosts it: fixed width, height following what the content reports.
    private static func bubbleSnapshot(_ model: CompanionModel, actions: BubbleActions, dark: Bool, to url: URL) {
        let wanted = HeightBox()
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: BubbleView(model: model, actions: actions) { wanted.height = $0 })
        host.sizingOptions = []
        host.appearance = appearance
        host.frame = CGRect(x: 0, y: 0, width: Design.Bubble.width, height: Design.Bubble.minHeight)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        RunLoop.current.run(until: Date().addingTimeInterval(settleTime))
        let height = max(Design.Bubble.minHeight, min(wanted.height.rounded(.up), Design.Bubble.maxHeight))
        window.setContentSize(CGSize(width: Design.Bubble.width, height: height))
        host.frame = CGRect(x: 0, y: 0, width: Design.Bubble.width, height: height)
        RunLoop.current.run(until: Date().addingTimeInterval(settleTime))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    private final class HeightBox { var height: CGFloat = 0 }

    private static func snapshot<V: View>(_ view: V, dark: Bool, to url: URL) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(settleTime))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}
