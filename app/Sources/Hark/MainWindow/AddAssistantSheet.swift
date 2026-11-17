import SwiftUI

/// The "Add Assistant" modal, opened from the button under your assistants.
struct AddAssistantSheet: View {
    @ObservedObject var store: AssistantStore
    @ObservedObject var form: AddAssistantForm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Assistant").font(.title2.weight(.semibold))
                Text("Hark can reach an assistant you text in Messages, or one with an API.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)

            Form {
                Section {
                    Picker("Type", selection: $form.kind) {
                        ForEach(AddAssistantForm.Kind.all, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("Name", text: $form.name, prompt: Text(namePrompt))
                    switch form.kind {
                    case .iMessage:
                        TextField("iMessage", text: $form.handle, prompt: Text("+1 650 555 0123 or name@example.com"))
                    case .api:
                        SecureField("API key", text: $form.apiKey, prompt: Text("Paste your key"))
                        TextField("Model", text: $form.model)
                    }
                    LabeledContent("Color") {
                        ColorPopupPicker(selection: $form.colorIndex, isOpen: $form.colorPickerOpen)
                    }
                } footer: {
                    footer
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .onSubmit { if form.canSubmit { form.submit(to: store) } }

            HStack {
                Spacer()
                Button("Cancel") { form.isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Add Assistant") { form.submit(to: store) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.canSubmit)
            }
            .controlSize(.large)
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var namePrompt: String {
        switch form.kind {
        case .iMessage: "e.g. My Assistant"
        case .api(let provider): "e.g. \(provider.displayName)"
        }
    }

    @ViewBuilder private var footer: some View {
        if let error = form.error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } else {
            switch form.kind {
            case .iMessage:
                Text("Use the phone number or email the assistant texts you from.")
            case .api(let provider):
                HStack(spacing: 4) {
                    Text("Your key is kept in the Keychain.")
                    Link("Get a \(provider.displayName) API key", destination: provider.keyPage)
                }
            }
        }
    }
}
