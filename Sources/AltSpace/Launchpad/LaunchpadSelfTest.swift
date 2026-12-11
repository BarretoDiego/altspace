// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SwiftUI

/// `--launchpad-selftest`: the Launchpad's pure logic — letter buckets, sections, pagination
/// with headers, keyboard index math, the section index and group persistence. Headless: no
/// window, no disk, no defaults, no scan.
enum LaunchpadSelfTest {
    static func run() -> (report: String, passed: Bool) {
        let check = Check()
        letters(check)
        sections(check)
        categories(check)
        pagination(check)
        keyboard(check)
        index(check)
        groups(check)
        var lines = check.lines
        lines.append(check.failures.isEmpty ? "launchpad selftest: all \(check.lines.count) passed"
                                            : "launchpad selftest: \(check.failures.count) failure(s)")
        return (lines.joined(separator: "\n"), check.failures.isEmpty)
    }

    /// `check(name, condition, detail)`: one line per check, the detail only on failure.
    final class Check {
        private(set) var lines: [String] = []
        private(set) var failures: [String] = []

        func callAsFunction(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            lines.append("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : " — \(detail())")")
            if !ok { failures.append(name) }
        }
    }

    // MARK: Fixtures

    static func app(_ name: String, id: String? = nil, category: String? = nil) -> LaunchpadCell {
        let bundleID = id ?? "test." + name.lowercased().replacingOccurrences(of: " ", with: "-")
        let app = LaunchpadApp(bundleID: bundleID, name: name, url: URL(fileURLWithPath: "/Applications/\(name).app"),
                               isAgent: false, category: category)
        return LaunchpadCell(id: bundleID, content: .app(app), title: name, children: [])
    }

    /// 5 rows of 100 pt, no gaps: exactly 500 pt; headers cost 30 pt (26 + 4).
    static func geometry(columns: Int = 4, rows: Int = 5, gap: CGFloat = 0, pageHeight: CGFloat? = nil,
                         scroll: Bool = false) -> LaunchpadPlan.Geometry {
        let cell: CGFloat = 100
        let height = pageHeight ?? (CGFloat(rows) * cell + CGFloat(rows - 1) * gap)
        return LaunchpadPlan.Geometry(columns: columns, pageHeight: scroll ? nil : height,
                                      cellHeight: cell, rowGap: gap, headerHeight: 26, headerGap: 4)
    }

    static func inputs(_ counts: [Int], headers: Bool = true) -> [LaunchpadPlan.SectionInput] {
        counts.enumerated().map { LaunchpadPlan.SectionInput(id: "s\($0.offset)", count: $0.element, showsHeader: headers) }
    }

    // MARK: Letters

    static func letters(_ check: Check) {
        let cases: [(String, String)] = [
            ("Árvore", "A"), ("árvore", "A"), ("Éclair", "E"), ("Ödeme", "O"), ("Çedilha", "C"),
            ("ñandú", "N"), ("ｚoom", "Z"), ("  Safari", "S"), ("Ýmir", "Y"),
            ("1Password", "#"), ("@home", "#"), ("", "#"), ("日本語", "#"), ("★ Star", "#"), ("3D Viewer", "#"),
        ]
        for (name, expected) in cases {
            let got = LaunchpadSections.letter(for: name)
            check("letter: \"\(name)\" → \(expected)", got == expected, "got \(got)")
        }
        let order = LaunchpadSections.lettersInOrder(["#", "B", "A", "Ω"])
        check("letters: # sorts last", order.last == "#" && order.first == "A", "\(order)")
    }

    // MARK: A–Z sections

    static func sections(_ check: Check) {
        let cells = ["Safari", "Árvore", "apple Notes", "1Password", "Zoom", "Éclair", "Atlas", "@home"].map { app($0) }
        let result = LaunchpadSections.alphabetical(cells)
        check("a–z: sections in order", result.map(\.title) == ["A", "E", "S", "Z", "#"], "\(result.map(\.title))")
        check("a–z: Árvore files under A, sorted by name",
              result.first?.cells.map(\.title) == ["apple Notes", "Árvore", "Atlas"],
              "\(result.first?.cells.map(\.title) ?? [])")
        check("a–z: # bucket holds digits and symbols",
              Set(result.last?.cells.map(\.title) ?? []) == ["1Password", "@home"])
        check("a–z: every app once", result.reduce(0) { $0 + $1.cells.count } == cells.count)
        check("a–z: headers shown", result.allSatisfy(\.showsHeader))
    }

