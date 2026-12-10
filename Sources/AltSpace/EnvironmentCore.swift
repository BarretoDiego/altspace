// SPDX-License-Identifier: GPL-3.0-or-later
// AltSpace — Environments: pure core (no AppKit, no AX, no WindowServer).
//
// Everything that decides *what* to do lives here so it can be tested without a screen:
//   • display fingerprint matching (exact / same displays / same models / partial / none)
//   • relative-frame mapping and snap-slot detection/rebuild (portrait aware)
//   • Space resolution (persistent Space uuid first, then display + position)
//   • window identification (bundle id + title pattern + index fallback)
//   • the apply plan (Spaces to add, metadata, apps to launch, per-window targets)
// Run `EnvironmentCore.selfTest()` (lead wires `--environments-selftest`).

import Foundation
import CoreGraphics

// MARK: - Live inputs (what the platform layer reads)

/// A Space as it exists now. `position` is the 1-based index among the display's *desktops*
/// (fullscreen Spaces are skipped), the same numbering environments store.
struct LiveSpace: Equatable, Hashable {
    var id: CGSSpaceID
    var uuid: String
    var displayUUID: String
    var position: Int
    var isFullscreen: Bool
    /// `SpaceRef.key`, for writing metadata through `Store`.
    var key: String
}

struct LiveWindow: Equatable {
    var id: CGWindowID
    var pid: pid_t
    var bundleID: String
    var appName: String
    var title: String
    /// Global Quartz.
    var frame: CGRect
    var spaceIDs: [CGSSpaceID]
}

struct LiveTopology: Equatable {
    var displays: [DisplayDescriptor]
    var spaces: [LiveSpace]
    /// The Space each display shows right now.
    var currentSpaceIDs: Set<CGSSpaceID> = []

    func desktops(on displayUUID: String) -> [LiveSpace] {
        spaces.filter { $0.displayUUID == displayUUID && !$0.isFullscreen }.sorted { $0.position < $1.position }
    }

    func display(_ uuid: String) -> DisplayDescriptor? { displays.first { $0.uuid == uuid } }

    func space(id: CGSSpaceID) -> LiveSpace? { spaces.first { $0.id == id } }
}

// MARK: - Match quality

enum MatchQuality: Int, Comparable, Codable, CaseIterable {
    /// No saved display is connected.
    case none = 0
    /// Some saved displays are connected, some are missing (or extra displays are connected).
    case partial = 1
    /// Same number of displays, same models, at least one is a different unit (another desk).
    case sameModels = 2
    /// The very same displays, but arranged, scaled or rotated differently.
    case sameDisplays = 3
    /// Same displays, same arrangement, same resolution, same rotation.
    case exact = 4

    static func < (lhs: MatchQuality, rhs: MatchQuality) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Automatic apply (and the "ask" banner) only for configurations that are the environment's
    /// own monitors — never for a partial match.
    var allowsAutomaticApply: Bool { self >= .sameModels }

    var label: String {
        switch self {
        case .none: return String(localized: "Not connected")
        case .partial: return String(localized: "Some monitors missing")
        case .sameModels: return String(localized: "Same monitor models")
        case .sameDisplays: return String(localized: "Same monitors, different arrangement")
        case .exact: return String(localized: "Exact match")
        }
    }

    var shortLabel: String {
        switch self {
        case .none: return String(localized: "Not connected")
        case .partial: return String(localized: "Partial")
        case .sameModels: return String(localized: "Same models")
        case .sameDisplays: return String(localized: "Rearranged")
        case .exact: return String(localized: "Matches")
        }
    }
}

struct DisplayMatch: Equatable {
    var quality: MatchQuality
    /// Saved display uuid → current display uuid.
    var mapping: [String: String]
    /// Saved displays with no counterpart now.
    var missing: [String]
    /// Current displays no saved display claimed.
    var extra: [String]
    /// 0…1+, for ranking environments of the same quality.
    var score: Double

    static let none = DisplayMatch(quality: .none, mapping: [:], missing: [], extra: [], score: 0)
}

// MARK: - Placement outcomes

enum SkipReason: String, Codable, Equatable {
    case disabled
    case appNotRunning
    case noMatchingWindow
    case spaceGone
    case displayMissing
    case moveRefused
    case frameRefused
    case fullscreen
    /// The environment was deleted or edited while the apply was running.
    case cancelled

    var label: String {
        switch self {
        case .disabled: return String(localized: "turned off in the environment")
        case .appNotRunning: return String(localized: "app not running")
        case .noMatchingWindow: return String(localized: "no matching window")
        case .spaceGone: return String(localized: "Space gone")
        case .displayMissing: return String(localized: "display not connected")
        case .moveRefused: return String(localized: "move refused")
        case .frameRefused: return String(localized: "frame refused")
        case .fullscreen: return String(localized: "window is fullscreen")
        case .cancelled: return String(localized: "apply discarded")
        }
    }
}

enum PlacementOutcome: Equatable {
    case placed
    case alreadyThere
    /// Needs the person to visit a Space (an AX write on a hidden Space, or a move that would
    /// need a drag). Done automatically when they land there.
    case pendingVisit(String)
    /// The display is not connected; placed when it comes back (automatic apply on reconnect).
    case pendingDisplay
    case skipped(SkipReason)

    var isSuccess: Bool { self == .placed || self == .alreadyThere }
    var isPending: Bool {
        switch self {
        case .pendingVisit, .pendingDisplay: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .placed: return String(localized: "placed")
        case .alreadyThere: return String(localized: "already in place")
        case .pendingVisit(let why): return String(localized: "pending — \(why)")
        case .pendingDisplay: return String(localized: "pending — display not connected")
        case .skipped(let reason): return String(localized: "skipped — \(reason.label)")
        }
    }
}

enum DisplayTarget: Equatable {
    case mapped(String)
    case fallback(String)
    case pending

    var uuid: String? {
        switch self {
        case .mapped(let id), .fallback(let id): return id
        case .pending: return nil
        }
    }
}

struct PlannedPlacement: Equatable {
    var placement: WindowPlacement
    var savedDisplayUUID: String
    var savedPosition: Int
    var target: DisplayTarget
    var targetSpace: LiveSpace?
    var targetFrame: CGRect?
    var window: LiveWindow?
    /// Decided at planning time (skips, pending display, already there). Nil = act on it.
    var decided: PlacementOutcome?

    var needsMove: Bool {
        guard decided == nil, let window, let targetSpace else { return false }
        return !window.spaceIDs.contains(targetSpace.id)
    }

    var needsFrame: Bool {
        guard decided == nil, let window, let targetFrame else { return false }
        return EnvironmentCore.distance(window.frame, targetFrame) >= EnvironmentCore.frameTolerance
    }
}

struct SpaceMetaWrite: Equatable {
    var space: LiveSpace
    var meta: EnvironmentSpace
}

struct ApplyPlan: Equatable {
    var match: DisplayMatch
    /// Current display uuid → number of desktops to add.
    var spacesToCreate: [String: Int]
    var metadata: [SpaceMetaWrite]
    var appsToLaunch: [LaunchApp]
    var placements: [PlannedPlacement]
}

// MARK: - Core

enum EnvironmentCore {

    /// Frames closer than this (sum of |Δ| over x, y, w, h) count as "already there".
    static let frameTolerance: CGFloat = 4
    /// Smallest size a mapped (non-snapped) window shrinks to, unless the screen is smaller.
    static let minimumMappedSize = CGSize(width: 480, height: 320)

    // MARK: Display matching

    /// How strongly two descriptors are "the same display": 100 same uuid, 95 same vendor+model+
    /// serial, 60–65 same model, 55 both built-in panels, 0 otherwise.
    static func identityScore(_ saved: DisplayDescriptor, _ current: DisplayDescriptor) -> Int {
        if !saved.uuid.isEmpty, saved.uuid == current.uuid { return 100 }
        if saved.hasHardwareIdentity, current.hasHardwareIdentity,
           saved.vendor == current.vendor, saved.model == current.model {
            if saved.serial != 0, saved.serial == current.serial { return 95 }
            let samePanel = saved.pixelWidth > 0 && saved.pixelWidth == current.pixelWidth
                && saved.pixelHeight == current.pixelHeight
            return samePanel ? 65 : 60
        }
        if saved.isBuiltin, current.isBuiltin { return 55 }
        return 0
    }

    static func match(saved: [DisplayDescriptor], current: [DisplayDescriptor]) -> DisplayMatch {
        guard !saved.isEmpty, !current.isEmpty else { return .none }
        var pairs: [(saved: Int, current: Int, score: Int)] = []
        for (i, s) in saved.enumerated() {
            for (j, c) in current.enumerated() {
                let score = identityScore(s, c)
                if score >= 55 { pairs.append((i, j, score)) }
            }
        }
        // Greedy by score; ties keep the saved order, then prefer the same main-ness.
        pairs.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            let lhsMain = saved[$0.saved].isMain == current[$0.current].isMain
            let rhsMain = saved[$1.saved].isMain == current[$1.current].isMain
            if lhsMain != rhsMain { return lhsMain }
            return ($0.saved, $0.current) < ($1.saved, $1.current)
        }
        var usedSaved = Set<Int>()
        var usedCurrent = Set<Int>()
        var mapping: [String: String] = [:]
        var scores: [Int] = []
        for pair in pairs where !usedSaved.contains(pair.saved) && !usedCurrent.contains(pair.current) {
            usedSaved.insert(pair.saved)
            usedCurrent.insert(pair.current)
            mapping[saved[pair.saved].uuid] = current[pair.current].uuid
            scores.append(pair.score)
        }
        guard !mapping.isEmpty else { return .none }

