// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// MARK: - Preferences

/// How the top level of the Launchpad is arranged.
///
/// Folders are a Manual-only idea: in every other arrangement the apps inside folders are listed
/// one by one in their own section (A–Z letter, category or group). The folders themselves are
/// kept untouched and come back as they were when the person switches back to Manual.
enum LaunchpadArrangement: String, CaseIterable, Identifiable {
    case manual, alphabetical, category, groups

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual: return String(localized: "Manual")
        case .alphabetical: return String(localized: "Name (A–Z)")
        case .category: return String(localized: "Category")
        case .groups: return String(localized: "My Groups")
        }
    }

    var symbol: String {
        switch self {
        case .manual: return "hand.draw"
        case .alphabetical: return "textformat.abc"
        case .category: return "square.grid.3x3.square"
        case .groups: return "rectangle.3.group"
        }
    }

    /// Everything but Manual draws section headers.
    var isSectioned: Bool { self != .manual }

    static let defaultsKey = "modules.launchpad.arrangement"

    static var current: LaunchpadArrangement {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(LaunchpadArrangement.init) ?? .manual }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// Pages (the classic horizontal pager) or one continuous vertical scroll.
enum LaunchpadLayoutStyle: String, CaseIterable, Identifiable {
    case pages, scroll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pages: return String(localized: "Pages")
        case .scroll: return String(localized: "Scroll")
        }
    }

    var symbol: String {
        switch self {
        case .pages: return "rectangle.split.3x1"
        case .scroll: return "arrow.up.and.down.text.horizontal"
        }
    }

    static let defaultsKey = "modules.launchpad.layout"

    static var current: LaunchpadLayoutStyle {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(LaunchpadLayoutStyle.init) ?? .pages }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

// MARK: - Groups

/// A named group of apps the person made ("My Groups"). Membership is by bundle id, so it
/// survives an app being moved, renamed or reinstalled; an app belongs to at most one group.
struct LaunchpadGroup: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var apps: [String]

    init(id: String = UUID().uuidString, name: String, apps: [String] = []) {
        self.id = id
        self.name = name
        self.apps = apps
    }

    private enum CodingKeys: String, CodingKey { case id, name, apps }

    /// Tolerant like the rest of the layout file: a missing id gets a fresh one, a missing list
    /// is empty, a missing name falls back to the default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? "Group"
        apps = (try? container.decodeIfPresent([String].self, forKey: .apps)) ?? []
    }
}

/// Pure group edits: every function returns a new list and keeps "one group per app" true.
enum LaunchpadGroups {
    /// Moves `bundleID` into `groupID` (appended), or out of every group when `groupID` is nil.
    static func assign(_ bundleID: String, to groupID: String?, in groups: [LaunchpadGroup]) -> [LaunchpadGroup] {
        var list = groups
        for index in list.indices {
            list[index].apps.removeAll { $0 == bundleID }
        }
        if let groupID, let index = list.firstIndex(where: { $0.id == groupID }) {
            list[index].apps.append(bundleID)
        }
        return list
    }

    static func groupID(of bundleID: String, in groups: [LaunchpadGroup]) -> String? {
        groups.first { $0.apps.contains(bundleID) }?.id
    }

    /// Moves the group at `index` by `delta` places (clamped). Returns the list unchanged when
    /// the move goes nowhere.
    static func move(_ groupID: String, by delta: Int, in groups: [LaunchpadGroup]) -> [LaunchpadGroup] {
        guard let from = groups.firstIndex(where: { $0.id == groupID }) else { return groups }
        let to = min(max(0, from + delta), groups.count - 1)
        guard to != from else { return groups }
        var list = groups
        let group = list.remove(at: from)
        list.insert(group, at: to)
        return list
    }

    /// Drops duplicate memberships (first group wins) and empty names. Run on load.
    static func normalized(_ groups: [LaunchpadGroup]) -> [LaunchpadGroup] {
        var seen = Set<String>()
        var ids = Set<String>()
        return groups.compactMap { group in
            guard !ids.contains(group.id) else { return nil }
            ids.insert(group.id)
            var copy = group
            copy.apps = group.apps.filter { seen.insert($0).inserted }
            let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.name = name.isEmpty ? String(localized: "New Group") : name
            return copy
        }
    }
}

