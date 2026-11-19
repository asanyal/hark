import AppKit
import SwiftUI

/// An assistant's reply, tidied for reading: set in New York (Apple's serif),
/// numbered lists with the item's name in bold, links shortened to their site
/// ("wajo.ai ↗"), and lines that are only links gathered into a Sources row
/// at the bottom. The text itself is never changed, only how it's shown;
/// copying still gives the original.
struct FormattedReply: View {
    let text: String
    /// The assistant's color, for list numbers and links.
    let accent: Color
    var size: CGFloat = 13.5

    var body: some View {
        let document = ReplyDocument(text, accent: accent)
        VStack(alignment: .leading, spacing: size * 0.8) {
            ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let content):
                    Text(content)
                        .font(bodyFont)
                        .lineSpacing(size * 0.38)
                case .item(let number, let content):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(number)
                            .font(.system(size: size * 0.82, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(accent)
                            .frame(minWidth: size * 1.1, alignment: .trailing)
                        Text(content)
                            .font(bodyFont)
                            .lineSpacing(size * 0.38)
                    }
                }
            }
            if !document.sources.isEmpty {
                SourcesRow(urls: document.sources, accent: accent, size: size)
                    .padding(.top, 2)
            }
        }
        .foregroundStyle(.primary.opacity(0.88))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bodyFont: Font { .system(size: size, design: .serif) }
}

/// "SOURCES" and a chip per link: the site's name, opening the page.
private struct SourcesRow: View {
    let urls: [URL]
    let accent: Color
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SOURCES")
                .font(.system(size: size * 0.7, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(Array(urls.enumerated()), id: \.offset) { _, url in
                    Link(destination: url) {
                        HStack(spacing: 4) {
                            Image(systemName: "link")
                                .font(.system(size: size * 0.66, weight: .semibold))
                            Text(ReplyDocument.siteName(url))
                                .font(.system(size: size * 0.8, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accent.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(url.absoluteString)
                }
            }
        }
    }
}

/// A reply split into paragraphs and list items, with its link-only lines
/// pulled out as sources.
struct ReplyDocument {
    enum Block {
        case paragraph(AttributedString)
        case item(String, AttributedString)
    }

    private(set) var blocks: [Block] = []
    private(set) var sources: [URL] = []
    private let accent: Color

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    init(_ raw: String, accent: Color) {
        self.accent = accent
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        for paragraph in normalized.components(separatedBy: "\n\n") {
            var lines: [String] = []
            func flush() {
                guard !lines.isEmpty else { return }
                blocks.append(.paragraph(inline(lines.joined(separator: "\n"), boldLead: false)))
                lines = []
            }
            for rawLine in paragraph.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = Self.tidy(String(rawLine))
                guard !line.isEmpty else { continue }
                if let urls = Self.linksOnly(line) {
                    flush()
                    for url in urls where !sources.contains(url) { sources.append(url) }
                } else if let (number, rest) = Self.listItem(line) {
                    flush()
                    blocks.append(.item(number, inline(rest, boldLead: true)))
                } else {
                    lines.append(line)
                }
            }
            flush()
        }
    }

    /// "www.zomato.com" → "zomato.com".
    static func siteName(_ url: URL) -> String {
        let host = url.host() ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: Lines

    /// Drops link emoji and the "·" people put between links.
    private static func tidy(_ line: String) -> String {
        var line = line.replacingOccurrences(of: "🔗\u{FE0F}", with: "").replacingOccurrences(of: "🔗", with: "")
        line = line.replacingOccurrences(of: #"(https?://\S+)\s*[·•|]\s*"#, with: "$1 ", options: .regularExpression)
        line = line.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// The links, if the line is nothing but links (and separators).
    private static func linksOnly(_ line: String) -> [URL]? {
        let links = links(in: line)
        guard !links.isEmpty else { return nil }
        var rest = line as NSString
        for link in links.reversed() { rest = rest.replacingCharacters(in: link.range, with: "") as NSString }
        let leftover = (rest as String).trimmingCharacters(in: CharacterSet(charactersIn: " ·•|,;-–—:"))
        return leftover.isEmpty ? links.map(\.url) : nil
    }

    /// "1. Olive Bar…" / "2) Tres…" → ("1", "Olive Bar…").
    private static func listItem(_ line: String) -> (String, String)? {
        guard let match = line.range(of: #"^\d{1,2}[.)]\s+"#, options: .regularExpression) else { return nil }
        let number = line[match].trimmingCharacters(in: CharacterSet(charactersIn: " .)"))
        return (number, String(line[match.upperBound...]))
    }

    private static func links(in text: String) -> [(range: NSRange, url: URL)] {
        guard let detector else { return [] }
        let all = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: all).compactMap { match in
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return (match.range, url)
        }
    }

    // MARK: Inline

    /// Markdown bold/italic, links shortened to "site ↗", and for list items
    /// the name at the start in bold ("Olive Bar & Kitchen, Mehrauli — …").
    private func inline(_ text: String, boldLead: Bool) -> AttributedString {
        var result = AttributedString()
        var body = text
        if boldLead, let (lead, rest) = Self.splitLead(text) {
            var leadText = Self.markdown(lead)
            leadText.inlinePresentationIntent = .stronglyEmphasized
            result += leadText
            body = rest
        }
        let nsBody = body as NSString
        var cursor = 0
        var previousSite: String?
        var runCount = 0
        for link in Self.links(in: body) {
            let gap = link.range.location > cursor
                ? nsBody.substring(with: NSRange(location: cursor, length: link.range.location - cursor)) : ""
            let site = Self.siteName(link.url)
            // Links to the same site, side by side: "folkapp.link ↗ · 2 ↗".
            let sameRun = site == previousSite && gap.trimmingCharacters(in: .whitespaces).isEmpty
            runCount = sameRun ? runCount + 1 : 1
            if sameRun {
                result += AttributedString(" · ")
            } else if !gap.isEmpty {
                result += Self.markdown(gap)
            }
            var label = AttributedString(sameRun ? "\(runCount) ↗" : site + " ↗")
            label.link = link.url
            // Readable in every assistant color (yellow on white isn't):
            // normal text, underlined in the assistant's color.
            label.foregroundColor = .primary.opacity(0.75)
            label.underlineStyle = Text.LineStyle(pattern: .solid, color: accent)
            result += label
            previousSite = site
            cursor = link.range.location + link.range.length
        }
        if cursor < nsBody.length { result += Self.markdown(nsBody.substring(from: cursor)) }
        return result
    }

    /// The item's name: up to " - " (within 80 characters), else up to the
    /// first comma (within 50). The dash becomes an em dash.
    private static func splitLead(_ text: String) -> (String, String)? {
        for dash in [" - ", " – ", " — "] {
            if let range = text.range(of: dash), text.distance(from: text.startIndex, to: range.lowerBound) <= 80 {
                return (String(text[..<range.lowerBound]), " — " + text[range.upperBound...])
            }
        }
        if let range = text.range(of: ", "), text.distance(from: text.startIndex, to: range.lowerBound) <= 50 {
            return (String(text[..<range.lowerBound]), String(text[range.lowerBound...]))
        }
        return nil
    }

    private static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Lays children out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
