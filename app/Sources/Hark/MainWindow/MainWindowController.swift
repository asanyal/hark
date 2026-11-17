import AppKit
import Combine
import SwiftUI

/// The pages in the Hark window's sidebar.
enum HarkPage: String, CaseIterable, Identifiable {
    case dictation
    case preferences
    case shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictation: "Dictation"
        case .preferences: "Preferences"
        case .shortcuts: "Shortcuts"
        }
    }

    var symbol: String {
        switch self {
        case .dictation: "waveform"
        case .preferences: "gearshape"
        case .shortcuts: "option"
        }
    }
}

/// Which page is showing. (An ObservableObject rather than @State, matching
/// the rest of Hark's SwiftUI, which is built without Xcode.)
@MainActor
final class MainWindowModel: ObservableObject {
    @Published var page: HarkPage? = .dictation
}

/// The Hark window (menu bar → Open Hark, or Preferences). It sits alongside
/// the menu-bar menu rather than replacing it. While it's open Hark shows in
/// the Dock and the app switcher; closing it returns Hark to the menu bar only.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let model = MainWindowModel()
    private let form = AddAssistantForm()
    private let store: AssistantStore
    private let preferences: PreferencesModel
    private unowned let actions: PreferencesActions
    private var window: NSWindow?
    private var titleWatch: AnyCancellable?

    private let history: DictationHistory
    private lazy var compare = CompareWindowController(history: history, store: store)

    init(store: AssistantStore, preferences: PreferencesModel, history: DictationHistory, actions: PreferencesActions) {
        self.store = store
        self.history = history
        self.preferences = preferences
        self.actions = actions
    }

    var isVisible: Bool { window?.isVisible ?? false }

    /// Shows the window, on `page` if given (otherwise where it was).
    func show(_ page: HarkPage? = nil) {
        if let page { model.page = page }
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular) // Dock icon while the window is open
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens Preferences with the "Add Assistant" sheet up.
    func showAddAssistant() {
        show(.preferences)
        form.present(suggestedColor: store.suggestedColor())
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // back to menu bar only
    }

    private func makeWindow() -> NSWindow {
        let root = MainView(model: model, store: store, preferences: preferences, history: history, form: form,
                            openCompare: { [weak self] in self?.compare.show($0) }, actions: actions)
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = [] // the window decides its size; the user can resize it
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "Hark"
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "HarkMainWindow")
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 920, height: 640))
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.center()
        window.setFrameAutosaveName("HarkMainWindow") // remembers where you left it
        // The title bar names the page you're on.
        titleWatch = model.$page.sink { [weak window] page in window?.title = (page ?? .dictation).title }
        return window
    }
}

/// Sidebar on the left, the chosen page on the right.
struct MainView: View {
    @ObservedObject var model: MainWindowModel
    let store: AssistantStore
    let preferences: PreferencesModel
    let history: DictationHistory
    let form: AddAssistantForm
    let openCompare: (UUID) -> Void
    let actions: PreferencesActions

    var body: some View {
        NavigationSplitView {
            List(selection: pageSelection) {
                ForEach(HarkPage.allCases) { page in
                    Label {
                        Text(page.title)
                    } icon: {
                        // Every icon is fitted into the same square, so none looks taller or wider.
                        Image(systemName: page.symbol)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 15, height: 15)
                    }
                    .tag(page)
                }
            }
            .safeAreaInset(edge: .top) { wordmark }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            Group {
                switch model.page ?? .dictation {
                case .dictation: DictationPage(history: history, store: store, openCompare: openCompare)
                case .preferences: PreferencesPage(store: store, preferences: preferences, form: form, actions: actions)
                case .shortcuts: ShortcutsPage()
                }
            }
        }
        .tint(.harkOrange)
    }

    /// The sidebar's selection. SwiftUI's List can write it back while it's
    /// still drawing (e.g. when the window becomes active), which SwiftUI
    /// warns about; so writes wait until it's done, and only real changes count.
    private var pageSelection: Binding<HarkPage?> {
        Binding(
            get: { model.page },
            set: { newPage in
                guard newPage != model.page else { return }
                DispatchQueue.main.async { model.page = newPage }
            }
        )
    }

    private var wordmark: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 28, height: 28)
            Text("Hark").font(.title2.weight(.semibold))
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }
}

extension Color {
    /// Hark's brand orange (the same as the pointer ring in screenshots).
    static let harkOrange = Color(red: 1, green: 0.318, blue: 0.129)
}