// MARK: - Sections

/// One titled block of cells. Manual is a single section without a header.
struct LaunchpadSection: Identifiable, Equatable {
    enum Kind: Equatable {
        case all
        case letter(String)
        case category(String)
        case other
        case group(String)
        case ungrouped
    }

    let id: String
    let kind: Kind
    let title: String
    /// The short label the A–Z scrubber and jump bar show ("A", "#"); the title elsewhere.
    let indexLabel: String
    var cells: [LaunchpadCell]

    var showsHeader: Bool { kind != .all }

    var groupID: String? {
        if case .group(let id) = kind { return id }
        return nil
    }

    /// Sections an app can be dragged onto (My Groups only).
    var acceptsAppDrop: Bool {
        switch kind {
        case .group, .ungrouped: return true
        default: return false
        }
    }
}

/// Pure section builders. They never touch the model, the disk or a bundle, so the self-test
/// can feed them made-up apps.
enum LaunchpadSections {
    static let symbolBucket = "#"

    /// The letter an app files under: the first character with its accents and width folded
    /// away ("Árvore" → "A", "ｚ" → "Z"). Digits, symbols and letters of scripts without case
    /// (CJK, Thai…) share "#", like Contacts.
    static func letter(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return symbolBucket }
        let folded = String(first)
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .uppercased()
            .folding(options: [.diacriticInsensitive], locale: nil)
        guard let letter = folded.first, letter.isLetter, letter.isCased else { return symbolBucket }
        return String(letter)
    }

    /// Section order for letters: localized order, "#" always last.
    static func lettersInOrder(_ letters: some Collection<String>) -> [String] {
        letters.sorted { a, b in
            if a == symbolBucket { return false }
            if b == symbolBucket { return true }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    static func byName(_ a: LaunchpadCell, _ b: LaunchpadCell) -> Bool {
        switch a.title.localizedStandardCompare(b.title) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return a.id < b.id
        }
    }

    static func alphabetical(_ cells: [LaunchpadCell]) -> [LaunchpadSection] {
        let buckets = Dictionary(grouping: cells) { letter(for: $0.title) }
        return lettersInOrder(buckets.keys).map { key in
            LaunchpadSection(id: "letter:\(key)", kind: .letter(key), title: key, indexLabel: key,
                             cells: (buckets[key] ?? []).sorted(by: byName))
        }
    }

    /// `public.app-category.action-games` → `games`; nil for anything that is not an App Store
    /// category.
    static func categoryKey(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              raw.hasPrefix("public.app-category.") else { return nil }
        let key = String(raw.dropFirst("public.app-category.".count))
        guard !key.isEmpty else { return nil }
        return key.hasSuffix("-games") ? "games" : key
    }

    /// "developer-tools" → "Developer Tools", localized for the App Store's own categories.
    static func categoryName(_ key: String) -> String {
        switch key {
        case "business": return String(localized: "Business")
        case "developer-tools": return String(localized: "Developer Tools")
        case "education": return String(localized: "Education")
        case "entertainment": return String(localized: "Entertainment")
        case "finance": return String(localized: "Finance")
        case "games": return String(localized: "Games")
        case "graphics-design": return String(localized: "Graphics & Design")
        case "healthcare-fitness": return String(localized: "Health & Fitness")
        case "lifestyle": return String(localized: "Lifestyle")
        case "medical": return String(localized: "Medical")
        case "music": return String(localized: "Music")
        case "news": return String(localized: "News")
        case "photography": return String(localized: "Photography")
        case "productivity": return String(localized: "Productivity")
        case "reference": return String(localized: "Reference")
        case "social-networking": return String(localized: "Social")
        case "sports": return String(localized: "Sports")
        case "travel": return String(localized: "Travel")
        case "utilities": return String(localized: "Utilities")
        case "video": return String(localized: "Video")
        case "weather": return String(localized: "Weather")
        default:
            let words = key.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
            return words.joined(separator: " ")
        }
    }

    /// Sections by App Store category, ordered by their (localized) name, "Other" last.
    /// `category` returns the raw `LSApplicationCategoryType` of a cell.
    static func byCategory(_ cells: [LaunchpadCell], category: (LaunchpadCell) -> String?,
                           name: (String) -> String = categoryName) -> [LaunchpadSection] {
        let buckets = Dictionary(grouping: cells) { categoryKey(category($0)) ?? "" }
        var sections = buckets.compactMap { key, members -> LaunchpadSection? in
            guard !key.isEmpty else { return nil }
            let title = name(key)
            return LaunchpadSection(id: "category:\(key)", kind: .category(key), title: title,
                                    indexLabel: title, cells: members.sorted(by: byName))
        }
        sections.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if let other = buckets[""], !other.isEmpty {
            let title = String(localized: "Other")
            sections.append(LaunchpadSection(id: "category:other", kind: .other, title: title,
                                             indexLabel: title, cells: other.sorted(by: byName)))
        }
        return sections
    }

    /// The person's groups in their order (empty ones too, so apps can be dragged onto them),
    /// then "Ungrouped" when anything is left.
    static func byGroup(_ cells: [LaunchpadCell], groups: [LaunchpadGroup]) -> [LaunchpadSection] {
        var owner: [String: String] = [:]
        for group in groups {
            for id in group.apps where owner[id] == nil { owner[id] = group.id }
        }
        let buckets = Dictionary(grouping: cells) { owner[$0.id] ?? "" }
        var sections = groups.map { group in
            LaunchpadSection(id: "group:\(group.id)", kind: .group(group.id), title: group.name,
                             indexLabel: group.name, cells: (buckets[group.id] ?? []).sorted(by: byName))
        }
        if let rest = buckets[""], !rest.isEmpty {
            let title = String(localized: "Ungrouped")
            sections.append(LaunchpadSection(id: "ungrouped", kind: .ungrouped, title: title,
                                             indexLabel: title, cells: rest.sorted(by: byName)))
        }
        return sections
    }
}

