import AppKit
import Carbon

/// Wires the pieces together:
///   Right ⌥ twice → listen (pill shows live transcript)
///   Right ⌥ once while listening → stop, send transcript to the current
///     assistant (added in Preferences; there's no built-in one)
///   Esc while listening → cancel
/// Spoken Responses (menu bar, remembered across launches):
///   Off → you still dictate, but chat.db isn't touched and nothing is spoken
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
    /// How Hark reaches the current assistant (Messages or an API); replaced
    /// when you switch. Nil while there are no assistants.
    private var connection: (any AssistantConnection)?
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
    /// The current (or last) batch, oldest first; `playedCount` of them have been read.
    private var batch: [String] = []
    private var playedCount = 0
    /// Still accepting replies (less than `batchWindow` since the last one).
    private var batchOpen = false
    private var batchTask: Task<Void, Never>?
    /// The batch is being read right now; new replies are read straight after.
    private var playingBatch = false
    private var unplayedCount: Int { batch.count - playedCount }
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
        panel = PanelController(state: state) { [weak self] in self?.playReplies() }
        state.assistantName = assistants.current?.name ?? ""
        connection = makeConnection(for: assistants.current)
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
        if newMode != .off, !voiceModeOn, !startListening() { newMode = .off }
        if newMode == .off, voiceModeOn {
            connection?.stopListening()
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

    /// Start hearing back from the current assistant. False (with an error
    /// shown) if that's not possible, e.g. Messages can't be read. With no
    /// assistant yet there's nothing to hear; it starts once you add one.
    private func startListening() -> Bool {
        speaker.warmUp() // load Kokoro now so the first reply isn't delayed
        do {
            try connection?.startListening()
            return true
        } catch {
            showError(error.localizedDescription)
            return false
        }
    }

    private func makeConnection(for assistant: Assistant?) -> (any AssistantConnection)? {
        guard let connection = assistant?.makeConnection() else { return nil }
        connection.onEvent = { [weak self] event in self?.handle(event) }
        return connection
    }

    private func handle(_ event: AssistantEvent) {
        switch event {
        case .reply(let text): assistantReplied(text)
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
        connection?.close()
        connection = makeConnection(for: assistant)
        if voiceModeOn, !startListening() { setMode(.off) }
        state.assistantName = assistant?.name ?? ""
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

    private func assistantReplied(_ text: String) {
        guard voiceModeOn else {
            // iMessage replies are in Messages anyway; an API reply only exists here.
            if connection?.repliesAreKeptElsewhere == false, state.phase != .listening {
                showError("\(state.assistantName) replied. Turn on Spoken Responses to hear replies.")
            }
            return
        }
        if mode == .tapToPlay {
            addToBatch(text)
            return
        }
        if state.phase == .listening {
            heldReplies.append(text)
        } else {
            if state.phase != .speaking { SoundCues.play(.reply) } // once per reply, not per bubble
            speaker.speak(text)
        }
    }

    private func speakHeldReplies() {
        let replies = heldReplies
        heldReplies.removeAll()
        guard !replies.isEmpty else { return }
        SoundCues.play(.reply)
        replies.forEach(speaker.speak)
    }

    // MARK: - Tap to Play

    /// A reply arrived in Tap to Play mode. Replies within 2 minutes of the
    /// previous one join its batch; a later one starts a new batch.
    private func addToBatch(_ text: String) {
        if !batchOpen {
            batch = []
            playedCount = 0
        }
        batch.append(text)
        batchOpen = true
        batchTask?.cancel()
        batchTask = Task {
            try? await Task.sleep(for: Self.batchWindow)
            guard !Task.isCancelled else { return }
            closeBatch()
        }
        Log.listener.info("Reply \(self.batch.count, privacy: .public) in this batch, \(self.unplayedCount, privacy: .public) unplayed")

        if playingBatch {
            // You're already listening to this batch, so read it right after.
            playedCount = batch.count
            speaker.speak(text)
            return
        }
        // No sound while dictating (the mic would hear it); the button shows after.
        guard state.phase != .listening, state.phase != .sending else { return }
        if unplayedCount == 1 { SoundCues.play(.reply) } // once per batch, not per bubble
        switch state.phase {
        case .idle, .sent, .waiting, .ready: showReady()
        default: break // speaking something else or showing an error; returnToIdle() shows it after
        }
    }

    private func showReady() {
        guard unplayedCount > 0 else { return }
        hideTask?.cancel()
        stopWaiting()
        state.readyCount = unplayedCount
        state.phase = .ready
        panel.show()
    }

    /// 2 minutes without a new reply: the batch is complete. An unplayed batch
    /// stays playable from the menu bar (Play Replies).
    private func closeBatch() {
        batchOpen = false
        guard state.phase == .ready else { return }
        Log.listener.info("Batch closed with \(self.unplayedCount, privacy: .public) unplayed; hiding the play button")
        panel.hide()
        state.phase = .idle
    }

    private func clearBatch() {
        batchTask?.cancel()
        batch = []
        playedCount = 0
        batchOpen = false
        playingBatch = false
    }

    /// The play button, Right ⌥, or menu bar → Play Replies: read the unplayed
    /// replies oldest first. With none unplayed, replay the last batch.
    @objc private func playReplies() {
        let replies = unplayedCount > 0 ? Array(batch[playedCount...]) : batch
        guard !replies.isEmpty else { return }
        Log.listener.info("Playing \(replies.count, privacy: .public) replies")
        speaker.stop()
        stopWaiting()
        playedCount = batch.count
        playingBatch = true
        state.caption = ""
        state.phase = .speaking // speaker icon until the first sentence starts
        if captionsEnabled { panel.show() } else { panel.hide() }
        scheduleHide(after: .seconds(20)) // fallback if speech never starts
        replies.forEach(speaker.speak)
    }

    private func updatePlayRepliesItem() {
        playRepliesMenuItem.isHidden = mode != .tapToPlay
        if unplayedCount > 0 {
            playRepliesMenuItem.title = unplayedCount == 1 ? "Play Reply" : "Play \(unplayedCount) Replies"
        } else {
            playRepliesMenuItem.title = batch.count == 1 ? "Replay Last Reply" : "Replay Last Replies"
        }
        playRepliesMenuItem.isEnabled = !batch.isEmpty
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
        playingBatch = false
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
        case .ready: if isDouble { start() } else { playReplies() }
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
        connection?.cancelReply()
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
            guard let connection else {
                showError("Add an assistant in Preferences first.")
                return
            }
            let request = await attachScreen(to: text)
            do {
                let receipt = try await connection.send(request)
                state.sentWithScreen = receipt.includedScreenshot
                history.add(text, assistantName: state.assistantName, withScreen: receipt.includedScreenshot)
                SoundCues.play(.sent)
                state.phase = .sent
                if voiceModeOn {
                    // "Sent" flashes, then the waiting stages run until the reply speaks.
                    hideTask?.cancel()
                    try? await Task.sleep(for: .seconds(0.9))
                    guard state.phase == .sent else { return }
                    if mode == .tapToPlay, batchOpen, unplayedCount > 0 {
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
        playingBatch = false
        if mode == .tapToPlay, batchOpen, unplayedCount > 0 {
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