        let missing = saved.indices.filter { !usedSaved.contains($0) }.map { saved[$0].uuid }
        let extra = current.indices.filter { !usedCurrent.contains($0) }.map { current[$0].uuid }
        let total = Double(scores.reduce(0, +)) / (100 * Double(max(saved.count, current.count)))

        let quality: MatchQuality
        var bonus = 0.0
        if !missing.isEmpty || !extra.isEmpty {
            quality = .partial
        } else if scores.allSatisfy({ $0 >= 95 }) {
            if arrangementMatches(saved: saved, current: current, mapping: mapping) {
                quality = .exact
                bonus = 0.1
            } else {
                quality = .sameDisplays
            }
        } else {
            quality = .sameModels
            if arrangementMatches(saved: saved, current: current, mapping: mapping) { bonus = 0.05 }
        }
        return DisplayMatch(quality: quality, mapping: mapping, missing: missing, extra: extra, score: total + bonus)
    }

    /// Same relative origins (anchored on the saved main display), same point sizes, same
    /// rotation and scale, and the main display is still the main display.
    static func arrangementMatches(saved: [DisplayDescriptor], current: [DisplayDescriptor],
                                   mapping: [String: String]) -> Bool {
        let currentByUUID = Dictionary(current.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        guard let anchorSaved = saved.first(where: { $0.isMain && mapping[$0.uuid] != nil })
                ?? saved.first(where: { mapping[$0.uuid] != nil }),
              let anchorCurrent = mapping[anchorSaved.uuid].flatMap({ currentByUUID[$0] }) else { return false }
        if anchorSaved.isMain != anchorCurrent.isMain { return false }
        for s in saved {
            guard let c = mapping[s.uuid].flatMap({ currentByUUID[$0] }) else { return false }
            let relS = CGPoint(x: s.frame.minX - anchorSaved.frame.minX, y: s.frame.minY - anchorSaved.frame.minY)
            let relC = CGPoint(x: c.frame.minX - anchorCurrent.frame.minX, y: c.frame.minY - anchorCurrent.frame.minY)
            if abs(relS.x - relC.x) > 2 || abs(relS.y - relC.y) > 2 { return false }
            if abs(s.frame.width - c.frame.width) > 2 || abs(s.frame.height - c.frame.height) > 2 { return false }
            if abs(s.rotation - c.rotation) > 0.5 { return false }
            if abs(s.scale - c.scale) > 0.01 { return false }
        }
        return true
    }

    /// The environment that fits the current monitors best: quality, then score, then the one
    /// applied most recently.
    static func best(_ candidates: [(id: String, displays: [DisplayDescriptor], lastApplied: Date?)],
                     current: [DisplayDescriptor]) -> (id: String, match: DisplayMatch)? {
        let scored = candidates.map { ($0.id, match(saved: $0.displays, current: current), $0.lastApplied ?? .distantPast) }
            .filter { $0.1.quality > .none }
        let best = scored.max { lhs, rhs in
            if lhs.1.quality != rhs.1.quality { return lhs.1.quality < rhs.1.quality }
            if abs(lhs.1.score - rhs.1.score) > 1e-9 { return lhs.1.score < rhs.1.score }
            return lhs.2 < rhs.2
        }
        return best.map { ($0.0, $0.1) }
    }

    // MARK: Frames

    static func relative(_ frame: CGRect, in visible: CGRect) -> CGRect {
        guard visible.width > 0, visible.height > 0 else { return .zero }
        return CGRect(x: (frame.minX - visible.minX) / visible.width,
                      y: (frame.minY - visible.minY) / visible.height,
                      width: frame.width / visible.width,
                      height: frame.height / visible.height)
    }

    static func absolute(_ relative: CGRect, in visible: CGRect) -> CGRect {
        CGRect(x: visible.minX + relative.minX * visible.width,
               y: visible.minY + relative.minY * visible.height,
               width: relative.width * visible.width,
               height: relative.height * visible.height)
    }

    static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }

    static func rounded(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(), width: rect.width.rounded(), height: rect.height.rounded())
    }

    /// Shrinks to fit and slides inside `bounds`.
    static func keepInside(_ rect: CGRect, _ bounds: CGRect) -> CGRect {
        let width = min(rect.width, bounds.width)
        let height = min(rect.height, bounds.height)
        let x = min(max(rect.minX, bounds.minX), bounds.maxX - width)
        let y = min(max(rect.minY, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Where a saved window goes on `target`:
    /// 1. a snap slot re-snaps on the new screen (portrait aware);
    /// 2. a visible frame of the same size keeps the exact offset (only the arrangement moved);
    /// 3. otherwise the relative frame is scaled, never below `minimumMappedSize` (or the
    ///    window's own size if smaller), and kept on screen.
    static func mapFrame(_ placement: WindowPlacement, savedDisplay: DisplayDescriptor?,
                         target: DisplayDescriptor) -> CGRect {
        let visible = target.visibleFrame
        if let slot = placement.snapSlot, let rect = slotRect(slot, in: visible) {
            return rounded(rect)
        }
        if let saved = savedDisplay, !saved.approximate,
           abs(saved.visibleFrame.width - visible.width) <= 2, abs(saved.visibleFrame.height - visible.height) <= 2 {
            let moved = placement.frame.offsetBy(dx: visible.minX - saved.visibleFrame.minX,
                                                 dy: visible.minY - saved.visibleFrame.minY)
            return rounded(keepInside(moved, visible))
        }
        var relative = placement.relative
        if relative.width <= 0 || relative.height <= 0, let saved = savedDisplay {
            relative = self.relative(placement.frame, in: saved.visibleFrame)
        }
        var rect = absolute(relative, in: visible)
        let floorWidth = min(placement.frame.width, minimumMappedSize.width)
        let floorHeight = min(placement.frame.height, minimumMappedSize.height)
        if rect.width < floorWidth {
            rect = CGRect(x: rect.midX - floorWidth / 2, y: rect.minY, width: floorWidth, height: rect.height)
        }
        if rect.height < floorHeight {
            rect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: floorHeight)
        }
        return rounded(keepInside(rect, visible))
    }

    // MARK: Snap slots
    //
    // Names are `SnapAction` raw values so the platform layer can re-snap through the snap
    // module (honouring its gaps). The fractions below are the gap-free tiles, used for detection
    // and as the fallback when the snap module is unavailable.

    static let slotOrder: [String] = [
        "maximize",
        "leftHalf", "rightHalf", "topHalf", "bottomHalf",
        "topLeft", "topRight", "bottomLeft", "bottomRight",
        "firstThird", "centerThird", "lastThird", "firstTwoThirds", "lastTwoThirds",
        "firstFourth", "secondFourth", "thirdFourth", "lastFourth", "firstThreeFourths", "lastThreeFourths",
        "centerHalf",
    ]

    private static let third: CGFloat = 1.0 / 3.0

    /// Landscape tile fractions.
    static func slotFractions(_ name: String) -> CGRect? {
        switch name {
        case "maximize": return CGRect(x: 0, y: 0, width: 1, height: 1)
        case "leftHalf": return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case "rightHalf": return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case "centerHalf": return CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        case "topHalf": return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case "bottomHalf": return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case "topLeft": return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case "topRight": return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case "bottomLeft": return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case "bottomRight": return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case "firstThird": return CGRect(x: 0, y: 0, width: third, height: 1)
        case "centerThird": return CGRect(x: third, y: 0, width: third, height: 1)
        case "lastThird": return CGRect(x: 2 * third, y: 0, width: third, height: 1)
        case "firstTwoThirds": return CGRect(x: 0, y: 0, width: 2 * third, height: 1)
        case "lastTwoThirds": return CGRect(x: third, y: 0, width: 2 * third, height: 1)
        case "firstFourth": return CGRect(x: 0, y: 0, width: 0.25, height: 1)
        case "secondFourth": return CGRect(x: 0.25, y: 0, width: 0.25, height: 1)
        case "thirdFourth": return CGRect(x: 0.5, y: 0, width: 0.25, height: 1)
        case "lastFourth": return CGRect(x: 0.75, y: 0, width: 0.25, height: 1)
        case "firstThreeFourths": return CGRect(x: 0, y: 0, width: 0.75, height: 1)
        case "lastThreeFourths": return CGRect(x: 0.25, y: 0, width: 0.75, height: 1)
        default: return nil
        }
    }

    /// On a portrait screen, columns (thirds, fourths, center half) become rows, as the snap
    /// module does.
    static func slotFractions(_ name: String, portrait: Bool) -> CGRect? {
        guard let tile = slotFractions(name) else { return nil }
        guard portrait else { return tile }
        let columnar = name.contains("Third") || name.contains("Fourth") || name == "centerHalf"
        return columnar ? CGRect(x: 0, y: tile.minX, width: 1, height: tile.width) : tile
    }

    static func slotRect(_ name: String, in visible: CGRect) -> CGRect? {
        slotFractions(name, portrait: visible.height > visible.width).map { absolute($0, in: visible) }
    }

    /// The snap slot `frame` sits on, within max(10 pt, 1.2 %) per edge (absorbs snap gaps and
    /// apps that round their size to a character grid).
    static func detectSlot(_ frame: CGRect, in visible: CGRect) -> String? {
        guard visible.width > 0, visible.height > 0 else { return nil }
        let toleranceX = max(10, visible.width * 0.012)
        let toleranceY = max(10, visible.height * 0.012)
        for name in slotOrder {
            guard let rect = slotRect(name, in: visible) else { continue }
            if abs(rect.minX - frame.minX) <= toleranceX, abs(rect.maxX - frame.maxX) <= toleranceX,
               abs(rect.minY - frame.minY) <= toleranceY, abs(rect.maxY - frame.maxY) <= toleranceY {
                return name
            }
        }
        return nil
    }

    // MARK: Displays and Spaces

    /// Where windows of saved display `savedUUID` go now. Mapped displays map; a missing one
    /// stays pending on automatic applies (they run again when the display returns, and moving
    /// windows onto another monitor would wreck that monitor's own arrangement), and on manual
    /// applies falls back to the current display whose saved neighbour was closest to it (the
    /// person asked for the environment now; relative frames keep it sensible).
    static func target(for savedUUID: String, saved: [DisplayDescriptor], current: [DisplayDescriptor],
                       match: DisplayMatch, allowFallback: Bool) -> DisplayTarget {
        if let mapped = match.mapping[savedUUID] { return .mapped(mapped) }
        guard allowFallback, !current.isEmpty else { return .pending }
        let missing = saved.first { $0.uuid == savedUUID }
        if let missing {
            let center = CGPoint(x: missing.frame.midX, y: missing.frame.midY)
            let neighbour = saved
                .filter { match.mapping[$0.uuid] != nil }
                .min { hypot($0.frame.midX - center.x, $0.frame.midY - center.y)
                    < hypot($1.frame.midX - center.x, $1.frame.midY - center.y) }
            if let neighbour, let uuid = match.mapping[neighbour.uuid] { return .fallback(uuid) }
        }
        let main = current.first { $0.isMain } ?? current[0]
        return .fallback(main.uuid)
    }

    /// The live Space for a saved Space on `displayUUID`: the same Space uuid if it is still on
    /// that display, else the desktop at the same position.
    static func resolveSpace(_ space: EnvironmentSpace, on displayUUID: String, topology: LiveTopology) -> LiveSpace? {
        let row = topology.desktops(on: displayUUID)
        if !space.spaceUUID.isEmpty, let same = row.first(where: { $0.uuid == space.spaceUUID }) { return same }
        return row.first { $0.position == space.position }
    }

    // MARK: Windows

    static func normalized(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A title without digits and with collapsed whitespace: unread counters and clocks drift.
    static func stem(_ normalizedTitle: String) -> String {
        normalizedTitle.unicodeScalars.filter { !CharacterSet.decimalDigits.contains($0) }
            .map(String.init).joined()
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func titleMatches(_ match: TitleMatch, _ title: String) -> Bool {
        let wanted = normalized(match.value)
        let have = normalized(title)
        switch match.kind {
        case .any: return true
        case .exact: return have == wanted
        case .contains: return wanted.isEmpty || have.contains(wanted)
        case .prefix: return have.hasPrefix(wanted)
        case .regex:
            guard let regex = try? NSRegularExpression(pattern: match.value, options: [.caseInsensitive]) else { return false }
            return regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
        }
    }

    /// A placement waiting for a live window, with the Space it is headed for (preferred when
    /// choosing between equal candidates: a window already there should not be swapped).
    struct WindowRequest {
        var placement: WindowPlacement
        var targetSpaceID: CGSSpaceID?
        var targetFrame: CGRect?
    }

    /// Placement id → live window. Per bundle id: title pattern matches first (exact patterns
    /// before loose ones), then a loose "title contains" pass for exact patterns whose title
    /// drifted, then the index fallback in `windowIndex` order. Every pass breaks ties by
    /// "already on the target Space" and frame distance, so duplicates ("New Tab" ×2) land on
    /// two different windows.
    static func assignWindows(_ requests: [WindowRequest], live: [LiveWindow]) -> [String: CGWindowID] {
        var result: [String: CGWindowID] = [:]
        var claimed = Set<CGWindowID>()
        let byBundle = Dictionary(grouping: requests.filter { $0.placement.enabled }, by: { $0.placement.bundleID })

        func cost(_ request: WindowRequest, _ window: LiveWindow) -> CGFloat {
            var value: CGFloat = 0
            if let space = request.targetSpaceID, !window.spaceIDs.contains(space) { value += 100_000 }
            value += distance(request.targetFrame ?? request.placement.frame, window.frame)
            return value
        }

        func pick(_ request: WindowRequest, among candidates: [LiveWindow]) -> LiveWindow? {
            candidates.filter { !claimed.contains($0.id) }.min { cost(request, $0) < cost(request, $1) }
        }

        for bundle in byBundle.keys.sorted() {
            let windows = live.filter { $0.bundleID == bundle }.sorted { $0.id < $1.id }
            let specificity: (TitleMatch.Kind) -> Int = {
                switch $0 { case .exact: return 0; case .prefix: return 1; case .regex: return 2; case .contains: return 3; case .any: return 4 }
            }
            let ordered = (byBundle[bundle] ?? []).sorted {
                let a = specificity($0.placement.titleMatch.kind), b = specificity($1.placement.titleMatch.kind)
                return a != b ? a < b : $0.placement.windowIndex < $1.placement.windowIndex
            }
            // Pass 1: the pattern itself.
            for request in ordered where request.placement.titleMatch.kind != .any {
                let candidates = windows.filter { titleMatches(request.placement.titleMatch, $0.title) }
                if let window = pick(request, among: candidates) {
                    result[request.placement.id] = window.id
                    claimed.insert(window.id)
                }
            }
            // Pass 2: an exact title that drifted ("Inbox (3)" → "Inbox (5)", "main.swift" →
            // "main.swift — AltSpace"): same title without its digits, or one contains the other.
            for request in ordered where result[request.placement.id] == nil && request.placement.titleMatch.kind == .exact {
                let wanted = normalized(request.placement.titleMatch.value)
                let wantedStem = stem(wanted)
                guard wanted.count >= 3 else { continue }
                let candidates = windows.filter {
                    let title = normalized($0.title)
                    guard !title.isEmpty else { return false }
                    return title.contains(wanted) || wanted.contains(title) || (!wantedStem.isEmpty && stem(title) == wantedStem)
                }
                if let window = pick(request, among: candidates) {
                    result[request.placement.id] = window.id
                    claimed.insert(window.id)
                }
            }
            // Pass 3: index fallback (and "any window of the app").
            let rest = ordered
                .filter { result[$0.placement.id] == nil && ($0.placement.fallbackToIndex || $0.placement.titleMatch.kind == .any) }
                .sorted { $0.placement.windowIndex < $1.placement.windowIndex }
            for request in rest {
                if let window = pick(request, among: windows) {
                    result[request.placement.id] = window.id
                    claimed.insert(window.id)
                }
            }
        }
        return result
    }

    // MARK: Plan

    /// Everything an apply would do, decided from plain data. The runtime executes it in order:
    /// add Spaces → metadata → launch apps (then re-plan with the new windows) → placements.
    static func plan(_ environment: EnvironmentSetup, topology: LiveTopology, windows: [LiveWindow],
                     runningBundleIDs: Set<String>, allowFallback: Bool) -> ApplyPlan {
        let saved = environment.fingerprint
        let match = self.match(saved: saved, current: topology.displays)

        var spacesToCreate: [String: Int] = [:]
        var metadata: [SpaceMetaWrite] = []
        var drafts: [PlannedPlacement] = []
        var requests: [WindowRequest] = []

        for display in environment.displays {
            let target = self.target(for: display.descriptor.uuid, saved: saved, current: topology.displays,
                                     match: match, allowFallback: allowFallback)
            let currentDisplay = target.uuid.flatMap { topology.display($0) }

            if case .mapped(let uuid) = target {
                let wanted = display.spaces.map(\.position).max() ?? 0
                let have = topology.desktops(on: uuid).count
                if wanted > have { spacesToCreate[uuid] = wanted - have }
            }

            for space in display.spaces {
                var live: LiveSpace?
                if let uuid = target.uuid {
                    live = resolveSpace(space, on: uuid, topology: topology)
                    if live == nil, case .fallback = target { live = topology.desktops(on: uuid).last }
                }
                if case .mapped = target, let live, space.hasMetadata {
                    metadata.append(SpaceMetaWrite(space: live, meta: space))
                }
                for placement in space.windows {
                    var draft = PlannedPlacement(placement: placement, savedDisplayUUID: display.descriptor.uuid,
                                                 savedPosition: space.position, target: target,
                                                 targetSpace: live, targetFrame: nil, window: nil, decided: nil)
                    if let currentDisplay {
                        draft.targetFrame = mapFrame(placement, savedDisplay: display.descriptor, target: currentDisplay)
                    }
                    if !placement.enabled {
                        draft.decided = .skipped(.disabled)
                    } else if target == .pending {
                        draft.decided = .pendingDisplay
                    } else if live == nil {
                        draft.decided = .skipped(.spaceGone)
                    } else if !runningBundleIDs.contains(placement.bundleID) {
                        draft.decided = .skipped(.appNotRunning)
                    }
                    if draft.decided == nil {
                        requests.append(WindowRequest(placement: placement, targetSpaceID: live?.id,
                                                      targetFrame: draft.targetFrame))
                    }
                    drafts.append(draft)
                }
            }
        }

        let assigned = assignWindows(requests, live: windows)
        let windowsByID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for index in drafts.indices where drafts[index].decided == nil {
            guard let id = assigned[drafts[index].placement.id], let window = windowsByID[id] else {
                drafts[index].decided = .skipped(.noMatchingWindow)
                continue
            }
            drafts[index].window = window
            if !drafts[index].needsMove && !drafts[index].needsFrame {
                drafts[index].decided = .alreadyThere
            }
        }

        let apps = environment.apps.filter { !runningBundleIDs.contains($0.bundleID) }
        return ApplyPlan(match: match, spacesToCreate: spacesToCreate, metadata: metadata,
                         appsToLaunch: apps, placements: drafts)
    }

    /// Default display order for capture/migration: main first, then left→right.
    static func sortedForCapture(_ displays: [DisplayDescriptor]) -> [DisplayDescriptor] {
        displays.sorted {
            if $0.isMain != $1.isMain { return $0.isMain }
            return $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY
        }
    }
}

// MARK: - Migration of old per-arrangement layouts

/// One entry of an old `WindowLayout` file, as plain data.
struct LegacyLayoutEntry: Equatable {
    var spaceKey: String
    var positionKey: String?
    var bundleID: String
    var title: String
    var frame: CGRect
}

enum EnvironmentMigration {

    /// "displayUUID#3" → ("displayUUID", 3).
    static func parsePositional(_ key: String) -> (display: String, position: Int)? {
        guard let hash = key.lastIndex(of: "#"), let number = Int(key[key.index(after: hash)...]) else { return nil }
        let display = String(key[..<hash])
        return display.isEmpty ? nil : (display, number)
    }

    /// Rebuilds an environment from an old snapshot. Displays connected now get their full
    /// descriptor; the others are estimated from their windows (`approximate`) and refreshed by
    /// "Update from current" the next time they are connected. Migrated environments start as
    /// `.never`: the layout keeper keeps restoring those snapshots exactly as before until the
    /// person opts the environment into automatic apply.
    static func environment(name: String, savedAt: Date, entries: [LegacyLayoutEntry], source: String,
                            displays current: [DisplayDescriptor], spaces: [LiveSpace],
                            meta: (LiveSpace) -> (name: String?, symbol: String?, color: String?, note: String?)?) -> EnvironmentSetup? {
        guard !entries.isEmpty else { return nil }
        struct Slot: Hashable { var display: String; var position: Int }
        var bySlot: [Slot: [LegacyLayoutEntry]] = [:]
        var slotUUID: [Slot: String] = [:]

        for entry in entries {
            var slot: Slot?
            if entry.spaceKey.hasPrefix("space:") {
                let uuid = String(entry.spaceKey.dropFirst("space:".count))
                if let live = spaces.first(where: { $0.uuid == uuid }) {
                    slot = Slot(display: live.displayUUID, position: live.position)
                    slotUUID[slot!] = uuid
                } else if let positional = entry.positionKey.flatMap(parsePositional) {
                    slot = Slot(display: positional.display, position: positional.position)
                    slotUUID[slot!] = uuid
                }
            } else if let positional = parsePositional(entry.spaceKey) ?? entry.positionKey.flatMap(parsePositional) {
                slot = Slot(display: positional.display, position: positional.position)
            }
            if slot == nil {
                let center = CGPoint(x: entry.frame.midX, y: entry.frame.midY)
                let display = current.first { $0.frame.contains(center) } ?? current.first { $0.isMain } ?? current.first
                guard let display else { continue }
                slot = Slot(display: display.uuid, position: 1)
            }
            bySlot[slot!, default: []].append(entry)
        }

        var result: [EnvironmentDisplay] = []
        for displayUUID in Set(bySlot.keys.map(\.display)) {
            let slots = bySlot.keys.filter { $0.display == displayUUID }.sorted { $0.position < $1.position }
            let descriptor: DisplayDescriptor
            if let connected = current.first(where: { $0.uuid == displayUUID }) {
                descriptor = connected
            } else {
                let frames = slots.flatMap { bySlot[$0] ?? [] }.map(\.frame)
                let union = frames.dropFirst().reduce(frames[0]) { $0.union($1) }
                let shortID = String(displayUUID.prefix(4))
                descriptor = DisplayDescriptor(uuid: displayUUID, name: String(localized: "Display \(shortID)"),
                                               frame: union, visibleFrame: union, approximate: true)
            }
            var environmentSpaces: [EnvironmentSpace] = []
            for slot in slots {
                let live = spaces.first { $0.displayUUID == displayUUID && $0.position == slot.position }
                let stored = live.flatMap(meta)
                var windowIndex: [String: Int] = [:]
                let placements = (bySlot[slot] ?? []).map { entry -> WindowPlacement in
                    let index = windowIndex[entry.bundleID, default: 0]
                    windowIndex[entry.bundleID] = index + 1
                    let visible = descriptor.visibleFrame
                    return WindowPlacement(bundleID: entry.bundleID,
                                           appName: entry.bundleID.split(separator: ".").last.map(String.init) ?? entry.bundleID,
                                           title: entry.title, windowIndex: index, frame: entry.frame,
                                           relative: EnvironmentCore.relative(entry.frame, in: visible),
                                           snapSlot: descriptor.approximate ? nil : EnvironmentCore.detectSlot(entry.frame, in: visible))
                }
                environmentSpaces.append(EnvironmentSpace(position: slot.position,
                                                          spaceUUID: slotUUID[slot] ?? live?.uuid ?? "",
                                                          name: stored?.name, symbol: stored?.symbol,
                                                          color: stored?.color, note: stored?.note,
                                                          windows: placements))
            }
            result.append(EnvironmentDisplay(descriptor: descriptor, spaces: environmentSpaces))
        }
        let order = EnvironmentCore.sortedForCapture(result.map(\.descriptor)).map(\.uuid)
        result.sort { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
        return EnvironmentSetup(name: name, icon: "display.2", createdAt: savedAt, updatedAt: savedAt,
                                displays: result, applyMode: .never, source: source)
    }
}

// MARK: - Self test

// MARK: - Duplicates of migrated environments (pure)

/// Old layout snapshots used to be migrated again on every launch, and the keeper's snapshot
/// name changed with the number of Spaces, so the same monitors ended up as "Monitor setup 2",
/// "3" and "4". This decides which of those are plain repeats.
enum EnvironmentConsolidation {
    /// The monitors an environment is for: each display by hardware identity (or uuid when the
    /// identity is unknown) and its frame, order-independent.
    static func displayKey(_ environment: EnvironmentSetup) -> String {
        environment.fingerprint.map { d -> String in
            let identity = d.hasHardwareIdentity ? "\(d.vendor)-\(d.model)-\(d.serial)" : d.uuid
            let f = d.frame
            return "\(identity)@\(Int(f.minX.rounded())),\(Int(f.minY.rounded())),\(Int(f.width.rounded()))x\(Int(f.height.rounded()))"
        }
        .sorted().joined(separator: "|")
    }

    /// The person did something with it: edited (any save bumps `updatedAt`) or applied it.
    static func isTouched(_ environment: EnvironmentSetup) -> Bool {
        environment.lastAppliedAt != nil || environment.updatedAt.timeIntervalSince(environment.createdAt) > 1
    }

    static func isMigrated(_ environment: EnvironmentSetup) -> Bool {
        environment.source?.hasPrefix("migrated:") == true
    }

    /// Migrated, untouched environments that repeat another migrated environment for the same
    /// monitors. In each group the touched ones are all kept; when none is touched, the newest
    /// is kept. Environments the person made, and files from a newer build, are never listed.
    static func supersededIDs(_ environments: [EnvironmentSetup]) -> [String] {
        let candidates = environments.filter { isMigrated($0) && !$0.isFromNewerBuild }
        var result: [String] = []
        for group in Dictionary(grouping: candidates, by: displayKey).values where group.count > 1 {
            let untouched = group.filter { !isTouched($0) }
            let keepNewest = untouched.count == group.count
            let newest = untouched.max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            for environment in untouched where !(keepNewest && environment.id == newest?.id) {
                result.append(environment.id)
            }
        }
        return result.sorted()
    }

    /// Environments sharing their monitors with at least one other (for "Merge duplicates").
    static func duplicateGroups(_ environments: [EnvironmentSetup]) -> [[EnvironmentSetup]] {
        Dictionary(grouping: environments, by: displayKey).values
            .filter { $0.count > 1 }
            .map { $0.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
            .sorted { $0[0].name.localizedStandardCompare($1[0].name) == .orderedAscending }
    }

    /// How many displays, Spaces, windows, apps and rules a decoded environment holds, to tell
    /// whether tolerant decoding skipped anything.
    static func entryCounts(_ environment: EnvironmentSetup) -> [Int] {
        [environment.displays.count, environment.spaceCount, environment.windowCount,
         environment.apps.count, environment.rules.count]
    }

    /// The same counts read straight from the JSON (nil when it is not an environment object).
    static func entryCounts(json data: Data) -> [Int]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let displays = object["displays"] as? [[String: Any]] ?? []
        let spaces = displays.flatMap { $0["spaces"] as? [[String: Any]] ?? [] }
        let windows = spaces.reduce(0) { $0 + (($1["windows"] as? [Any])?.count ?? 0) }
        return [displays.count, spaces.count, windows,
                (object["apps"] as? [Any])?.count ?? 0, (object["rules"] as? [Any])?.count ?? 0]
    }

    /// The `version` field of a file that may not decode.
    static func rawVersion(json data: Data) -> Int? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? Int
    }
}

extension EnvironmentCore {
    /// An automatic environment is applied when its monitors arrive. A repeat of the same
    /// arrangement (wake, a resolution blip, the Dock moving) while that environment is already
    /// the active one does not apply it again over what the person moved since; launch does.
    static func shouldReapply(reason: String, signature: String, lastSignature: String?,
                              activeID: String?, candidateID: String) -> Bool {
        if reason == "launch" { return true }
        return !(signature == lastSignature && activeID == candidateID)
    }

    /// Adds Spaces one at a time and stops as soon as `isCancelled` says the apply was abandoned
    /// (the environment was deleted or edited): no Space is added for an environment that is gone.
    /// `create` adds one Space on a display and reports back; `schedule` runs the next step.
    static func createSpacesSequentially(_ wanted: [String: Int], isCancelled: @escaping () -> Bool,
                                         create: @escaping (String, @escaping (Bool, String) -> Void) -> Void,
                                         schedule: @escaping (@escaping () -> Void) -> Void,
                                         log: @escaping (String) -> Void = { _ in },
                                         completion: @escaping (Int, Int) -> Void) {
        var queue = wanted.sorted { $0.key < $1.key }.flatMap { Array(repeating: $0.key, count: min($0.value, 8)) }
        var created = 0
        var failed = 0
        func next() {
            guard let display = queue.first, !isCancelled() else { return completion(created, failed) }
            queue.removeFirst()
            create(display) { ok, message in
                if ok {
                    created += 1
                } else {
                    let skipped = queue.filter { $0 == display }.count
                    queue.removeAll { $0 == display }
                    failed += 1 + skipped
                    log("could not add a Space on \(display.prefix(8)): \(message)")
                }
                schedule { next() }
            }
        }
        next()
    }
}

extension EnvironmentCore {

    /// Pure scenarios: home (34" ultrawide + 1080p), work (13" notch laptop + 1440p on its
    /// left), laptop alone; rotation, scale change, missing display, Space resolution, window
    /// identification, the plan, Codable round trips.
    static func selfTest() -> (passed: Bool, report: String) {
        EnvironmentPlatform.isSelfTesting = true
        defer { EnvironmentPlatform.isSelfTesting = false }
        var lines: [String] = []
        var failures = 0
        func check(_ condition: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
            if condition {
                lines.append("ok   \(name)")
            } else {
                failures += 1
                let extra = detail()
                lines.append("FAIL \(name)" + (extra.isEmpty ? "" : " — \(extra)"))
            }
        }

        // Displays -----------------------------------------------------------------------
        let ultrawide = DisplayDescriptor(uuid: "UW-1", name: "LC34G55T", vendor: 0x4C2D, model: 0x7149, serial: 1111,
                                          isMain: true, frame: CGRect(x: 0, y: 0, width: 3440, height: 1440),
                                          visibleFrame: CGRect(x: 0, y: 25, width: 3440, height: 1415),
                                          pixelWidth: 3440, pixelHeight: 1440, scale: 1)
        let fullHD = DisplayDescriptor(uuid: "FHD-1", name: "LC27T55", vendor: 0x4C2D, model: 0x7066, serial: 2222,
                                       frame: CGRect(x: 3440, y: 180, width: 1920, height: 1080),
                                       visibleFrame: CGRect(x: 3440, y: 205, width: 1920, height: 1055),
                                       pixelWidth: 1920, pixelHeight: 1080, scale: 1)
        let laptop = DisplayDescriptor(uuid: "MBA-1", name: "Built-in Retina Display", vendor: 0x610, model: 0xA049,
                                       serial: 0, isBuiltin: true, isMain: true,
                                       frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                       visibleFrame: CGRect(x: 0, y: 38, width: 1470, height: 856),
                                       pixelWidth: 2940, pixelHeight: 1912, scale: 2)
        let qhd = DisplayDescriptor(uuid: "QHD-9", name: "DELL U2723QE", vendor: 0x10AC, model: 0x4321, serial: 9999,
                                    frame: CGRect(x: -2560, y: -484, width: 2560, height: 1440),
                                    visibleFrame: CGRect(x: -2560, y: -459, width: 2560, height: 1415),
                                    pixelWidth: 2560, pixelHeight: 1440, scale: 1)
        let home = [ultrawide, fullHD]
        let work = [laptop, qhd]
        let laptopAlone = [laptop]

        check(match(saved: home, current: home).quality == .exact, "home vs home → exact")
        check(match(saved: work, current: work).quality == .exact, "work vs work → exact")
        check(match(saved: laptopAlone, current: laptopAlone).quality == .exact, "laptop vs laptop → exact")
        check(match(saved: home, current: work).quality == .none, "home vs work → none")
        check(match(saved: home, current: laptopAlone).quality == .none, "home vs laptop alone → none")

        let workOnLaptop = match(saved: work, current: laptopAlone)
        check(workOnLaptop.quality == .partial && workOnLaptop.missing == ["QHD-9"], "work vs laptop alone → partial, QHD missing",
              "\(workOnLaptop)")
        let laptopOnWork = match(saved: laptopAlone, current: work)
        check(laptopOnWork.quality == .partial && laptopOnWork.extra == ["QHD-9"], "laptop alone vs work → partial, QHD extra")

        var fullHDLeft = fullHD
        fullHDLeft.frame.origin = CGPoint(x: -1920, y: 180)
        fullHDLeft.visibleFrame.origin = CGPoint(x: -1920, y: 205)
        check(match(saved: home, current: [ultrawide, fullHDLeft]).quality == .sameDisplays,
              "home with 1080p moved to the left → same displays, different arrangement")

        var otherUltrawide = ultrawide
        otherUltrawide.uuid = "UW-2"
        otherUltrawide.serial = 3333
        let otherDesk = match(saved: home, current: [otherUltrawide, fullHD])
        check(otherDesk.quality == .sameModels && otherDesk.mapping["UW-1"] == "UW-2",
              "another ultrawide of the same model → same models, mapped", "\(otherDesk)")

        var rotated = fullHD
        rotated.rotation = 90
        rotated.frame.size = CGSize(width: 1080, height: 1920)
        rotated.visibleFrame = CGRect(x: 3440, y: 180, width: 1080, height: 1920)
        check(match(saved: home, current: [ultrawide, rotated]).quality == .sameDisplays, "1080p rotated 90° → same displays")

        var moreSpace = laptop
        moreSpace.frame.size = CGSize(width: 1710, height: 1107)
        moreSpace.visibleFrame = CGRect(x: 0, y: 38, width: 1710, height: 1007)
        check(match(saved: laptopAlone, current: [moreSpace]).quality == .sameDisplays, "laptop scaled to “More Space” → same displays")

        var swappedMain = fullHD
        swappedMain.isMain = true
        var notMain = ultrawide
        notMain.isMain = false
        check(match(saved: home, current: [notMain, swappedMain]).quality == .sameDisplays, "main display switched → same displays")

        let candidates: [(id: String, displays: [DisplayDescriptor], lastApplied: Date?)] = [
            ("home", home, nil), ("work", work, nil), ("laptop", laptopAlone, nil),
        ]
        check(best(candidates, current: work)?.id == "work", "best for work monitors → work")
        check(best(candidates, current: laptopAlone)?.id == "laptop", "best for laptop alone → laptop (exact beats partial work)")
        check(best(candidates, current: home)?.id == "home", "best for home monitors → home")
        check(best([("home", home, nil)], current: work) == nil, "no candidate when nothing is connected")

        // Frames ---------------------------------------------------------------------------
        let uwVisible = ultrawide.visibleFrame
        let leftHalfUW = CGRect(x: 0, y: 25, width: 1720, height: 1415)
        check(detectSlot(leftHalfUW, in: uwVisible) == "leftHalf", "left half on ultrawide detected")
        check(detectSlot(leftHalfUW.insetBy(dx: 6, dy: 6), in: uwVisible) == "leftHalf", "left half with 6 pt gaps detected")
        check(detectSlot(CGRect(x: 0, y: 25, width: 3440 / 3.0, height: 1415), in: uwVisible) == "firstThird", "first third detected")
        check(detectSlot(uwVisible, in: uwVisible) == "maximize", "maximize detected before halves")
        check(detectSlot(CGRect(x: 100, y: 100, width: 800, height: 600), in: uwVisible) == nil, "free window is not a slot")

        let halfPlacement = WindowPlacement(bundleID: "com.apple.Safari", appName: "Safari", title: "Docs",  // l10n-ignore
                                            frame: leftHalfUW, relative: relative(leftHalfUW, in: uwVisible),
                                            snapSlot: "leftHalf")
        let onQHD = mapFrame(halfPlacement, savedDisplay: ultrawide, target: qhd)
        check(onQHD == CGRect(x: -2560, y: -459, width: 1280, height: 1415), "left half re-snaps exactly on 1440p", "\(onQHD)")
        let thirdPlacement = WindowPlacement(bundleID: "com.microsoft.VSCode", appName: "Code", title: "main.swift",
                                             frame: CGRect(x: 0, y: 25, width: 1147, height: 1415),
                                             relative: relative(CGRect(x: 0, y: 25, width: 1147, height: 1415), in: uwVisible),
                                             snapSlot: "firstThird")
        let onLaptop = mapFrame(thirdPlacement, savedDisplay: ultrawide, target: laptop)
        check(onLaptop == CGRect(x: 0, y: 38, width: 490, height: 856), "first third re-snaps on the 13\" laptop", "\(onLaptop)")
        let onPortrait = mapFrame(thirdPlacement, savedDisplay: ultrawide, target: rotated)
        check(onPortrait == CGRect(x: 3440, y: 180, width: 1080, height: 640), "first third becomes the top third on a portrait screen",
              "\(onPortrait)")

        let free = CGRect(x: 100, y: 125, width: 800, height: 600)
        let freePlacement = WindowPlacement(bundleID: "com.apple.Notes", appName: "Notes", title: "",
                                            frame: free, relative: relative(free, in: uwVisible))
        let freeOnLaptop = mapFrame(freePlacement, savedDisplay: ultrawide, target: laptop)
        check(laptop.visibleFrame.contains(freeOnLaptop), "free window stays inside the laptop's visible frame", "\(freeOnLaptop)")
        check(freeOnLaptop.width >= 480 && freeOnLaptop.height >= 320, "free window keeps a usable minimum size", "\(freeOnLaptop)")
        let freeOnOtherUW = mapFrame(freePlacement, savedDisplay: ultrawide, target: otherUltrawide)
        check(freeOnOtherUW == free, "same-size display keeps the exact frame", "\(freeOnOtherUW)")
        let freeMoved = mapFrame(WindowPlacement(bundleID: "x", appName: "x", title: "",
                                                 frame: CGRect(x: 3500, y: 300, width: 600, height: 400),
                                                 relative: relative(CGRect(x: 3500, y: 300, width: 600, height: 400), in: fullHD.visibleFrame)),
                                 savedDisplay: fullHD, target: fullHDLeft)
        check(freeMoved == CGRect(x: -1860, y: 300, width: 600, height: 400), "rearranged display keeps the offset", "\(freeMoved)")
        let huge = CGRect(x: 0, y: 25, width: 3000, height: 1415)
        let hugeOnLaptop = mapFrame(WindowPlacement(bundleID: "x", appName: "x", title: "", frame: huge,
                                                    relative: relative(huge, in: uwVisible)),
                                    savedDisplay: ultrawide, target: laptop)
        check(laptop.visibleFrame.contains(hugeOnLaptop) && hugeOnLaptop.width < 1470, "oversized window scales down", "\(hugeOnLaptop)")
        let onScaled = mapFrame(freePlacement, savedDisplay: laptop, target: moreSpace)
        check(moreSpace.visibleFrame.contains(onScaled), "scale change keeps windows on screen")

        // Missing display ------------------------------------------------------------------
        check(target(for: "QHD-9", saved: work, current: laptopAlone, match: workOnLaptop, allowFallback: false) == .pending,
              "automatic apply: missing display stays pending")
        check(target(for: "QHD-9", saved: work, current: laptopAlone, match: workOnLaptop, allowFallback: true) == .fallback("MBA-1"),
              "manual apply: missing display falls back to the closest remaining display")
        check(target(for: "UW-1", saved: home, current: laptopAlone, match: .none, allowFallback: true) == .fallback("MBA-1"),
              "manual apply with nothing matching falls back to the main display")

        // Spaces -----------------------------------------------------------------------------
        func spaces(_ uuid: String, _ count: Int, prefix: String, fullscreenAt: Int? = nil) -> [LiveSpace] {
            let base: CGSSpaceID = prefix == "m" ? 100 : 200
            return (1...count).map { i in
                LiveSpace(id: base + CGSSpaceID(i), uuid: "\(prefix)-\(i)", displayUUID: uuid,
                          position: i, isFullscreen: i == fullscreenAt, key: "space:\(prefix)-\(i)")
            }
        }
        var workSpaces = spaces("MBA-1", 3, prefix: "m") + spaces("QHD-9", 1, prefix: "q")
        let workTopology = LiveTopology(displays: work, spaces: workSpaces)
        let byUUID = resolveSpace(EnvironmentSpace(position: 1, spaceUUID: "m-3"), on: "MBA-1", topology: workTopology)
        check(byUUID?.uuid == "m-3", "Space found by its persistent uuid even at another position")
        let byPosition = resolveSpace(EnvironmentSpace(position: 2, spaceUUID: "gone"), on: "MBA-1", topology: workTopology)
        check(byPosition?.uuid == "m-2", "Space found by position when its uuid is gone")
        check(resolveSpace(EnvironmentSpace(position: 5), on: "MBA-1", topology: workTopology) == nil, "missing position → nil")

        // Windows ----------------------------------------------------------------------------
        let tabA = WindowPlacement(id: "A", bundleID: "com.google.Chrome", appName: "Chrome", title: "New Tab",  // l10n-ignore
                                   windowIndex: 0, frame: CGRect(x: 0, y: 0, width: 700, height: 500), relative: .zero)
        let tabB = WindowPlacement(id: "B", bundleID: "com.google.Chrome", appName: "Chrome", title: "New Tab",  // l10n-ignore
                                   windowIndex: 1, frame: CGRect(x: 800, y: 0, width: 700, height: 500), relative: .zero)
        let inbox = WindowPlacement(id: "C", bundleID: "com.apple.mail", appName: "Mail", title: "Inbox (3)",  // l10n-ignore
                                    windowIndex: 0, frame: CGRect(x: 0, y: 0, width: 900, height: 700), relative: .zero)
        let renamed = WindowPlacement(id: "D", bundleID: "com.apple.TextEdit", appName: "TextEdit", title: "Draft.txt",  // l10n-ignore
                                      windowIndex: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 400), relative: .zero)
        let regex = WindowPlacement(id: "E", bundleID: "com.apple.Terminal", appName: "Terminal", title: "",
                                    titleMatch: TitleMatch(kind: .regex, value: "^ssh .*prod"), fallbackToIndex: false,
                                    frame: .zero, relative: .zero)
        let live: [LiveWindow] = [
            LiveWindow(id: 10, pid: 1, bundleID: "com.google.Chrome", appName: "Chrome", title: "New Tab",  // l10n-ignore
                       frame: CGRect(x: 790, y: 0, width: 700, height: 500), spaceIDs: [1]),
            LiveWindow(id: 11, pid: 1, bundleID: "com.google.Chrome", appName: "Chrome", title: "New Tab",  // l10n-ignore
                       frame: CGRect(x: 10, y: 0, width: 700, height: 500), spaceIDs: [1]),
            LiveWindow(id: 20, pid: 2, bundleID: "com.apple.mail", appName: "Mail", title: "Inbox (5)",  // l10n-ignore
                       frame: .zero, spaceIDs: [1]),
            LiveWindow(id: 30, pid: 3, bundleID: "com.apple.TextEdit", appName: "TextEdit", title: "Notes.txt",  // l10n-ignore
                       frame: .zero, spaceIDs: [1]),
            LiveWindow(id: 31, pid: 3, bundleID: "com.apple.TextEdit", appName: "TextEdit", title: "Untitled",  // l10n-ignore
                       frame: .zero, spaceIDs: [1]),
            LiveWindow(id: 40, pid: 4, bundleID: "com.apple.Terminal", appName: "Terminal", title: "bash",
                       frame: .zero, spaceIDs: [1]),
            LiveWindow(id: 41, pid: 4, bundleID: "com.apple.Terminal", appName: "Terminal", title: "ssh deploy@prod-1",  // l10n-ignore
                       frame: .zero, spaceIDs: [1]),
        ]
        let assigned = assignWindows([tabA, tabB, inbox, renamed, regex].map {
            WindowRequest(placement: $0, targetSpaceID: 1, targetFrame: nil)
        }, live: live)
        check(assigned["A"] == 11 && assigned["B"] == 10, "duplicate titles land on two different windows (nearest frame)", "\(assigned)")
        check(assigned["C"] == 20, "drifted exact title (Inbox (3) → Inbox (5)) still matches")
        check(assigned["D"] != nil, "renamed document falls back to the window index")
        check(assigned["E"] == 41, "regex title pattern picks the prod ssh window")
        check(titleMatches(TitleMatch(kind: .prefix, value: "ssh"), "SSH deploy") , "prefix match is case-insensitive")
        check(!titleMatches(TitleMatch(kind: .exact, value: "Inbox"), "Inbox (5)"), "exact pattern is exact")

        // Plan -------------------------------------------------------------------------------
        let codeWindow = WindowPlacement(id: "P1", bundleID: "com.microsoft.VSCode", appName: "Code", title: "main.swift",
                                         frame: CGRect(x: -2560, y: -459, width: 1280, height: 1415),
                                         relative: CGRect(x: 0, y: 0, width: 0.5, height: 1), snapSlot: "leftHalf")
        let slackWindow = WindowPlacement(id: "P2", bundleID: "com.tinyspeck.slackmacgap", appName: "Slack", title: "Slack",  // l10n-ignore
                                          frame: CGRect(x: 0, y: 38, width: 1470, height: 856),
                                          relative: CGRect(x: 0, y: 0, width: 1, height: 1), snapSlot: "maximize")
        let notRunning = WindowPlacement(id: "P3", bundleID: "com.spotify.client", appName: "Spotify", title: "Spotify",  // l10n-ignore
                                         frame: .zero, relative: CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        let workEnv = EnvironmentSetup(name: "Trabalho", displays: [
            EnvironmentDisplay(descriptor: laptop, spaces: [
                EnvironmentSpace(position: 1, spaceUUID: "m-1", name: "Chat", windows: [slackWindow]),
                EnvironmentSpace(position: 4, spaceUUID: "m-4", name: "Music", windows: [notRunning]),
            ]),
            EnvironmentDisplay(descriptor: qhd, spaces: [
                EnvironmentSpace(position: 1, spaceUUID: "q-1", name: "Code", windows: [codeWindow]),
            ]),
        ], apps: [LaunchApp(bundleID: "com.spotify.client", name: "Spotify")])
        let liveWork: [LiveWindow] = [
            LiveWindow(id: 100, pid: 9, bundleID: "com.microsoft.VSCode", appName: "Code", title: "main.swift — AltSpace",  // l10n-ignore
                       frame: CGRect(x: 0, y: 38, width: 900, height: 700), spaceIDs: [workSpaces[1].id]),
            LiveWindow(id: 200, pid: 8, bundleID: "com.tinyspeck.slackmacgap", appName: "Slack", title: "Slack",  // l10n-ignore
                       frame: CGRect(x: 0, y: 38, width: 1470, height: 856), spaceIDs: [workSpaces[0].id]),
        ]
        let running: Set<String> = ["com.microsoft.VSCode", "com.tinyspeck.slackmacgap"]
        let workPlan = plan(workEnv, topology: workTopology, windows: liveWork, runningBundleIDs: running, allowFallback: false)
        check(workPlan.match.quality == .exact, "plan: work environment on work monitors is exact")
        check(workPlan.spacesToCreate == ["MBA-1": 1], "plan: one missing desktop on the laptop (has 3, needs 4)", "\(workPlan.spacesToCreate)")
        check(workPlan.appsToLaunch.map(\.bundleID) == ["com.spotify.client"], "plan: Spotify is launched")
        check(workPlan.metadata.count == 2, "plan: metadata for the 2 existing named Spaces", "\(workPlan.metadata.count)")
        let code = workPlan.placements.first { $0.placement.id == "P1" }
        check(code?.window?.id == 100 && code?.needsMove == true && code?.targetSpace?.uuid == "q-1"
              && code?.targetFrame == CGRect(x: -2560, y: -459, width: 1280, height: 1415),
              "plan: Code moves to the 1440p Space, left half", "\(String(describing: code))")
        check(workPlan.placements.first { $0.placement.id == "P2" }?.decided == .alreadyThere, "plan: Slack is already in place")
        check(workPlan.placements.first { $0.placement.id == "P3" }?.decided == .skipped(.spaceGone),
              "plan: window for a Space not created yet → Space gone (re-planned after creation)")

        workSpaces += [LiveSpace(id: 999, uuid: "new", displayUUID: "MBA-1", position: 4, isFullscreen: false, key: "space:new")]
        let replanned = plan(workEnv, topology: LiveTopology(displays: work, spaces: workSpaces), windows: liveWork,
                             runningBundleIDs: running, allowFallback: false)
        check(replanned.spacesToCreate.isEmpty, "re-plan after creating the Space: nothing left to create")
        check(replanned.placements.first { $0.placement.id == "P3" }?.decided == .skipped(.appNotRunning),
              "re-plan: Spotify window waits for the app")

        let laptopTopology = LiveTopology(displays: laptopAlone, spaces: spaces("MBA-1", 4, prefix: "m"))
        let autoOnLaptop = plan(workEnv, topology: laptopTopology, windows: liveWork, runningBundleIDs: running, allowFallback: false)
        check(autoOnLaptop.placements.first { $0.placement.id == "P1" }?.decided == .pendingDisplay,
              "automatic apply on the laptop alone: QHD window pending")
        let manualOnLaptop = plan(workEnv, topology: laptopTopology, windows: liveWork, runningBundleIDs: running, allowFallback: true)
        let fallback = manualOnLaptop.placements.first { $0.placement.id == "P1" }
        check(fallback?.target == .fallback("MBA-1") && fallback?.targetFrame.map { laptop.visibleFrame.contains($0) } == true,
              "manual apply on the laptop alone: QHD window lands on the laptop, left half", "\(String(describing: fallback?.targetFrame))")
        check(manualOnLaptop.metadata.allSatisfy { $0.space.displayUUID == "MBA-1" } && manualOnLaptop.spacesToCreate.isEmpty,
              "fallback never rewrites another display's Space names nor adds Spaces for a missing display")

        // Migration --------------------------------------------------------------------------
        let legacy = [
            LegacyLayoutEntry(spaceKey: "MBA-1#2", positionKey: nil, bundleID: "com.apple.Safari", title: "Docs",  // l10n-ignore
                              frame: CGRect(x: 0, y: 38, width: 735, height: 856)),
            LegacyLayoutEntry(spaceKey: "space:q-1", positionKey: "QHD-9#1", bundleID: "com.microsoft.VSCode", title: "a",
                              frame: CGRect(x: -2560, y: -459, width: 1280, height: 1415)),
            LegacyLayoutEntry(spaceKey: "space:zz", positionKey: "GONE-7#3", bundleID: "com.apple.Notes", title: "",
                              frame: CGRect(x: 5000, y: 0, width: 600, height: 400)),
        ]
        let migrated = EnvironmentMigration.environment(name: "Monitor setup 1", savedAt: Date(timeIntervalSince1970: 0),
                                                        entries: legacy, source: "migrated:auto-1",
                                                        displays: work, spaces: spaces("MBA-1", 3, prefix: "m") + spaces("QHD-9", 1, prefix: "q"),
                                                        meta: { $0.uuid == "m-2" ? ("Web", nil, nil, nil) : nil })
        let migratedLaptop = migrated?.displays.first { $0.id == "MBA-1" }
        check(migrated?.displays.count == 3 && migrated?.windowCount == 3 && migrated?.applyMode == .never,
              "migration keeps every window, one display per arrangement member, starts as “only when I ask”")
        check(migratedLaptop?.spaces.first?.position == 2 && migratedLaptop?.spaces.first?.name == "Web"
              && migratedLaptop?.spaces.first?.windows.first?.snapSlot == "leftHalf",
              "migration: legacy positional key → display + position, metadata and snap slot recovered")
        check(migrated?.displays.first { $0.id == "QHD-9" }?.spaces.first?.spaceUUID == "q-1",
              "migration: persistent Space key resolved to its display")
        check(migrated?.displays.first { $0.id == "GONE-7" }?.descriptor.approximate == true,
              "migration: a display not connected now is kept as an estimate")

        // Codable ----------------------------------------------------------------------------
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var env = workEnv
            env.createdAt = Date(timeIntervalSince1970: 1_800_000_000)
            env.updatedAt = env.createdAt
            let data = try encoder.encode(env)
            let back = try decoder.decode(EnvironmentSetup.self, from: data)
            check(back == env, "environment JSON round-trips")
            let minimal = Data(#"{"name":"Casa","displays":[{"descriptor":{"uuid":"X"},"spaces":[{"position":1,"windows":[{"bundleID":"a.b"}]}]}]}"#.utf8)
            let decoded = try decoder.decode(EnvironmentSetup.self, from: minimal)
            check(decoded.name == "Casa" && decoded.applyMode == .ask && decoded.displays.first?.spaces.first?.windows.first?.titleMatch == .any,
                  "a minimal/older file decodes with defaults")
        } catch {
            check(false, "Codable", "\(error)")
        }

        // WN-06: duplicates of migrated environments (fixture shaped like a real Mac's data) -----
        do {
            let t0 = Date(timeIntervalSince1970: 1_800_000_000)
            let samsungWide = DisplayDescriptor(uuid: "5A3C0E21", name: "LC34G55T", vendor: 19501, model: 28954, serial: 1234567890,
                                                isMain: true, frame: CGRect(x: 0, y: 0, width: 3440, height: 1440))
            let samsungSide = DisplayDescriptor(uuid: "7B2D4C90", name: "LF27T35", vendor: 19501, model: 28799, serial: 1234567891,
                                                frame: CGRect(x: 3440, y: 206, width: 1920, height: 1080))
            let oldA = DisplayDescriptor(uuid: "F5EE2458", name: "Display", frame: CGRect(x: 0, y: 30, width: 1920, height: 992), approximate: true)
            let oldB = DisplayDescriptor(uuid: "9F84F0C1", name: "Display", frame: CGRect(x: 1920, y: -14, width: 1920, height: 1050), approximate: true)
            func migrated(_ name: String, _ displays: [DisplayDescriptor], created: TimeInterval, applied: Bool = false,
                          edited: Bool = false, source: String? = "migrated:auto") -> EnvironmentSetup {
                let createdAt = t0.addingTimeInterval(created)
                return EnvironmentSetup(id: name.replacingOccurrences(of: " ", with: "-"), name: name, createdAt: createdAt,
                                        updatedAt: edited ? createdAt.addingTimeInterval(60) : createdAt,
                                        lastAppliedAt: applied ? createdAt.addingTimeInterval(3600) : nil,
                                        displays: displays.map { EnvironmentDisplay(descriptor: $0, spaces: [EnvironmentSpace(position: 1)]) },
                                        applyMode: .never, source: source.map { $0 + "-" + name })
            }
            let setup1 = migrated("Monitor setup 1", [oldA, oldB], created: 0, applied: true)
            let setup2 = migrated("Monitor setup 2", [samsungWide, samsungSide], created: 11_000)
            let setup3 = migrated("Monitor setup 3", [samsungWide, samsungSide], created: 11_200)
            let setup4 = migrated("Monitor setup 4", [samsungSide, samsungWide], created: 18_000)
            let real = [setup1, setup2, setup3, setup4]
            check(EnvironmentConsolidation.supersededIDs(real) == [setup2.id, setup3.id],
                  "duplicates: untouched repeats go, the newest and the applied one stay",
                  "\(EnvironmentConsolidation.supersededIDs(real))")
            let editedOld = migrated("Monitor setup 2", [samsungWide, samsungSide], created: 11_000, edited: true)
            let mine = migrated("Casa", [samsungWide, samsungSide], created: 1, source: nil)
            check(EnvironmentConsolidation.supersededIDs([editedOld, setup3, setup4, mine]) == [setup3.id, setup4.id],
                  "duplicates: an edited one is kept over newer untouched ones; the person's own never listed")
            check(EnvironmentConsolidation.duplicateGroups(real).map { $0.map(\.id) } == [[setup2.id, setup3.id, setup4.id]],
                  "duplicate groups for Merge duplicates")

            // The same on disk, in a temporary folder (never the person's).
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("altspace-consolidate-selftest-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = EnvironmentStore(directory: root.appendingPathComponent("environments", isDirectory: true))
            for environment in real { try store.save(environment) }
            let moved = store.consolidateMigratedDuplicates()
            let left = store.loadAll().map(\.id).sorted()
            let aside = (try? FileManager.default.contentsOfDirectory(atPath: store.supersededDirectory.path))?.sorted() ?? []
            check(moved.map(\.id).sorted() == [setup2.id, setup3.id] && left == [setup1.id, setup4.id]
                  && aside == ["Monitor-setup-2.json", "Monitor-setup-3.json"],
                  "consolidation moves the repeats into superseded/ (not deleted)", "left \(left) aside \(aside)")
            check(store.consolidateMigratedDuplicates().isEmpty && store.loadAll().count == 2, "consolidation is idempotent")
            try store.save(mine)
            check(store.mergeDuplicates(keeping: setup4.id) == 1 && store.loadAll().map(\.id).sorted() == [setup1.id, setup4.id],
                  "Merge duplicates keeps the chosen one and moves the rest aside")

            // Migrate once: with the marker present nothing is migrated again, even with new
            // snapshots in layouts/; without it an empty layouts folder still writes the marker.
            let layoutsDir = root.appendingPathComponent("layouts", isDirectory: true)
            try FileManager.default.createDirectory(at: layoutsDir, withIntermediateDirectories: true)
            let fresh = EnvironmentStore(directory: root.appendingPathComponent("fresh", isDirectory: true))
            check(fresh.migrateLegacyLayouts(layoutsDirectory: layoutsDir, topology: { LiveTopology(displays: [], spaces: []) }).isEmpty
                  && FileManager.default.fileExists(atPath: fresh.directory.appendingPathComponent(".migrated-layouts.json").path),
                  "migration records itself even when there is nothing to migrate")
            let layout = WindowLayout(name: "auto-new", savedAt: t0, entries: [
                WindowLayoutEntry(spaceKey: "space:S1", bundleID: "com.apple.Safari", title: "Inbox",  // l10n-ignore
                                  frame: CGRect(x: 0, y: 25, width: 800, height: 600), isOnPrimaryDisplay: true),
            ])
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(layout).write(to: layoutsDir.appendingPathComponent("auto-new.json"))
            check(fresh.migrateLegacyLayouts(layoutsDirectory: layoutsDir, topology: { LiveTopology(displays: [], spaces: []) }).isEmpty
                  && fresh.loadAll().isEmpty, "a later launch does not migrate new snapshots again")
        } catch {
            check(false, "consolidation", "\(error)")
        }

        // WN-09: an automatic environment is not re-applied for the same arrangement ------------
        check(EnvironmentCore.shouldReapply(reason: "launch", signature: "A", lastSignature: "A", activeID: "home", candidateID: "home"),
              "re-apply: launch always applies")
        check(!EnvironmentCore.shouldReapply(reason: "woke up", signature: "A", lastSignature: "A", activeID: "home", candidateID: "home")
              && !EnvironmentCore.shouldReapply(reason: "displays changed", signature: "A", lastSignature: "A", activeID: "home", candidateID: "home"),
              "re-apply: same monitors and already active → left alone")
        check(EnvironmentCore.shouldReapply(reason: "displays changed", signature: "B", lastSignature: "A", activeID: "home", candidateID: "home")
              && EnvironmentCore.shouldReapply(reason: "woke up", signature: "A", lastSignature: "A", activeID: nil, candidateID: "home")
              && EnvironmentCore.shouldReapply(reason: "woke up", signature: "A", lastSignature: "A", activeID: "work", candidateID: "home"),
              "re-apply: new arrangement, or not active → applies")

        // WN-10: deleting the environment stops Space creation at the next step ----------------
        do {
            var cancelled = false
            var calls: [String] = []
            var result: (Int, Int)?
            EnvironmentCore.createSpacesSequentially(["D1": 3, "D2": 2], isCancelled: { cancelled },
                                                     create: { display, done in calls.append(display); cancelled = true; done(true, "ok") },
                                                     schedule: { $0() }, completion: { result = ($0, $1) })
            check(calls == ["D1"] && result?.0 == 1 && result?.1 == 0, "Space creation stops once the apply is cancelled", "\(calls)")
            var all: [String] = []
            EnvironmentCore.createSpacesSequentially(["D1": 2, "D2": 12], isCancelled: { false },
                                                     create: { display, done in all.append(display); done(display == "D1", "x") },
                                                     schedule: { $0() }, completion: { result = ($0, $1) })
            check(all == ["D1", "D1", "D2"] && result?.0 == 2 && result?.1 == 8, "Space creation: failures skip that display, 8 max",
                  "\(all) \(String(describing: result))")
        }

        // WN-11/12: one unreadable entry or unknown value never loses the environment -----------
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let newer = Data(#"""
            {"name":"Trabalho","applyMode":"sometimes","enforcement":{"enabled":true,"userMove":"teleport"},
             "displays":[{"descriptor":{"uuid":"X"},"spaces":[{"position":1,"windows":[
               {"bundleID":"a.b","titleMatch":{"kind":"fuzzy","value":"Inbox"}},
               {"title":"no bundle id"},
               {"bundleID":"c.d"}]}]}],
             "apps":[{"bundleID":"a.b"},{"name":"broken"}]}
            """#.utf8)
            let env = try decoder.decode(EnvironmentSetup.self, from: newer)
            check(env.applyMode == .never && env.enforcement.userMove == .ignore && env.enforcement.enabled,
                  "unknown modes decode to the safe choice (never apply, leave moves alone)")
            let windows = env.displays.first?.spaces.first?.windows ?? []
            check(windows.map(\.bundleID) == ["a.b", "c.d"] && windows.first?.titleMatch.kind == .any && env.apps.count == 1,
                  "an unreadable window/app entry is skipped, the rest kept")
            check(EnvironmentConsolidation.entryCounts(json: newer) != EnvironmentConsolidation.entryCounts(env),
                  "skipped entries are detected (the original file is kept as .partial-)")

            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("altspace-lenient-selftest-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try newer.write(to: root.appendingPathComponent("lossy.json"))
            try Data(#"{"version":99,"name":7}"#.utf8).write(to: root.appendingPathComponent("future.json"))
            try Data(#"{"version":1,"name":7}"#.utf8).write(to: root.appendingPathComponent("broken.json"))
            let loaded = EnvironmentStore(directory: root).loadAll()
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            check(loaded.map(\.id) == ["lossy"] && names.contains("future.json"),
                  "a newer build's unreadable file stays where it is", "\(names)")
            check(!names.contains("broken.json") && names.contains { $0.hasPrefix("broken.corrupt-") }
                  && names.contains { $0.hasPrefix("lossy.partial-") },
                  "an unreadable current file is moved aside; a partly read one keeps a copy", "\(names)")
            check(EnvironmentStore(directory: root).loadAll().count == 1, "side copies are never loaded as environments")
        } catch {
            check(false, "lenient decoding", "\(error)")
        }

        // Runtime (EnvironmentManager): delete/edit during an apply, menu purity, keeper guards --
        for result in EnvironmentManager.runtimeSelfTest() {
            check(result.passed, result.name, result.detail)
        }

        let header = failures == 0 ? "environments selftest: \(lines.count) checks passed"
                                   : "environments selftest: \(failures) of \(lines.count) checks FAILED"
        return (failures == 0, ([header] + lines).joined(separator: "\n"))
    }
}