    // MARK: Categories

    static func categories(_ check: Check) {
        let cells = [
            app("Xcode", category: "public.app-category.developer-tools"),
            app("Chess", category: "public.app-category.board-games"),
            app("Tetris", category: "public.app-category.games"),
            app("Pages", category: "public.app-category.productivity"),
            app("Mystery", category: nil),
            app("Odd", category: "com.example.not-a-category"),
            app("Blank", category: "public.app-category."),
        ]
        let result = LaunchpadSections.byCategory(cells, category: { $0.app?.category },
                                                  name: { key in ["developer-tools": "Developer Tools", "games": "Games",
                                                                  "productivity": "Productivity"][key] ?? key })
        check("category: sorted by name, Other last",
              result.map(\.id) == ["category:developer-tools", "category:games", "category:productivity", "category:other"],
              "\(result.map(\.id))")
        check("category: subgenres of games fold into Games",
              result.first { $0.id == "category:games" }?.cells.map(\.title) == ["Chess", "Tetris"])
        check("category: missing or unknown → Other",
              result.last?.kind == .other && result.last?.cells.map(\.title) == ["Blank", "Mystery", "Odd"],
              "\(result.last?.cells.map(\.title) ?? [])")
        check("category: key parsing", LaunchpadSections.categoryKey("Public.App-Category.Music ") == "music"
              && LaunchpadSections.categoryKey(nil) == nil)
        check("category: no Other when everything has one",
              LaunchpadSections.byCategory([cells[0]], category: { $0.app?.category }).allSatisfy { $0.kind != .other })
    }

    // MARK: Pagination with headers

    static func validate(_ plan: LaunchpadPlan, _ sizes: [Int], _ g: LaunchpadPlan.Geometry,
                         headers: Bool) -> String? {
        let budget = (g.pageHeight ?? .infinity) + g.rowGap + 0.5
        var seenSection = Set<Int>()
        var cellsSeen = 0
        for (pageIndex, rows) in plan.pages.enumerated() {
            var used: CGFloat = 0
            for (rowIndex, row) in rows.enumerated() {
                switch row.kind {
                case .header(let continued):
                    used += g.headerHeight + g.headerGap
                    // No orphan header: a header is followed by a row of its own section,
                    // unless the section is empty.
                    let next = rows[safe: rowIndex + 1]
                    let followed: Bool
                    if case .cells = next?.kind, next?.section == row.section { followed = true } else { followed = false }
                    if sizes[row.section] > 0, !followed { return "orphan header s\(row.section) on page \(pageIndex)" }
                    if continued != seenSection.contains(row.section) {
                        return "header s\(row.section) page \(pageIndex) continued=\(continued)"
                    }
                    seenSection.insert(row.section)
                case .cells(let start, let count):
                    used += g.cellHeight + g.rowGap
                    if start != cellsSeen { return "row starts at \(start), expected \(cellsSeen)" }
                    if count < 1 || count > g.columns { return "row of \(count)" }
                    cellsSeen += count
                    // A section that started on an earlier page repeats its header first here.
                    if headers, rowIndex == 0 { return "page \(pageIndex) starts with cells, no header" }
                    if !headers { seenSection.insert(row.section) }
                }
            }
            if used > budget { return "page \(pageIndex) overflows (\(used) > \(budget))" }
        }
        if cellsSeen != sizes.reduce(0, +) { return "placed \(cellsSeen) of \(sizes.reduce(0, +)) cells" }
        return nil
    }

