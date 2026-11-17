import SwiftUI

/// The badge colors assistants can have, shared by the Dictation page and the
/// Add Assistant picker. An assistant stores an index into this list.
enum AssistantColors {
    /// Ordered so the first few assistants get clearly different colors.
    /// (AssistantStore.colorCount must match the count.)
    static let palette: [(name: String, color: Color)] = [
        ("Orange", .harkOrange), ("Blue", .blue), ("Green", .green), ("Purple", .purple),
        ("Yellow", .yellow), ("Teal", .teal), ("Pink", .pink), ("Indigo", .indigo),
    ]

    static func color(_ index: Int) -> Color {
        palette[((index % palette.count) + palette.count) % palette.count].color
    }

    /// For rows whose assistant was removed: a color picked from the name, the
    /// same on every launch (FNV-1a; Swift's hashValue changes per launch).
    static func fallbackIndex(for name: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in name.lowercased().utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return Int(hash % UInt64(palette.count))
    }
}

/// The chosen color as a single swatch; clicking it opens a small box of all
/// the colors to pick from.
struct ColorPopupPicker: View {
    @Binding var selection: Int
    /// Whether the box is open. (A binding rather than @State, which needs
    /// Xcode's SwiftUI macros.)
    @Binding var isOpen: Bool

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(AssistantColors.color(selection))
                    .frame(width: 16, height: 16)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.6), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(AssistantColors.palette[selection % AssistantColors.palette.count].name)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            ColorGrid(selection: $selection, isOpen: $isOpen)
        }
    }
}

/// All the colors in a 4 × 2 box; the chosen one has a ring.
private struct ColorGrid: View {
    @Binding var selection: Int
    @Binding var isOpen: Bool

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 8), count: 4), spacing: 8) {
            ForEach(AssistantColors.palette.indices, id: \.self) { index in
                let swatch = AssistantColors.palette[index]
                Button {
                    selection = index
                    isOpen = false
                } label: {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(swatch.color)
                        .frame(width: 24, height: 24)
                        .padding(3)
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selection == index ? swatch.color : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(swatch.name)
                .accessibilityLabel(swatch.name)
                .accessibilityAddTraits(selection == index ? .isSelected : [])
            }
        }
        .padding(12)
    }
}
