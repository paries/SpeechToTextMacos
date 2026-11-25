import Foundation

/// Masks words from a user-editable list so they never appear in the transcript.
///
/// The list lives at ~/Library/Application Support/SpeechToText/filtered-words.txt and is
/// seeded from the copy bundled in the app on first launch. One entry per line; blank lines
/// and lines starting with `#` are ignored. Matching is case-insensitive and whole-word.
/// An entry ending in `*` also matches longer words that start with it ("fuck*" → "fucking").
/// Entries may be phrases of several words.
struct WordFilter: Sendable {
    static let fileName = "filtered-words.txt"

    private(set) var entryCount = 0
    private var regex: NSRegularExpression?

    static var fileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "SpeechToText", directoryHint: .isDirectory)
            .appending(path: fileName)
    }

    /// Reads the list from disk, first copying the bundled default if the user has none yet.
    static func load() -> WordFilter {
        let url = fileURL
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let bundled = Bundle.main.url(forResource: "filtered-words", withExtension: "txt") {
                    try fileManager.copyItem(at: bundled, to: url)
                } else {
                    try Data().write(to: url)
                }
            } catch {
                print("WordFilter: couldn't create \(url.path): \(error)")
            }
        }
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return WordFilter() }
        return WordFilter(list: contents)
    }

    init() {}

    init(list: String) {
        let entries = Set(
            list.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        )
        entryCount = entries.count
        guard !entries.isEmpty else { return }

        // Longest first so a phrase wins over a word inside it.
        let alternatives = entries.sorted { $0.count > $1.count }.map { entry in
            let isPrefix = entry.hasSuffix("*")
            let stem = isPrefix ? String(entry.dropLast()) : entry
            let words = stem.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            return words.joined(separator: "\\s+") + (isPrefix ? "\\w*" : "")
        }
        let pattern = "(?<!\\w)(?:" + alternatives.joined(separator: "|") + ")(?!\\w)"
        regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// Replaces each filtered word with asterisks of the same length.
    func apply(to text: String) -> String {
        guard let regex, !text.isEmpty else { return text }
        let ns = NSMutableString(string: text)
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            ns.replaceCharacters(in: match.range, with: String(repeating: "*", count: match.range.length))
        }
        return ns as String
    }
}