    static func pagination(_ check: Check) {
        // Manual: one section, no header → exactly the classic pages of columns × rows.
        let manualGeometry = geometry(columns: 4, rows: 5, gap: 14)
        let manual = LaunchpadPlan.make(sections: inputs([47], headers: false), geometry: manualGeometry)
        check("plan: manual pages are columns × rows",
              manual.pageCount == 3 && manual.pageCells == [0..<20, 20..<40, 40..<47], "\(manual.pageCells)")
        check("plan: manual pages valid", validate(manual, [47], manualGeometry, headers: false) == nil,
              validate(manual, [47], manualGeometry, headers: false) ?? "")
        let exact = LaunchpadPlan.make(sections: inputs([40], headers: false), geometry: manualGeometry)
        check("plan: a full last page adds no empty page", exact.pageCount == 2, "\(exact.pageCount)")
        let none = LaunchpadPlan.make(sections: [], geometry: manualGeometry)
        check("plan: no apps is one empty page", none.pageCount == 1 && none.cellCount == 0)

        // Orphan headers. 500 pt page, headers 30 pt, rows 100 pt: 4 rows + a header fit.
        let g = geometry()
        // Section 0 fills 4 rows (+ header = 430); section 1's header (30) fits but its first
        // row would not (430 + 30 + 100 > 500): the header must move to page 2.
        let orphan = LaunchpadPlan.make(sections: inputs([16, 3]), geometry: g)
        check("plan: header never alone at a page bottom",
              orphan.pages.first?.last?.isHeader == false && orphan.sectionPage == [0, 1],
              "\(orphan.pages.map { $0.map(\.id) })")
        // Section 0 spans pages: page 2 starts with its header marked continued.
        let span = LaunchpadPlan.make(sections: inputs([30, 2]), geometry: g)
        let second = span.pages[safe: 1]?.first
        check("plan: section over a page break repeats its header, continued",
              second?.kind == .header(continued: true) && second?.section == 0,
              "\(span.pages.map { $0.map(\.id) })")
        check("plan: first header is not continued", span.pages.first?.first?.kind == .header(continued: false))
        check("plan: page of a cell follows the break", span.page(ofCell: 15) == 0 && span.page(ofCell: 16) == 1,
              "\(span.page(ofCell: 15)) \(span.page(ofCell: 16))")

        // Exhaustive-ish: many shapes, every invariant.
        var generator = SplitMix(seed: 0x5EC7)
        var problems: [String] = []
        for trial in 0..<400 {
            let columns = Int(generator.next() % 9) + 2
            let rows = Int(generator.next() % 6) + 2
            let gap = CGFloat(generator.next() % 30)
            let sizes = (0..<Int(generator.next() % 12 + 1)).map { _ in Int(generator.next() % 40) }
            let shape = geometry(columns: columns, rows: rows, gap: gap)
            let plan = LaunchpadPlan.make(sections: inputs(sizes), geometry: shape)
            if let problem = validate(plan, sizes, shape, headers: true) {
                problems.append("#\(trial) \(sizes) c\(columns) r\(rows): \(problem)")
            }
            if plan.rowOfCell.count != sizes.reduce(0, +) { problems.append("#\(trial) rowOfCell size") }
        }
        check("plan: 400 random layouts keep every invariant", problems.isEmpty, problems.prefix(3).joined(separator: "; "))

        // Scroll: one page, headers once.
        let scroll = LaunchpadPlan.make(sections: inputs([30, 2, 9]), geometry: geometry(scroll: true))
        check("plan: scroll is one page", scroll.pageCount == 1
              && scroll.pages[0].filter(\.isHeader).count == 3
              && scroll.sectionRows.map(\.count) == [8, 1, 3], "\(scroll.sectionRows.map(\.count))")
    }

    // MARK: Keyboard

