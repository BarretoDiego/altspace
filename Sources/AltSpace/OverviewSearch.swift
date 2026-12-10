// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Spotlight-style relevance used by the overview filter and the quick switch. Pure and
/// dependency-free so it can be checked in isolation (`swiftc OverviewSearch.swift check.swift`).
///
/// Lower is better, nil is no match. Exact beats prefix beats word-prefix beats substring, and a
/// Space's own name beats its apps, which beat its note, which beats window titles — so "mai"
/// ranks a Space named "Mail" before one named "Gmail".
enum OverviewSearch {
    static func score(query rawQuery: String, number: Int, name: String, apps: [String],
                      note: String, titles: [String]) -> Int? {
        let query = rawQuery.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return 0 }
        if String(number) == query { return 0 }
        var best: Int?
        func consider(_ text: String, base: Int) {
            guard let value = score(text, query: query).map({ base + $0 }) else { return }
            if value < (best ?? .max) { best = value }
        }
        consider(name, base: 0)
        apps.forEach { consider($0, base: 10) }
        consider(note, base: 20)
        titles.forEach { consider($0, base: 30) }
        return best
    }

    /// 0 exact, 1 prefix, 2 prefix of a word, 3 anywhere; nil when absent. `query` is lowercased.
    static func score(_ text: String, query: String) -> Int? {
        let text = text.lowercased()
        guard !text.isEmpty else { return nil }
        if text == query { return 0 }
        if text.hasPrefix(query) { return 1 }
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { $0.hasPrefix(query) }) { return 2 }
        if text.contains(query) { return 3 }
        return nil
    }

    /// Stable ranking: score, then original order.
    static func rank<T>(_ items: [T], score: (T) -> Int?) -> [T] {
        items.enumerated()
            .compactMap { offset, item in score(item).map { (item, $0, offset) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
            .map(\.0)
    }
}
