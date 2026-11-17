import AppKit
import Carbon

/// Wires the pieces together:
///   Right ⌥ twice → listen (pill shows live transcript)
///   Right ⌥ once while listening → stop, send transcript to the current
///     assistant (added in Preferences; there's no built-in one)
///   Esc while listening → cancel
/// Spoken Responses (menu bar, remembered across launches):
///   Off → you still dictate and nothing is spoken; replies from whoever you
///     asked in the last 15 min are quietly saved to the Dictation page
///   Automatic → each reply is read out as it arrives
///   Tap to Play → replies wait behind a play button; replies within 2 min of
///     each other are batched, and play (click, or Right ⌥ once) reads them in order
/// When not Off:
///   After sending → "Sent", then waiting stages (with the assistant's reaction
///     shown as "<name> acknowledged"), closing after 60 s
///   While speaking → pill shows the current sentence (Show Captions)
///   Right ⌥ once while speaking → stop speaking
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    static let shortcutLabel = "Right ⌥ twice"

    private let state = AppState()
    private let transcriber = Transcriber()
    private let rightOption = RightOptionMonitor()
    private let assistants = AssistantStore()
    /// How Hark reaches each assistant (Messages or an API), made when first
    /// needed. Replies come back tagged with the assistant they're from.
    private var connections: [UUID: any AssistantConnection] = [:]
    /// The connections hearing back right now (see `updateListening`).
    private var listeningIDs: Set<UUID> = []
    /// Assistants you've sent to lately, and when: they're listened to for a
    /// while, so their replies arrive even if they aren't the default.
    private var recentRecipients: [UUID: Date] = [:]
    private static let recipientListenTime: TimeInterval = 15 * 60
    /// Who the last request went to. More than one: replies wait in the stack.
    private var lastRecipients: [UUID] = []
    /// Each assistant's latest request in Dictation history: its replies are
    /// saved under it.
    private var pendingEntries: [UUID: UUID] = [:]
    /// Settings shared by the menu bar and the Hark window.
    private let preferences = PreferencesModel()
    /// What you've said, for the Dictation page.
    private let history = DictationHistory()
    private lazy var mainWindow = MainWindowController(store: assistants, preferences: preferences, history: history, actions: self)
    private var talkMenuItem: NSMenuItem!
    private var voiceMenu: NSMenu!
    private var assistantMenu: NSMenu!
    private let speaker = Speaker()
    private var panel: PanelController!
    private var statusItem: NSStatusItem!
    private var spokenResponsesMenu: NSMenu!
    private var playRepliesMenuItem: NSMenuItem!
    private var captionsMenuItem: NSMenuItem!
    private var soundsMenuItem: NSMenuItem!
    private var mode: SpokenResponses = .off
    /// Any mode but Off listens for replies (for iMessage: watches chat.db).
    private var voiceModeOn: Bool { mode != .off }

    // Tap to Play
    /// Replies within this long of the previous one join the same batch.
    private static let batchWindow: Duration = .seconds(120)
    /// The current (or last) batch: one stack per assistant that replied, in
    /// the order they first replied. Each is a row with its own ▶︎ in the pill.
    private var stacks: [ReplyStack] = []
    /// Still accepting replies (less than `batchWindow` since the last one).
    private var batchOpen = false
    private var batchTask: Task<Void, Never>?
    /// The stack being read right now; its new replies are read straight after.
    private var playingStack: UUID?
    private var unplayedStacks: [ReplyStack] { stacks.filter { $0.unplayed > 0 } }
    private var unplayedCount: Int { stacks.reduce(0) { $0 + $1.unplayed } }
    /// Drives the waiting stages' timed steps (and the closing line).
    private var waitTask: Task<Void, Never>?
    private var acknowledgementTask: Task<Void, Never>?
    private static let captionsDefaultsKey = "showCaptions"
    private var captionsEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.captionsDefaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.captionsDefaultsKey) }
    }
    /// Replies that arrive while you're dictating wait, so the mic doesn't hear them.
    private var heldReplies: [String] = []
    private var hideTask: Task<Void, Never>?
    private var escapeHotKey: UInt32?
    private var permissionsGranted = false
    /// "Look at this": what was on screen when you started talking. Sent only
    /// if what you said turns out to be about it (ScreenIntent).
    private var lookTask: Task<ScreenContext?, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = PanelController(state: state) { [weak self] in self?.playStack($0) }
        state.assistantName = assistants.current?.name ?? ""
        state.assistantColorIndex = assistants.current?.colorIndex
        state.onTogglePicker = { [weak self] in self?.state.pickerOpen.toggle() }
        state.onToggleRecipient = { [weak self] in self?.toggleRecipient($0) }
        assistants.onCurrentChange = { [weak self] in self?.switchAssistant(to: $0) }
        installEditMenu()
        transcriber.onUpdate = { [weak self] in self?.state.transcript = $0 }
        transcriber.onLevel = { [weak self] in self?.state.level = $0 }
        transcriber.onError = { [weak self] error in
            guard let self, state.phase == .listening else { return }
            showError(error.localizedDescription)
        }
        rightOption.onTap = { [weak self] isDouble in self?.handleRightOptionTap(isDouble: isDouble) }
        speaker.onSentenceStart = { [weak self] in self?.speakingSentence($0) }
        speaker.onFinished = { [weak self] in self?.speakingFinished() }
        setUpStatusItem()
        startShortcutMonitor()
        preferences.voice = speaker.choice.storage
        preferences.showCaptions = captionsEnabled
        preferences.soundHaptics = SoundCues.enabled
        setMode(SpokenResponses.saved)
        ScreenIntent.prewarm()
        IMessageConnection.cleanUp()
        if assistants.current == nil {
            mainWindow.show(.preferences) // first launch: nothing to talk to until you add an assistant
        } else if let i = CommandLine.arguments.firstIndex(of: "--open") {
            // open build/Hark.app --args --open [dictation|preferences|add]
            let arg = CommandLine.arguments.dropFirst(i + 1).first
            if arg == "add" {
                mainWindow.showAddAssistant()
            } else {
                mainWindow.show(arg.flatMap(HarkPage.init(rawValue:)))
            }
        }
    }

    // MARK: - Spoken Responses

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = SpokenResponses(rawValue: raw) else { return }
        setMode(mode)
    }

    private func setMode(_ newMode: SpokenResponses) {
        var newMode = newMode
        if newMode != .off, !voiceModeOn, !startListening(for: newMode) { newMode = .off }
        if newMode == .off, voiceModeOn {
            try? updateListening(on: false) // keep collecting replies to recent requests
            speaker.stop()
            heldReplies.removeAll()
        }
        if newMode != .tapToPlay { clearBatch() }
        if newMode != .automatic { heldReplies.removeAll() } // only Automatic reads them after dictation
        mode = newMode
        if newMode == .off, [.speaking, .waiting, .ready].contains(state.phase) {
            dismissPill()
        } else if newMode != .tapToPlay, state.phase == .ready {
            dismissPill() // its batch was just cleared
        }

        SpokenResponses.saved = newMode
        preferences.spokenResponses = newMode
        for item in spokenResponsesMenu.items {
            item.state = item.representedObject as? String == newMode.rawValue ? .on : .off
        }
        statusItem.button?.image = MenuBarIcon.image(spokenResponses: voiceModeOn)
        Log.listener.info("Spoken Responses: \(newMode.title, privacy: .public)")
    }

    /// Start hearing back from the default assistant (and anyone you've sent
    /// to lately). False, with an error shown, if that's not possible, e.g.
    /// Messages can't be read. With no assistants there's nothing to hear.
    private func startListening(for newMode: SpokenResponses) -> Bool {
        speaker.warmUp() // load Kokoro now so the first reply isn't delayed
        do {
            try updateListening(on: newMode != .off)
            return true
        } catch {
            showError(error.localizedDescription)
            return false
        }
    }

    /// The connection for an assistant, made the first time it's needed.
    private func connection(for assistant: Assistant) -> any AssistantConnection {
        if let existing = connections[assistant.id] { return existing }
        let connection = assistant.makeConnection()
        let id = assistant.id
        connection.onEvent = { [weak self] event in self?.handle(event, from: id) }
        connections[id] = connection
        return connection
    }

    /// Listens to anyone sent to in the last 15 minutes (always, so their
    /// replies reach the Dictation page), plus the default assistant while
    /// Spoken Responses is on. Stops listening to the rest; connections of
    /// removed assistants are closed.
    private func updateListening(on: Bool? = nil) throws {
        let on = on ?? voiceModeOn
        let known = Set(assistants.assistants.map(\.id))
        for id in connections.keys where !known.contains(id) {
            connections.removeValue(forKey: id)?.close()
            listeningIDs.remove(id)
        }
        let now = Date()
        recentRecipients = recentRecipients.filter { now.timeIntervalSince($0.value) < Self.recipientListenTime }
        var wanted = Set(recentRecipients.keys).intersection(known)
        if on, let current = assistants.currentID { wanted.insert(current) }

        for id in listeningIDs.subtracting(wanted) {
            connections[id]?.stopListening()
            listeningIDs.remove(id)
        }
        for assistant in assistants.assistants where wanted.contains(assistant.id) && !listeningIDs.contains(assistant.id) {
            try connection(for: assistant).startListening()
            listeningIDs.insert(assistant.id)
        }
    }

    private func handle(_ event: AssistantEvent, from id: UUID) {
        let assistant = assistants.assistants.first { $0.id == id }
        switch event {
        case .reply(let text): assistantReplied(text, from: assistant)
        case .acknowledged(let emoji): assistantReacted(emoji)
        case .failed(let message):
            if state.phase != .listening { showError(message) }
        }
    }

    // MARK: - Waiting on the assistant

    private func startWaiting() {
        state.acknowledgement = nil
        state.waitingVariant = Int.random(in: 0..<100)
        state.waitingSince = Date()
        state.phase = .waiting
        waitTask?.cancel()
        waitTask = Task {
            try? await Task.sleep(for: .seconds(WaitingStage.closeAfter))
            guard !Task.isCancelled, state.phase == .waiting else { return }
            // The one stage that's spoken. It plays as a caption, then the pill
            // closes on its own; the reply is still spoken whenever it arrives.
            Log.listener.info("No reply after \(Int(WaitingStage.closeAfter), privacy: .public)s; closing the waiting pill")
            speaker.speak(WaitingStage.closingLine(name: state.assistantName, tapToPlay: mode == .tapToPlay))
            scheduleHide(after: .seconds(8)) // fallback if speech can't start
        }
    }

    private func stopWaiting() {
        waitTask?.cancel()
        acknowledgementTask?.cancel()
        state.waitingSince = nil
        state.acknowledgement = nil
    }

    private func assistantReacted(_ emoji: String) {
        guard voiceModeOn else { return }
        guard state.phase == .waiting || state.phase == .sent else { return }
        acknowledgementTask?.cancel()
        state.acknowledgement = emoji
        acknowledgementTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            state.acknowledgement = nil
        }
    }

    // MARK: - Assistants

    private var talkTitle: String { assistants.current.map { "Summon \($0.name)" } ?? "Summon Assistant" }

    /// Point everything at the new assistant: its conversation is watched, its
    /// name shows in the pill, and Right ⌥ sends to it. Nil: none left.
    private func switchAssistant(to assistant: Assistant?) {
        speaker.stop()
        heldReplies.removeAll()
        clearBatch() // its replies were from the old assistant
        if state.phase != .listening { dismissPill() }
        do {
            try updateListening()
        } catch {
            showError(error.localizedDescription)
            setMode(.off)
        }
        state.assistantName = assistant?.name ?? ""
        state.assistantColorIndex = assistant?.colorIndex
        talkMenuItem.title = talkTitle
    }

    @objc private func openSettings() {
        mainWindow.show(.preferences)
    }

    @objc private func addAssistant() {
        mainWindow.showAddAssistant()
    }

    @objc private func openHark() {
        mainWindow.show()
    }

    /// Clicking Hark's Dock icon (shown while the window is open) brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return false
    }

    /// Accessory apps have no menu bar, so ⌘C / ⌘V / ⌘A in Settings' text
    /// fields need an Edit menu to route through.
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let close = NSMenu(title: "Window")
        close.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        close.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        // Shown as the "Hark" menu while the Hark window is open.
        let appMenu = NSMenu(title: "Hark")
        let prefs = NSMenuItem(title: "Preferences…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Hark", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Hark", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let main = NSMenu()
        for submenu in [appMenu, edit, close] {
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    private func assistantReplied(_ reply: String, from assistant: Assistant?) {
        let name = assistant?.name ?? "Your assistant"
        if let assistant, let entry = pendingEntries[assistant.id] {
            history.addResponse(reply, from: assistant.name, to: entry) // the Dictation page shows it under the request
        }
        guard voiceModeOn else {
            // iMessage replies are in Messages anyway; an API reply only exists here.
            if let assistant, connections[assistant.id]?.repliesAreKeptElsewhere == false, state.phase != .listening {
                showError("\(name) replied. Read it in Hark → Dictation, or turn on Spoken Responses to hear replies.")
            }
            return
        }
        // Replies to a request sent to several assistants never play by
        // themselves, even in Automatic: they'd talk over each other. Each
        // waits in the stack for you to play it.
        let toMultiRequest = assistant.map { lastRecipients.count > 1 && lastRecipients.contains($0.id) } ?? false
        if mode == .tapToPlay || toMultiRequest {
            addToStack(reply, from: assistant)
            return
        }
        if let assistant { showReplier(assistant) }
        if state.phase == .listening {
            heldReplies.append(reply)
        } else {
            if state.phase != .speaking { SoundCues.play(.reply) } // once per reply, not per bubble
            speaker.speak(reply)
        }
    }

    private func speakHeldReplies() {
        let replies = heldReplies
        heldReplies.removeAll()
        guard !replies.isEmpty else { return }
        SoundCues.play(.reply)
        replies.forEach(speaker.speak)
    }

    // MARK: - Reply stack (Tap to Play, and replies to multiplayer requests)

    /// A reply that waits to be played. Replies within 2 minutes of the
    /// previous one join the current batch; a later one starts a new batch.
    /// Each assistant gets its own row, so one reply never hides another.
    private func addToStack(_ text: String, from assistant: Assistant?) {
        if !batchOpen {
            stacks = []
            playingStack = nil
        }
        let key = assistant?.id ?? Self.unknownAssistant
        if let i = stacks.firstIndex(where: { $0.key == key }) {
            stacks[i].texts.append(text)
        } else {
            stacks.append(ReplyStack(key: key, assistant: assistant, texts: [text]))
        }
        batchOpen = true
        batchTask?.cancel()
        batchTask = Task {
            try? await Task.sleep(for: Self.batchWindow)
            guard !Task.isCancelled else { return }
            closeBatch()
        }
        Log.listener.info("Reply from \(assistant?.name ?? "?", privacy: .public); \(self.unplayedCount, privacy: .public) unplayed in \(self.unplayedStacks.count, privacy: .public) stacks")

        if playingStack == key, let i = stacks.firstIndex(where: { $0.key == key }) {
            // You're already listening to this assistant, so read it right after.
            stacks[i].played = stacks[i].texts.count
            speaker.speak(text)
            return
        }
        // No sound while dictating (the mic would hear it); the rows show after.
        guard state.phase != .listening, state.phase != .sending else { return }
        if unplayedCount == 1 { SoundCues.play(.reply) } // once per batch, not per bubble
        switch state.phase {
        case .idle, .sent, .waiting, .ready: showReady()
        default: break // speaking something else or showing an error; returnToIdle() shows it after
        }
    }

    /// Replies from an assistant that's since been removed share this key.
    private static let unknownAssistant = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    private func showReady() {
        guard unplayedCount > 0 else { return }
        hideTask?.cancel()
        stopWaiting()
        state.readyItems = unplayedStacks.map { stack in
            ReadyItem(id: stack.key,
                      badge: stack.assistant.map(PillBadge.init)
                          ?? PillBadge(id: stack.key, name: "Assistant", colorIndex: nil),
                      count: stack.unplayed)
        }
        state.readyCount = unplayedCount
        state.phase = .ready
        panel.show()
    }

    /// 2 minutes without a new reply: the batch is complete. Unplayed replies
    /// stay playable from the menu bar (Play Replies).
    private func closeBatch() {
        batchOpen = false
        guard state.phase == .ready else { return }
        Log.listener.info("Batch closed with \(self.unplayedCount, privacy: .public) unplayed; hiding the play buttons")
        panel.hide()
        state.phase = .idle
    }

    private func clearBatch() {
        batchTask?.cancel()
        stacks = []
        batchOpen = false
        playingStack = nil
    }

    /// Menu bar → Play Replies: the next assistant's replies.
    @objc private func playReplies() {
        playStack(nil)
    }

    /// A row's ▶︎ (that assistant), or Right ⌥ / the menu (nil: the first
    /// assistant with unplayed replies). With nothing unplayed, the menu
    /// replays the whole last batch, each reply introduced by name.
    private func playStack(_ key: UUID?) {
        let target = key.flatMap { k in stacks.firstIndex { $0.key == k } }
            ?? stacks.firstIndex { $0.unplayed > 0 }
        var replies: [String]
        if let i = target {
            replies = stacks[i].unplayed > 0 ? Array(stacks[i].texts[stacks[i].played...]) : stacks[i].texts
            stacks[i].played = stacks[i].texts.count
            playingStack = stacks[i].key
            state.badges = stacks[i].assistant.map { [PillBadge($0)] } ?? []
            state.assistantName = stacks[i].assistant?.name ?? ""
        } else {
            replies = stacks.flatMap { stack in
                stack.texts.map { stacks.count > 1 ? "\(stack.assistant?.name ?? "Your assistant") says: \($0)" : $0 }
            }
            playingStack = nil
        }
        guard !replies.isEmpty else { return }
        Log.listener.info("Playing \(replies.count, privacy: .public) replies")
        speaker.stop()
        stopWaiting()
        state.caption = ""
        state.phase = .speaking // speaker icon until the first sentence starts
        if captionsEnabled { panel.show() } else { panel.hide() }
        scheduleHide(after: .seconds(20)) // fallback if speech never starts
        replies.forEach(speaker.speak)
    }

    private func updatePlayRepliesItem() {
        playRepliesMenuItem.isHidden = mode != .tapToPlay && stacks.isEmpty
        if unplayedCount > 0 {
            playRepliesMenuItem.title = unplayedCount == 1 ? "Play Reply" : "Play \(unplayedCount) Replies"
        } else {
            playRepliesMenuItem.title = "Replay Last Replies"
        }
        playRepliesMenuItem.isEnabled = !stacks.isEmpty
    }

    // MARK: - Speaking

    private func speakingSentence(_ sentence: String) {
        switch state.phase {
        case .listening, .sending, .error:
            return // don't take over the pill mid-dictation or while it shows an error
        case .idle, .sent, .waiting, .speaking, .ready:
            break
        }
        hideTask?.cancel()
        stopWaiting()
        state.caption = sentence
        state.phase = .speaking
        if captionsEnabled { panel.show() } else { panel.hide() }
    }

    private func speakingFinished() {
        guard state.phase == .speaking else { return }
        // Short grace period: the next sentence may still be generating.
        scheduleHide(after: .milliseconds(600))
    }

    private func stopSpeaking() {
        speaker.stop()
        dismissPill()
    }

    private func dismissPill() {
        hideTask?.cancel()
        stopWaiting()
        playingStack = nil
        panel.hide()
        state.caption = ""
        state.phase = .idle
    }

    // MARK: - Shortcut

    private func handleRightOptionTap(isDouble: Bool) {
        switch state.phase {
        case .listening: finish() // single tap sends
        case .sending: break
        // Single tap stops the assistant's reply / dismisses the waiting pill. A double tap's
        // second tap then lands in .idle and starts listening, so double-tapping
        // still means "interrupt and talk".
        // Double-tapping while the pill offers ▶︎ plays on the first tap; the
        // second stops that again and starts listening.
        case .speaking:
            stopSpeaking()
            if isDouble { start() }
        case .waiting: dismissPill()
        case .ready: if isDouble { start() } else { playStack(nil) }
        case .idle, .sent, .error: if isDouble { start() }
        }
    }

    private func startShortcutMonitor() {
        if rightOption.start() {
            Log.app.info("Launched. Right Option monitor running")
            return
        }
        Log.app.error("Launched, but no Input Monitoring permission; Right Option shortcut is off until granted")
        RightOptionMonitor.requestPermission()
        showError("Allow Hark in System Settings → Privacy & Security → Input Monitoring to use the Right ⌥ shortcut.")

        // Keep retrying so the shortcut starts working as soon as access is granted.
        Task {
            while !rightOption.start() {
                try? await Task.sleep(for: .seconds(2))
            }
            Log.app.info("Input Monitoring granted; Right Option monitor running")
        }
    }

    // MARK: - Flow

    /// Menu bar item: start, or send if already listening.
    @objc func toggle() {
        switch state.phase {
        case .listening: finish()
        case .sending: break
        case .idle, .sent, .waiting, .speaking, .ready, .error: start()
        }
    }

    private func start() {
        guard assistants.current != nil else {
            showError("Add an assistant in Preferences first.")
            mainWindow.show(.preferences)
            return
        }
        speaker.stop() // talking over the assistant cuts it off, and keeps it out of the mic
        connections.values.forEach { $0.cancelReply() }
        // Multiplayer picker: closed, with just the default assistant selected.
        state.roster = assistants.assistants.map(PillBadge.init)
        state.selectedIDs = assistants.currentID.map { [$0] } ?? []
        state.pickerOpen = false
        hideTask?.cancel()
        stopWaiting()
        state.transcript = ""
        state.caption = ""
        state.level = 0
        state.phase = .listening
        state.sentWithScreen = false
        // Grab the screen now, while you're looking at the thing you'll ask about.
        lookTask = Task { await ScreenContext.capture() }
        panel.show()
        SoundCues.play(.listening) // before the mic opens, so it isn't transcribed

        Task {
            if !permissionsGranted {
                if let problem = await Permissions.request() {
                    showError(problem)
                    return
                }
                permissionsGranted = true
            }
            guard state.phase == .listening else { return } // cancelled while prompting
            do {
                try transcriber.start()
                registerEscape()
            } catch {
                showError(error.localizedDescription)
            }
        }
    }

    private func finish() {
        guard state.phase == .listening else { return }
        unregisterEscape()
        state.phase = .sending
        speakHeldReplies()

        Task {
            let text = await transcriber.stop()
            guard !text.isEmpty else {
                showError("Didn't catch anything. Try again.")
                return
            }
            state.transcript = text
            // Let "Sending…" render before the (briefly blocking) AppleScript call.
            try? await Task.sleep(for: .milliseconds(30))
            let recipients = assistants.assistants.filter { state.selectedIDs.contains($0.id) }
            guard !recipients.isEmpty else {
                showError("Add an assistant in Preferences first.")
                return
            }
            state.pickerOpen = false
            state.badges = recipients.map(PillBadge.init)
            state.assistantName = Self.displayName(for: recipients)
            let request = await attachScreen(to: text)
            do {
                let receipt = try await send(request, to: recipients)
                state.sentWithScreen = receipt.includedScreenshot
                let sentTo = recipients.filter { lastRecipients.contains($0.id) }
                let entry = history.add(text, assistantNames: sentTo.map(\.name), withScreen: receipt.includedScreenshot)
                for assistant in sentTo { pendingEntries[assistant.id] = entry }
                SoundCues.play(.sent)
                state.phase = .sent
                if voiceModeOn {
                    // "Sent" flashes, then the waiting stages run until the reply speaks.
                    hideTask?.cancel()
                    try? await Task.sleep(for: .seconds(0.9))
                    guard state.phase == .sent else { return }
                    if batchOpen, unplayedCount > 0 {
                        // Replies came in while you were talking: offer those first.
                        SoundCues.play(.reply)
                        showReady()
                    } else {
                        startWaiting()
                    }
                } else {
                    scheduleHide(after: .seconds(1.5))
                }
            } catch {
                showError(error.localizedDescription)
            }
        }
    }

    /// Sends to each assistant in turn (iMessage sends can't overlap: each
    /// waits for its screenshot to upload). A failure for one doesn't stop the
    /// others; it's only an error if none went through.
    private func send(_ request: AssistantRequest, to recipients: [Assistant]) async throws -> SendReceipt {
        var withScreen = false
        var failures: [(String, Error)] = []
        for assistant in recipients {
            do {
                let receipt = try await connection(for: assistant).send(request)
                withScreen = withScreen || receipt.includedScreenshot
                recentRecipients[assistant.id] = Date()
            } catch {
                Log.send.error("Couldn't send to \(assistant.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                failures.append((assistant.name, error))
            }
        }
        lastRecipients = recipients.map(\.id).filter { id in recentRecipients[id] != nil }
        try? updateListening() // hear back from everyone just asked
        if failures.count == recipients.count, let first = failures.first { throw first.1 }
        if !failures.isEmpty {
            Log.send.error("Sent to \(recipients.count - failures.count, privacy: .public) of \(recipients.count, privacy: .public)")
        }
        return SendReceipt(includedScreenshot: withScreen)
    }

    /// "Instinct", "Instinct and Fo", or "3 assistants", for the waiting lines.
    private static func displayName(for recipients: [Assistant]) -> String {
        switch recipients.count {
        case 1: recipients[0].name
        case 2: "\(recipients[0].name) and \(recipients[1].name)"
        default: "\(recipients.count) assistants"
        }
    }

    /// The pill shows who a reply is from while it's read out.
    private func showReplier(_ assistant: Assistant) {
        state.badges = [PillBadge(assistant)]
        state.assistantName = assistant.name
    }

    /// Multiplayer picker: add or remove an assistant for this request.
    /// At least one stays selected.
    private func toggleRecipient(_ id: UUID) {
        if state.selectedIDs.contains(id) {
            if state.selectedIDs.count > 1 { state.selectedIDs.remove(id) }
        } else {
            state.selectedIDs.insert(id)
        }
    }

    /// If what you said is about the screen, adds what was captured: the
    /// context lines under your words, plus the screenshot.
    private func attachScreen(to text: String) async -> AssistantRequest {
        let look = lookTask
        lookTask = nil
        guard let look, await ScreenIntent.isAboutScreen(text) else {
            look?.cancel()
            return AssistantRequest(text: text)
        }
        if !ScreenContext.canCaptureScreen || !ScreenContext.hasAccessibility {
            ScreenContext.requestPermissions() // takes effect from the next request
        }
        guard let context = await look.value else { return AssistantRequest(text: text) }
        return AssistantRequest(text: text + "\n\n" + context.summary, screenshot: context.screenshotPNG)
    }

    private func cancel() {
        lookTask?.cancel()
        lookTask = nil
        unregisterEscape()
        transcriber.cancel()
        hideTask?.cancel()
        returnToIdle()
        speakHeldReplies()
    }

    private func showError(_ message: String) {
        Log.app.error("Showing error: \(message, privacy: .public)")
        unregisterEscape()
        transcriber.cancel()
        state.phase = .error(message)
        panel.show()
        scheduleHide(after: .seconds(5))
        speakHeldReplies()
    }

    private func scheduleHide(after delay: Duration) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            returnToIdle()
        }
    }

    /// The pill's done with whatever it was showing: hide it, unless Tap to
    /// Play replies are still waiting, in which case the play button comes back.
    private func returnToIdle() {
        playingStack = nil
        if batchOpen, unplayedCount > 0 {
            showReady()
            return
        }
        panel.hide()
        state.phase = .idle
    }

    // Esc is only grabbed system-wide while listening.
    private func registerEscape() {
        guard escapeHotKey == nil else { return }
        escapeHotKey = HotKeyCenter.shared.register(keyCode: kVK_Escape, modifiers: 0) { [weak self] in self?.cancel() }
    }

    private func unregisterEscape() {
        if let id = escapeHotKey { HotKeyCenter.shared.unregister(id) }
        escapeHotKey = nil
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuBarIcon.image(spokenResponses: false)

        let menu = NSMenu()
        talkMenuItem = NSMenuItem(title: talkTitle, action: #selector(toggle), keyEquivalent: "")
        talkMenuItem.target = self
        menu.addItem(talkMenuItem)

        let assistantItem = NSMenuItem(title: "Assistant", action: nil, keyEquivalent: "")
        assistantMenu = NSMenu()
        assistantMenu.delegate = self // rebuilt on open
        assistantItem.submenu = assistantMenu
        menu.addItem(assistantItem)
        let spokenItem = NSMenuItem(title: "Spoken Responses", action: nil, keyEquivalent: "")
        spokenResponsesMenu = NSMenu()
        for mode in SpokenResponses.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            spokenResponsesMenu.addItem(item)
        }
        spokenItem.submenu = spokenResponsesMenu
        menu.addItem(spokenItem)
        playRepliesMenuItem = NSMenuItem(title: "Play Replies", action: #selector(playReplies), keyEquivalent: "")
        playRepliesMenuItem.target = self
        menu.addItem(playRepliesMenuItem)

        let voiceItem = NSMenuItem(title: "Choose Voice", action: nil, keyEquivalent: "")
        voiceMenu = NSMenu()
        voiceMenu.delegate = self // rebuilt on open, so newly downloaded voices appear
        voiceItem.submenu = voiceMenu
        menu.addItem(voiceItem)

        captionsMenuItem = NSMenuItem(title: "Show Captions", action: #selector(toggleCaptions), keyEquivalent: "")
        captionsMenuItem.target = self
        captionsMenuItem.state = captionsEnabled ? .on : .off
        menu.addItem(captionsMenuItem)
        soundsMenuItem = NSMenuItem(title: "Enable Sound Haptics", action: #selector(toggleSounds), keyEquivalent: "")
        soundsMenuItem.target = self
        soundsMenuItem.state = SoundCues.enabled ? .on : .off
        menu.addItem(soundsMenuItem)
        menu.addItem(.separator())
        let openItem = NSMenuItem(title: "Open Hark", action: #selector(openHark), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        let settingsItem = NSMenuItem(title: "Preferences…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(NSMenuItem(title: "Quit Hark", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self // keeps "Play Replies" current
        statusItem.menu = menu
    }

    @objc private func toggleCaptions() {
        setShowCaptions(!captionsEnabled)
    }

    @objc private func toggleSounds() {
        setSoundHaptics(!SoundCues.enabled)
    }
}

// MARK: - Voice menu

extension AppController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusItem.menu {
            updatePlayRepliesItem()
            return
        }
        menu.removeAllItems()
        if menu === assistantMenu {
            buildAssistantMenu(menu)
        } else {
            buildVoiceMenu(menu)
        }
    }

    private func buildAssistantMenu(_ menu: NSMenu) {
        if assistants.assistants.isEmpty {
            let none = NSMenuItem(title: "No Assistants Yet", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for assistant in assistants.assistants {
            let item = NSMenuItem(title: assistant.name, action: #selector(selectAssistant(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = assistant.id
            item.state = assistant.id == assistants.currentID ? .on : .off
            item.toolTip = assistant.detail
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let add = NSMenuItem(title: "Add Assistant…", action: #selector(addAssistant), keyEquivalent: "")
        add.target = self
        menu.addItem(add)
    }

    @objc private func selectAssistant(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        assistants.select(id)
    }

    private func buildVoiceMenu(_ menu: NSMenu) {
        let selected = speaker.choice.storage
        for (index, group) in VoiceCatalog.groups().enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            if let title = group.title { menu.addItem(.sectionHeader(title: title)) }
            for option in group.options {
                menu.addItem(voiceItem(option.title, storage: option.storage, selected: selected))
            }
        }
        menu.addItem(.separator())
        let more = NSMenuItem(title: "Download Better Apple Voices…", action: #selector(openVoiceSettings), keyEquivalent: "")
        more.target = self
        menu.addItem(more)
    }

    private func voiceItem(_ title: String, storage: String?, selected: String?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(selectVoice(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = storage
        item.state = storage == selected ? .on : .off
        return item
    }

    /// Choosing a voice saves it and plays a short sample.
    @objc private func selectVoice(_ sender: NSMenuItem) {
        setVoice(sender.representedObject as? String)
    }

    @objc private func openVoiceSettings() {
        VoiceCatalog.openDownloadSettings()
    }
}

// MARK: - Preferences (from the menu bar or the Hark window)

extension AppController: PreferencesActions {
    func setSpokenResponses(_ mode: SpokenResponses) {
        setMode(mode)
    }

    /// Saves the voice and plays a short sample.
    func setVoice(_ storage: String?) {
        let choice = Speaker.Choice(storage: storage)
        speaker.choice = choice
        preferences.voice = choice.storage
        speaker.preview(choice)
    }

    func previewVoice() {
        speaker.preview(speaker.choice)
    }

    func setShowCaptions(_ on: Bool) {
        captionsEnabled = on
        preferences.showCaptions = on
        captionsMenuItem.state = on ? .on : .off
        if !on, state.phase == .speaking { panel.hide() }
    }

    func setSoundHaptics(_ on: Bool) {
        SoundCues.enabled = on
        preferences.soundHaptics = on
        soundsMenuItem.state = on ? .on : .off
        if on { SoundCues.play(.sent) } // let you hear it's on
    }
}

/// One assistant's replies in the current batch: a row with its own ▶︎.
private struct ReplyStack {
    let key: UUID
    let assistant: Assistant?
    var texts: [String]
    var played = 0
    var unplayed: Int { texts.count - played }
}
