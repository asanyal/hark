import AppKit

/// Rewrites text into what should actually be *said*, before it reaches the
/// voice (Kokoro or Apple). The voice reads text literally, so "Nov 8" would
/// be read as the word "nov".
///
///  1. Built-in: abbreviated months and weekdays in dates → full names.
///  2. Yours: ~/Library/Application Support/Hark/pronunciations.json,
///     a simple { "written": "spoken" } list (Preferences → Edit Pronunciations).
enum SpeechNormalizer {
    static let pronunciationsURL = AppPaths.support.appending(path: "pronunciations.json")

    static func normalize(_ text: String) -> String {
        var s = text
        s = expandMonths(s)
        s = expandWeekdays(s)
        s = applyPronunciations(s)
        return s
    }

    // MARK: - Links

    /// Links aren't read out (not even as "link"). A markdown link keeps its
    /// label, and punctuation left behind is tidied:
    ///   "See [Amazon](https://amazon.com/x)." → "See Amazon."
    ///   "Options: https://a.com, https://b.com and www.c.com." → "Options:"
    static func removeLinks(_ text: String) -> String {
        let mark = "\u{E000}" // stands in for each link while tidying up
        var s = text
        // [label](url) → label
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\((?:https?://|www\.)[^)\s]+\)"#, with: "$1",
                                   options: [.regularExpression, .caseInsensitive])
        // <url> autolinks and bare links. Trailing punctuation belongs to the
        // sentence, not the link: "see https://a.com." keeps its period.
        s = s.replacingOccurrences(of: #"<(?:https?://|www\.)[^>\s]+>"#, with: mark,
                                   options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"(?:https?://|www\.)[^\s<>()\[\]]+?(?=[.,;:!?'"]*(?:[\s)\]>]|$))"#, with: mark,
                                   options: [.regularExpression, .caseInsensitive])
        // A run of links ("a.com, b.com and c.com") counts as one.
        s = s.replacingOccurrences(of: #"\#(mark)(?:[ \t]*[,;]?[ \t]*(?:\b(?:and|or)\b)?[ \t]*\#(mark))+"#, with: mark,
                                   options: [.regularExpression, .caseInsensitive])
        // "(link)" disappears with its brackets; then the links themselves.
        s = s.replacingOccurrences(of: #"[ \t]*[(\[][ \t]*\#(mark)[ \t]*[)\]]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: mark, with: "")
        // Tidy what's left: spaces before punctuation, doubled or trailing
        // spaces, and lines that are now just a bullet or punctuation.
        s = s.replacingOccurrences(of: #"[ \t]+([,.;:!?])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)[ \t]+$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^[ \t]*(?:[-*•>]|\d+\.)?[^\p{L}\p{N}\n]*$\n?"#, with: "", options: .regularExpression)
        return s
    }

    // MARK: - Months & weekdays

    private static let months: [String: String] = [
        "jan": "January", "feb": "February", "mar": "March", "apr": "April",
        "jun": "June", "jul": "July", "aug": "August", "sep": "September", "sept": "September",
        "oct": "October", "nov": "November", "dec": "December",
    ]
    private static let monthPattern = "Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sept|Sep|Oct|Nov|Dec"

    private static let weekdays: [String: String] = [
        "mon": "Monday", "tue": "Tuesday", "tues": "Tuesday", "wed": "Wednesday",
        "thu": "Thursday", "thur": "Thursday", "thurs": "Thursday",
        "fri": "Friday", "sat": "Saturday", "sun": "Sunday",
    ]
    private static let weekdayPattern = "Mon|Tues|Tue|Wed|Thurs|Thur|Thu|Fri|Sat|Sun"
    private static let fullMonths = "January|February|March|April|May|June|July|August|September|October|November|December"

    /// Only expands where it's clearly a date, so names like "Jan" stay as-is:
    ///   "Nov 8", "Nov. 8th", "Nov 2026", "8 Nov", "8th Nov", "in Nov."
    private static func expandMonths(_ text: String) -> String {
        var s = text
        // Month before a number: "Nov 8", "Nov. 8th", "NOV 2026"
        s = replace(in: s, pattern: #"\b(\#(monthPattern))\.?(?=\s*\d)"#, caseInsensitive: true) { months[$0.lowercased()] }
        // Month after a day: "8 Nov", "8th Nov"
        s = replace(in: s, pattern: #"(?<=\d|\d(?:st|nd|rd|th)) (\#(monthPattern))\b"#, caseInsensitive: true) { m in
            months[m.lowercased()].map { " " + $0 }
        }
        // Capitalized with a period: "in Nov." / "Nov. and Dec."
        // (keeps the period, since it may also end the sentence)
        s = replace(in: s, pattern: #"\b(\#(monthPattern))\.(?=\s|$)"#, caseInsensitive: false) { m in
            months[m.lowercased()].map { $0 + "." }
        }
        return s
    }

    /// Weekdays are real words too ("Sun", "Sat", "Wed"), so only expand right
    /// before a date: "Fri, November 8" / "Mon 12/3".
    private static func expandWeekdays(_ text: String) -> String {
        replace(in: text, pattern: #"\b(\#(weekdayPattern))\.?(?=,?\s+(?:\#(fullMonths)|\d))"#, caseInsensitive: false) {
            weekdays[$0.lowercased()]
        }
    }

    // MARK: - Your pronunciations

    private static var cachedPronunciations: (modified: Date, entries: [(String, String)])?

    /// Whole-word, case-insensitive. Longer entries first, so "e.g." wins over "e".
    private static func applyPronunciations(_ text: String) -> String {
        var s = text
        for (written, spoken) in loadPronunciations() {
            let pattern = #"(?<![\w])"# + NSRegularExpression.escapedPattern(for: written) + #"(?![\w])"#
            s = replace(in: s, pattern: pattern, caseInsensitive: true, wholeMatch: true) { _ in spoken }
        }
        return s
    }

    /// Re-reads the file only when it changes, so edits apply to the next reply.
    private static func loadPronunciations() -> [(String, String)] {
        let path = pronunciationsURL.path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date
        else { return [] }
        if let cached = cachedPronunciations, cached.modified == modified { return cached.entries }

        var entries: [(String, String)] = []
        if let data = FileManager.default.contents(atPath: path),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            entries = dict.filter { !$0.key.isEmpty && !$0.key.hasPrefix("_") }
                .sorted { $0.key.count > $1.key.count }
                .map { ($0.key, $0.value) }
            Log.listener.info("Loaded \(entries.count, privacy: .public) pronunciations")
        } else {
            Log.listener.error("pronunciations.json isn't a valid { \"written\": \"spoken\" } JSON object; ignoring it")
        }
        cachedPronunciations = (modified, entries)
        return entries
    }

    /// Opens your { "written": "spoken" } list in TextEdit (Preferences →
    /// Edit Pronunciations), creating it with examples the first time.
    @MainActor
    static func openPronunciationsFile() {
        ensurePronunciationsFile()
        if let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            NSWorkspace.shared.open([pronunciationsURL], withApplicationAt: editor,
                                    configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(pronunciationsURL)
        }
    }

    /// Creates the file with a few examples if it doesn't exist yet.
    static func ensurePronunciationsFile() {
        let path = pronunciationsURL.path
        guard !FileManager.default.fileExists(atPath: path) else { return }
        let example = """
        {
          "_how_to": "Add \\"written\\": \\"spoken\\" pairs. Matching is whole-word and ignores case. Changes apply to the next reply.",
          "ASAP": "as soon as possible",
          "e.g.": "for example",
          "i.e.": "that is",
          "ETA": "E T A"
        }

        """
        try? FileManager.default.createDirectory(at: pronunciationsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? example.write(to: pronunciationsURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Regex helper

    /// Replaces each match. `transform` gets capture group 1 (or the whole match
    /// when `wholeMatch`); returning nil leaves that match unchanged.
    private static func replace(in text: String, pattern: String, caseInsensitive: Bool, wholeMatch: Bool = false,
                                transform: (String) -> String?) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
            return text
        }
        var result = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            let group = wholeMatch ? match.range : match.range(at: 1)
            guard let groupRange = Range(group, in: text),
                  let fullRange = Range(match.range, in: result),
                  let replacement = transform(String(text[groupRange]))
            else { continue }
            result.replaceSubrange(fullRange, with: replacement)
        }
        return result
    }
}