// MARK: - Plan (rows and pages)

/// Where every section header and every row of cells goes, for one grid size.
///
/// Pages are filled row by row from the top: a header is a short full-width row, each section
/// starts on a new row, and a page break only ever falls between rows. A header never ends a
/// page on its own: if it does not fit together with its first row of cells it moves to the
/// next page. A section that runs over a page break repeats its header there, marked
/// "continued". With no page height (the Scroll layout) everything is one page.
struct LaunchpadPlan: Equatable {
    struct Row: Identifiable, Equatable {
        enum Kind: Equatable {
            case header(continued: Bool)
            /// `start` indexes the flat cell list (`LaunchpadModel.displayCells`).
            case cells(start: Int, count: Int)
        }

        let id: String
        let section: Int
        let kind: Kind

        var isHeader: Bool {
            if case .header = kind { return true }
            return false
        }
    }

    struct CellRow: Equatable {
        let section: Int
        let start: Int
        let count: Int
        let page: Int
        /// The row's id (also its scroll target in the Scroll layout).
        let id: String
        /// Distance from the top of its page (the whole list in Scroll) to the row's top.
        let top: CGFloat
    }

    /// Vertical sizes, in points. `pageHeight == nil` = one endless page.
    struct Geometry: Equatable {
        var columns: Int
        var pageHeight: CGFloat?
        var cellHeight: CGFloat
        var rowGap: CGFloat
        var headerHeight: CGFloat
        var headerGap: CGFloat
    }

    struct SectionInput: Equatable {
        let id: String
        let count: Int
        let showsHeader: Bool
    }

    private(set) var pages: [[Row]] = [[]]
    private(set) var cellRows: [CellRow] = []
    /// Cell index → index into `cellRows`.
    private(set) var rowOfCell: [Int] = []
    /// Per section: index of its first cell (== next section's start when empty).
    private(set) var sectionStart: [Int] = []
    /// Per section: the page holding its (first) header, or its first cell.
    private(set) var sectionPage: [Int] = []
    /// Per section: its rows of cells, in order (the Scroll layout draws these).
    private(set) var sectionRows: [[Row]] = []
    /// Per page: the cells it shows (empty range for a page that only holds headers).
    private(set) var pageCells: [Range<Int>] = [0..<0]

    var pageCount: Int { max(1, pages.count) }
    var cellCount: Int { rowOfCell.count }

    static let empty = LaunchpadPlan()