    static func keyboard(_ check: Check) {
        // 4 columns. s0: 3 cells (row 0..2), s1: 5 cells (rows 3..6, 7), s2: 2 cells (8..9).
        let plan = LaunchpadPlan.make(sections: inputs([3, 5, 2]), geometry: geometry(columns: 4, scroll: true))
        check("keys: ↓ keeps the column into the next section", plan.verticalTarget(from: 2, delta: 1) == 5,
              "\(String(describing: plan.verticalTarget(from: 2, delta: 1)))")
        check("keys: ↓ into a shorter row lands on its last cell", plan.verticalTarget(from: 6, delta: 1) == 7,
              "\(String(describing: plan.verticalTarget(from: 6, delta: 1)))")
        check("keys: ↑ crosses back over a header", plan.verticalTarget(from: 3, delta: -1) == 0
              && plan.verticalTarget(from: 8, delta: -1) == 7)
        check("keys: ↑ on the first row and ↓ on the last stop", plan.verticalTarget(from: 1, delta: -1) == nil
              && plan.verticalTarget(from: 9, delta: 1) == nil)
        check("keys: ← → follow reading order across sections",
              plan.horizontalTarget(from: 2, delta: 1) == 3 && plan.horizontalTarget(from: 3, delta: -1) == 2
              && plan.horizontalTarget(from: 9, delta: 1) == nil && plan.horizontalTarget(from: 0, delta: -1) == nil)
        check("keys: section of a cell", plan.section(ofCell: 2) == 0 && plan.section(ofCell: 7) == 1
              && plan.section(ofCell: 8) == 2)

        // Across pages: 500 pt page holds header + 4 rows; s0 has 6 rows → continues on page 2.
        let paged = LaunchpadPlan.make(sections: inputs([24]), geometry: geometry(columns: 4))
        check("keys: ↓ from the last row of a page reaches the next page",
              paged.verticalTarget(from: 13, delta: 1) == 17 && paged.page(ofCell: 17) == 1,
              "\(String(describing: paged.verticalTarget(from: 13, delta: 1))) page \(paged.page(ofCell: 17))")
        check("keys: page ranges", paged.firstCell(onPage: 1) == 16 && paged.lastCell(onPage: 0) == 15
              && paged.firstCell(onPage: 9) == 16, "\(paged.pageCells)")

        // Scroll anchors: down shows the row; up shows the row above it, or the section header
        // when it is the section's first row (so it never hides under the pinned header).
        let ids = ["s0", "s1", "s2"]
        let down = plan.scrollAnchor(for: 5, from: 2, sectionIDs: ids)
        let upInside = plan.scrollAnchor(for: 4, from: 8, sectionIDs: ids)
        let upFirst = plan.scrollAnchor(for: 0, from: 3, sectionIDs: ids)
        check("keys: scroll anchors", down?.id == "r:s1:0" && down?.top == false
              && upInside?.id == "s1" && upInside?.top == true && upFirst?.id == "s0" && upFirst?.top == true,
              "\(String(describing: down)) \(String(describing: upInside)) \(String(describing: upFirst))")
        // Rows sit at 30 (s0), 160 and 260 (s1), 390 (s2): headers are 30 pt, rows 100 pt.
        check("keys: first arrow in Scroll starts at the first row clear of the pinned header",
              plan.firstVisibleCell(atOffset: 0, headerHeight: 26) == 0
              && plan.firstVisibleCell(atOffset: 150, headerHeight: 26) == 7
              && plan.firstVisibleCell(atOffset: 5000, headerHeight: 26) == 8,
              "\(plan.cellRows.map(\.top))")
        let upFromSecondRow = plan.scrollAnchor(for: 7, from: 9, sectionIDs: ids)
        check("keys: up within a section shows the row above", upFromSecondRow?.id == "r:s1:0",
              "\(String(describing: upFromSecondRow))")
    }

    // MARK: Section index

    static func index(_ check: Check) {
        let cells = ["Apple", "Cider", "1Up", "Ωmega"].map { app($0) }
        let sections = LaunchpadSections.alphabetical(cells)
        let entries = LaunchpadIndex.entries(for: sections, arrangement: .alphabetical)
        let labels = entries.map(\.label)
        check("index: full alphabet, extra letters, # last",
              labels.first == "A" && labels.last == "#" && labels.contains("Z") && labels.contains("Ω") && entries.count == 28,
              "\(labels)")
        func target(_ label: String) -> String? {
            entries.first { $0.label == label }.flatMap { sections[safe: $0.section]?.title }
        }
        check("index: a missing letter jumps to the next section", target("B") == "C" && target("A") == "A",
              "B→\(target("B") ?? "nil")")
        check("index: letters after the last one jump to the next existing", target("Z") == "Ω" || target("Z") == "#",
              "Z→\(target("Z") ?? "nil")")
        check("index: missing letters are dimmed", entries.first { $0.label == "B" }?.exists == false
              && entries.first { $0.label == "C" }?.exists == true)
        check("index: one entry per section elsewhere",
              LaunchpadIndex.entries(for: sections, arrangement: .category).count == sections.count)

        check("scrubber: y maps to entries", LaunchpadIndex.entry(at: 0, entryHeight: 15, count: 27) == 0
              && LaunchpadIndex.entry(at: 14.9, entryHeight: 15, count: 27) == 0
              && LaunchpadIndex.entry(at: 15, entryHeight: 15, count: 27) == 1
              && LaunchpadIndex.entry(at: 400, entryHeight: 15, count: 27) == 26)
        check("scrubber: dragging past the ends clamps", LaunchpadIndex.entry(at: -40, entryHeight: 15, count: 27) == 0
              && LaunchpadIndex.entry(at: 9999, entryHeight: 15, count: 27) == 26
              && LaunchpadIndex.entry(at: 10, entryHeight: 15, count: 0) == nil)
        check("scrubber: entries shrink to fit", LaunchpadIndex.entryHeight(count: 27, available: 270, preferred: 15) == 10
              && LaunchpadIndex.entryHeight(count: 5, available: 600, preferred: 15) == 15)
    }

