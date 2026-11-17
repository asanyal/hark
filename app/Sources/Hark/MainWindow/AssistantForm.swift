import SwiftUI

/// What's typed into "Add an assistant". (An ObservableObject rather than
/// @State, which needs Xcode's SwiftUI macros.)
@MainActor
final class AddAssistantForm: ObservableObject {
    /// The kinds you can add: iMessage, or one of the API services.
    enum Kind: Hashable {
        case iMessage
        case api(APIProvider)

        static var all: [Kind] { [.iMessage] + APIProvider.allCases.map(Kind.api) }

        var title: String {
            switch self {
            case .iMessage: "iMessage"
            case .api(let provider): "\(provider.displayName) (API)"
            }
        }
    }

    @Published var kind: Kind = .iMessage {
        didSet {
            error = nil
            if case .api(let provider) = kind { model = provider.defaultModel }
        }
    }
    @Published var name = ""
    @Published var handle = ""
    @Published var apiKey = ""
    @Published var model = ""
    @Published var error: String?
    /// The "Add Assistant" sheet is open.
    @Published var isPresented = false

    /// The badge color; starts as one no other assistant has.
    @Published var colorIndex = 0
    /// The color box is open.
    @Published var colorPickerOpen = false

    /// Opens the sheet with empty fields and a suggested color.
    func present(suggestedColor: Int) {
        colorIndex = suggestedColor
        kind = .iMessage
        name = ""
        handle = ""
        apiKey = ""
        error = nil
        isPresented = true
    }

    var canSubmit: Bool {
        let filled = { (text: String) in !text.trimmingCharacters(in: .whitespaces).isEmpty }
        switch kind {
        case .iMessage: return filled(name) && filled(handle)
        case .api: return filled(name) && filled(apiKey)
        }
    }

    func submit(to store: AssistantStore) {
        do {
            switch kind {
            case .iMessage: try store.addIMessage(name: name, handle: handle, colorIndex: colorIndex)
            case .api(let provider): try store.addAPI(name: name, provider: provider, model: model, key: apiKey, colorIndex: colorIndex)
            }
            name = ""
            handle = ""
            apiKey = ""
            error = nil
            isPresented = false // close the sheet
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct AssistantRow: View {
    let assistant: Assistant
    let isCurrent: Bool
    let select: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Image(systemName: isCurrent ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(assistant.name).fontWeight(isCurrent ? .semibold : .regular)
                        Text(assistant.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isCurrent {
                        Text("Current").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isCurrent ? "Right ⌥ talks to \(assistant.name)" : "Talk to \(assistant.name) instead")

            Button(action: remove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Remove \(assistant.name)")
        }
        .padding(.vertical, 2)
    }
}