    static func make(sections: [SectionInput], geometry g: Geometry) -> LaunchpadPlan {
        var plan = LaunchpadPlan()
        plan.pages = []
        plan.pageCells = []
        let columns = max(1, g.columns)
        let rowCost = g.cellHeight + g.rowGap
        let headerCost = g.headerHeight + g.headerGap
        // The last row on a page does not need its gap below.
        let budget = g.pageHeight.map { $0 + g.rowGap + 0.5 } ?? .infinity

        var current: [Row] = []
        var used: CGFloat = 0
        var flat = 0

        func breakPage() {
            plan.pages.append(current)
            current = []
            used = 0
        }

        for (sectionIndex, section) in sections.enumerated() {
            plan.sectionStart.append(flat)
            var rows: [Row] = []
            let rowCount = (section.count + columns - 1) / columns
            let firstRowCost = rowCount > 0 ? rowCost : 0
            if section.showsHeader {
                // No orphan header: it needs room for itself plus its first row.
                if !current.isEmpty, used + headerCost + firstRowCost > budget { breakPage() }
                current.append(Row(id: "h:\(section.id):\(plan.pages.count)", section: sectionIndex,
                                   kind: .header(continued: false)))
                used += headerCost
            }
            plan.sectionPage.append(plan.pages.count)
            for rowIndex in 0..<rowCount {
                if !current.isEmpty, used + rowCost > budget {
                    breakPage()
                    if section.showsHeader {
                        current.append(Row(id: "h:\(section.id):\(plan.pages.count)", section: sectionIndex,
                                           kind: .header(continued: true)))
                        used += headerCost
                    }
                }
                let start = flat + rowIndex * columns
                let count = min(columns, section.count - rowIndex * columns)
                let id = "r:\(section.id):\(rowIndex)"
                let row = Row(id: id, section: sectionIndex, kind: .cells(start: start, count: count))
                current.append(row)
                rows.append(row)
                let top = used
                used += rowCost
                let rowNumber = plan.cellRows.count
                plan.cellRows.append(CellRow(section: sectionIndex, start: start, count: count,
                                             page: plan.pages.count, id: id, top: top))
                plan.rowOfCell.append(contentsOf: repeatElement(rowNumber, count: count))
            }
            plan.sectionRows.append(rows)
            flat += section.count
        }
        if !current.isEmpty || plan.pages.isEmpty { plan.pages.append(current) }

        // Cells per page.
        var ranges = Array(repeating: 0..<0, count: plan.pages.count)
        for row in plan.cellRows {
            let range = ranges[row.page]
            ranges[row.page] = range.isEmpty ? row.start..<(row.start + row.count)
                                             : range.lowerBound..<(row.start + row.count)
        }
        plan.pageCells = ranges
        return plan
    }

    // MARK: Lookups

    func page(ofCell index: Int) -> Int {
        guard rowOfCell.indices.contains(index) else { return 0 }
        return cellRows[rowOfCell[index]].page
    }

    func section(ofCell index: Int) -> Int? {
        guard rowOfCell.indices.contains(index) else { return nil }
        return cellRows[rowOfCell[index]].section
    }

    /// The first cell shown on `page`, or the nearest cell before it for a header-only page.
    func firstCell(onPage page: Int) -> Int {
        guard cellCount > 0 else { return 0 }
        let clamped = min(max(0, page), pageCells.count - 1)
        if let range = pageCells[safe: clamped], !range.isEmpty { return range.lowerBound }
        // A page with nothing but empty group headers: the closest earlier cell.
        for earlier in stride(from: clamped - 1, through: 0, by: -1) where !pageCells[earlier].isEmpty {
            return pageCells[earlier].upperBound - 1
        }
        return 0
    }

    func lastCell(onPage page: Int) -> Int {
        guard let range = pageCells[safe: page], !range.isEmpty else { return firstCell(onPage: page) }
        return range.upperBound - 1
    }

    /// Scroll layout: the first cell whose row is fully below the pinned header when the list
    /// is scrolled by `offset` points (the first arrow press highlights what is on screen).
    func firstVisibleCell(atOffset offset: CGFloat, headerHeight: CGFloat) -> Int {
        let line = offset + headerHeight - 1
        return cellRows.first { $0.top >= line }?.start ?? (cellRows.last?.start ?? 0)
    }