    // MARK: Groups

    static func groups(_ check: Check) {
        var list = [LaunchpadGroup(id: "g1", name: "Work"), LaunchpadGroup(id: "g2", name: "Play")]
        list = LaunchpadGroups.assign("com.a", to: "g1", in: list)
        list = LaunchpadGroups.assign("com.b", to: "g1", in: list)
        list = LaunchpadGroups.assign("com.a", to: "g2", in: list)
        check("groups: an app is in one group at a time", list[0].apps == ["com.b"] && list[1].apps == ["com.a"])
        check("groups: lookup", LaunchpadGroups.groupID(of: "com.a", in: list) == "g2"
              && LaunchpadGroups.groupID(of: "com.z", in: list) == nil)
        let out = LaunchpadGroups.assign("com.b", to: nil, in: list)
        check("groups: unassign", out[0].apps.isEmpty)
        let moved = LaunchpadGroups.move("g2", by: -1, in: list)
        check("groups: reorder", moved.map(\.id) == ["g2", "g1"] && LaunchpadGroups.move("g2", by: 5, in: list) == list)

        // Sections: groups in order (empty ones too), Ungrouped last.
        let cells = [app("Alpha", id: "com.a"), app("Beta", id: "com.b"), app("Gamma", id: "com.c")]
        let withEmpty = list + [LaunchpadGroup(id: "g3", name: "Empty")]
        let sections = LaunchpadSections.byGroup(cells, groups: withEmpty)
        check("groups: sections", sections.map(\.id) == ["group:g1", "group:g2", "group:g3", "ungrouped"]
              && sections.last?.cells.map(\.id) == ["com.c"] && sections[2].cells.isEmpty, "\(sections.map(\.id))")
        check("groups: drops accepted on groups and Ungrouped only",
              sections.allSatisfy(\.acceptsAppDrop) && !LaunchpadSections.alphabetical(cells).contains(where: \.acceptsAppDrop))

        // Persistence: the layout file round-trips groups by bundle id.
        let layout = LaunchpadLayout(version: 1, items: [.app("com.a"), .app("com.b"), .app("com.c")],
                                     hidden: ["com.h"], groups: list)
        do {
            let data = try JSONEncoder().encode(layout)
            let back = try JSONDecoder().decode(LaunchpadLayout.self, from: data)
            check("groups: layout round-trip", back.groups == list && back.items == layout.items && back.hidden == ["com.h"],
                  "\(back.groups)")
            let text = String(data: data, encoding: .utf8) ?? ""
            check("groups: saved by bundle id", text.contains("\"com.a\"") && text.contains("\"groups\""))
        } catch {
            check("groups: layout round-trip", false, "\(error)")
        }
        let old = #"{"version":1,"items":[{"kind":"app","bundleID":"com.a"}],"hidden":[]}"#
        let legacy = try? JSONDecoder().decode(LaunchpadLayout.self, from: Data(old.utf8))
        check("groups: a layout without groups loads", legacy?.groups == [] && legacy?.items.count == 1)
        let messy = #"{"version":1,"items":[],"hidden":[],"groups":[{"id":"x","name":"  ","apps":["a","a","b"]},{"id":"y","name":"Y","apps":["b","c"]},{"id":"x","name":"dup"}]}"#
        let cleaned = (try? JSONDecoder().decode(LaunchpadLayout.self, from: Data(messy.utf8)))?.groups ?? []
        check("groups: load normalizes duplicates and blank names",
              cleaned.map(\.id) == ["x", "y"] && cleaned[0].apps == ["a", "b"] && cleaned[1].apps == ["c"]
              && !cleaned[0].name.trimmingCharacters(in: .whitespaces).isEmpty, "\(cleaned)")
    }
}

/// Deterministic numbers for the randomized plan checks.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
