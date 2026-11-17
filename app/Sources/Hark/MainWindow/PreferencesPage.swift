import SwiftUI

/// Everything from the menu bar menu, laid out as a settings page: assistants,
/// spoken responses, voice, captions and sounds, pronunciations.
/// Values come from PreferencesModel; changes go through PreferencesActions,
/// so the menu bar stays in step.
struct PreferencesPage: View {
    @ObservedObject var store: AssistantStore
    @ObservedObject var preferences: PreferencesModel
    @ObservedObject var form: AddAssistantForm
    let actions: PreferencesActions

    var body: some View {
        Form {
            assistants
            spokenResponses
            voice
            captionsAndSounds
            pronunciations
        }
        .formStyle(.grouped)
        .sheet(isPresented: $form.isPresented) {
            AddAssistantSheet(store: store, form: form)
        }
    }

    // MARK: Assistants

    private var assistants: some View {
        Section {
            if store.assistants.isEmpty {
                Text("No assistants yet. Add one below to start talking.")
                    .foregroundStyle(.secondary)
            }
            ForEach(store.assistants) { assistant in
                AssistantRow(assistant: assistant,
                             isCurrent: assistant.id == store.currentID,
                             select: { store.select(assistant.id) },
                             remove: { store.remove(assistant.id) })
            }
            HStack {
                Spacer()
                Button {
                    form.present(suggestedColor: store.suggestedColor())
                } label: {
                    Label("Add Assistant", systemImage: "plus")
                }
                .controlSize(.large)
            }
        } header: {
            Text("Assistants")
        }
    }

    // MARK: Spoken responses

    private var spokenResponses: some View {
        Section {
            Picker("Assistant Response", selection: binding(\.spokenResponses, actions.setSpokenResponses)) {
                ForEach([SpokenResponses.automatic, .tapToPlay, .off], id: \.self) { Text(Self.title(for: $0)).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Spoken Responses")
        } footer: {
            Text(spokenResponsesHelp)
        }
    }

    /// The page's wording; the menu bar keeps its shorter "Off".
    private static func title(for mode: SpokenResponses) -> String {
        mode == .off ? "Voice Off" : mode.title
    }

    private var spokenResponsesHelp: String {
        switch preferences.spokenResponses {
        case .off: "Replies aren't read out. They're saved under each request on the Dictation page (and in Messages, for iMessage assistants)."
        case .automatic: "Each reply is read out as soon as it arrives."
        case .tapToPlay: "Replies wait behind a play button. Tap it, or Right ⌥ once, to hear them in order."
        }
    }

    // MARK: Voice

    private var voice: some View {
        Section("Voice") {
            HStack {
                Picker("Hark Voices", selection: binding(\.voice, actions.setVoice)) {
                    ForEach(VoiceCatalog.groups()) { group in
                        if let title = group.title {
                            Section(title) { options(group) }
                        } else {
                            options(group)
                        }
                    }
                }
                Button {
                    actions.previewVoice()
                } label: {
                    Image(systemName: "play.fill")
                }
                .help("Hear a sample")
            }
            LabeledContent("Apple System Voices") {
                Button("Download in System Settings…") { VoiceCatalog.openDownloadSettings() }
            }
        }
    }

    private func options(_ group: VoiceCatalog.Group) -> some View {
        ForEach(group.options) { Text($0.title).tag($0.storage) }
    }

    // MARK: Captions and sounds

    private var captionsAndSounds: some View {
        Section("Captions and Sounds") {
            Toggle("Show captions while replies are spoken", isOn: binding(\.showCaptions, actions.setShowCaptions))
            Toggle("Sound haptics", isOn: binding(\.soundHaptics, actions.setSoundHaptics))
        }
    }

    // MARK: Pronunciations

    private var pronunciations: some View {
        Section {
            LabeledContent("Pronunciations") {
                Button("Edit Pronunciations…") { SpeechNormalizer.openPronunciationsFile() }
            }
        } footer: {
            Text("Teach Hark how to say words it gets wrong. E.g. ASAP → \u{201C}as soon as possible\u{201D}.")
        }
    }

    /// Reads from the shared preferences; writes go through AppController.
    private func binding<Value>(_ keyPath: KeyPath<PreferencesModel, Value>,
                                _ set: @escaping (Value) -> Void) -> Binding<Value> {
        Binding(get: { preferences[keyPath: keyPath] }, set: set)
    }
}