    // MARK: Keyboard

    /// ↑ / ↓ across rows, sections and pages: the cell in the same column of the neighbouring
    /// row of cells (headers are skipped), or that row's last cell when it is shorter. Nil at
    /// the first / last row.
    func verticalTarget(from index: Int, delta: Int) -> Int? {
        guard rowOfCell.indices.contains(index), delta != 0 else { return nil }
        let rowIndex = rowOfCell[index]
        let column = index - cellRows[rowIndex].start
        let target = rowIndex + (delta > 0 ? 1 : -1)
        guard cellRows.indices.contains(target) else { return nil }
        let row = cellRows[target]
        return row.start + min(column, row.count - 1)
    }

    /// ← / →: the previous / next cell in reading order, crossing rows, sections and pages.
    func horizontalTarget(from index: Int, delta: Int) -> Int? {
        let target = index + delta
        return (0..<cellCount).contains(target) ? target : nil
    }

    /// What the Scroll layout scrolls to so the cell at `index` is fully visible after a move
    /// from `previous`: moving down shows the row itself (it lands at the bottom); moving up
    /// shows the row above it, or the section header for a first row, so the row never hides
    /// under the pinned header.
    func scrollAnchor(for index: Int, from previous: Int, sectionIDs: [String]) -> (id: String, top: Bool)? {
        guard rowOfCell.indices.contains(index) else { return nil }
        let rowIndex = rowOfCell[index]
        let row = cellRows[rowIndex]
        if index >= previous { return (row.id, false) }
        if rowIndex > 0, cellRows[rowIndex - 1].section == row.section { return (cellRows[rowIndex - 1].id, false) }
        return sectionIDs.indices.contains(row.section) ? (sectionIDs[row.section], true) : (row.id, true)
    }
}

// MARK: - Scrubber and jump bar

/// The index along the trailing edge of the Scroll layout (like Contacts) and the jump bar of
/// the Pages layout.
enum LaunchpadIndex {
    struct Entry: Identifiable, Equatable {
        let id: String
        let label: String
        /// The section it jumps to (the next one that exists for an unused letter).
        let section: Int
        /// False for a letter no app starts with: drawn dimmed, still jumps to the next one.
        let exists: Bool
    }

    static let latin = (UnicodeScalar("A").value...UnicodeScalar("Z").value).compactMap {
        UnicodeScalar($0).map { String(Character($0)) }
    }

    /// A–Z: the whole Latin alphabet plus any other letter in use, then "#". Other modes: one
    /// entry per section.
    static func entries(for sections: [LaunchpadSection], arrangement: LaunchpadArrangement) -> [Entry] {
        guard !sections.isEmpty else { return [] }
        guard arrangement == .alphabetical else {
            return sections.enumerated().map { index, section in
                Entry(id: section.id, label: section.indexLabel, section: index, exists: !section.cells.isEmpty)
            }
        }
        var position: [String: Int] = [:]
        for (index, section) in sections.enumerated() { position[section.indexLabel] = index }
        let used = Set(position.keys)
        let letters = LaunchpadSections.lettersInOrder(Set(latin).union(used).union([LaunchpadSections.symbolBucket]))
        // Each letter jumps to its own section, or the next one that exists (else the last).
        var result: [Entry] = []
        var next = sections.count - 1
        for letter in letters.reversed() {
            if let index = position[letter] { next = index }
            result.append(Entry(id: "index:\(letter)", label: letter, section: next, exists: position[letter] != nil))
        }
        return result.reversed()
    }

    /// The entry under `y` (points from the top of the scrubber) for `count` entries of
    /// `entryHeight` each. Dragging past either end stays on the first / last entry.
    static func entry(at y: CGFloat, entryHeight: CGFloat, count: Int) -> Int? {
        guard count > 0, entryHeight > 0 else { return nil }
        return min(max(0, Int((y / entryHeight).rounded(.down))), count - 1)
    }

    /// Entry height that fits `count` entries in `available` points (never above `preferred`).
    static func entryHeight(count: Int, available: CGFloat, preferred: CGFloat) -> CGFloat {
        guard count > 0 else { return preferred }
        return max(6, min(preferred, (available / CGFloat(count)).rounded(.down)))
    }
}
