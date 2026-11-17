import SwiftUI

/// The keyboard shortcuts, drawn as keycaps. Fixed for now; this is where
/// your own custom shortcuts will go later.
struct ShortcutsPage: View {
    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    ShortcutTile(keys: ["Right ⌥", "Right ⌥"], action: "Start talking", detail: "Double-tap")
                    ShortcutTile(keys: ["Right ⌥"], action: "Send", detail: "While listening")
                    ShortcutTile(keys: ["Right ⌥"], action: "Stop a reply", detail: "While speaking")
                    ShortcutTile(keys: ["esc"], action: "Cancel", detail: "While listening")
                }
                .padding(.vertical, 4)
            } header: {
                Text("Built-in")
            }
        }
        .formStyle(.grouped)
    }
}

/// One shortcut in the legend: its keys drawn as keycaps, and what it does.
private struct ShortcutTile: View {
    let keys: [String]
    let action: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in Keycap(label: key) }
            }
            .frame(height: 30)
            VStack(spacing: 2) {
                Text(action).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A key drawn like a key on a keyboard.
private struct Keycap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(.callout, design: .rounded).weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.tertiary, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 0, y: 1.5)
    }
}
