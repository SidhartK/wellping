import Foundation

/// Case-insensitive prefix trie over things the user has typed before.
///
/// Backs the food and restaurant type-ahead. Each distinct entry (compared
/// case- and diacritic-insensitively, whitespace trimmed) keeps how often it
/// was used and when it was last used; completions rank by count, then by
/// recency, so a weekly staple beats a one-off from yesterday.
struct PrefixTrie {

    struct Entry: Equatable {
        /// Display form — the spelling from the most recent use.
        var text: String
        var count: Int
        var lastUsed: Date
    }

    private struct Node {
        var children: [Character: Int] = [:]
        var entry: Int?
    }

    private var nodes: [Node] = [Node()]
    private(set) var entries: [Entry] = []

    init() {}

    init<S: Sequence>(_ words: S) where S.Element == (text: String, date: Date) {
        for word in words { insert(word.text, at: word.date) }
    }

    var isEmpty: Bool { entries.isEmpty }

    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
    }

    mutating func insert(_ text: String, at date: Date = .distantPast) {
        let display = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !display.isEmpty else { return }

        var node = 0
        for character in Self.key(display) {
            if let next = nodes[node].children[character] {
                node = next
            } else {
                nodes.append(Node())
                nodes[node].children[character] = nodes.count - 1
                node = nodes.count - 1
            }
        }

        if let index = nodes[node].entry {
            entries[index].count += 1
            if date >= entries[index].lastUsed {
                entries[index].lastUsed = date
                entries[index].text = display
            }
        } else {
            entries.append(Entry(text: display, count: 1, lastUsed: date))
            nodes[node].entry = entries.count - 1
        }
    }

    /// Completions for `prefix`, best first. An empty prefix returns the top
    /// entries overall. An entry equal to the prefix is left out when
    /// `excludingExact` is set — suggesting what is already typed is noise.
    func completions(for prefix: String, limit: Int = 3, excludingExact: Bool = true) -> [String] {
        guard limit > 0 else { return [] }
        let key = Self.key(prefix)

        var node = 0
        for character in key {
            guard let next = nodes[node].children[character] else { return [] }
            node = next
        }

        var found: [Int] = []
        var stack = [node]
        while let current = stack.popLast() {
            if let entry = nodes[current].entry { found.append(entry) }
            stack.append(contentsOf: nodes[current].children.values)
        }

        let exact = excludingExact && !key.isEmpty ? nodes[node].entry : nil
        return found
            .filter { $0 != exact }
            .map { entries[$0] }
            .sorted(by: Self.ranks)
            .prefix(limit)
            .map(\.text)
    }

    private static func ranks(_ a: Entry, _ b: Entry) -> Bool {
        if a.count != b.count { return a.count > b.count }
        if a.lastUsed != b.lastUsed { return a.lastUsed > b.lastUsed }
        return a.text.localizedCaseInsensitiveCompare(b.text) == .orderedAscending
    }
}
