// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CoreGraphics
import AppKit

/// A rectangle expressed as fractions of a screen's visible frame (0…1).
/// Independent of resolution, notch, stage-manager inset and display scale.
struct UnitRect: Codable, Equatable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = UnitRect(x: 0, y: 0, width: 1, height: 1)

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    func sanitized() -> UnitRect {
        let w = width.clamped(0.05, 1)
        let h = height.clamped(0.05, 1)
        return UnitRect(x: x.clamped(0, 1 - w), y: y.clamped(0, 1 - h), width: w, height: h)
    }

    /// "50 × 50 · top left" — readable in a list without a picture.
    var summary: String {
        let w = Int((width * 100).rounded())
        let h = Int((height * 100).rounded())
        let vertical = y < 0.1 ? "top" : (y + height > 0.9 ? "bottom" : "middle")
        let horizontal = x < 0.1 ? "left" : (x + width > 0.9 ? "right" : "center")
        return "\(w) × \(h) · \(vertical) \(horizontal)"
    }
}

/// One entry in the Snap catalog: either a built-in behaviour or a drawn rectangle.
struct SnapPreset: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    /// Built-ins delegate geometry to `SnapAction`; customs carry their own rectangle.
    var action: SnapAction?
    var unit: UnitRect?
    var enabled: Bool
    var keyCode: UInt32?
    var carbonFlags: UInt32
    /// Built-ins can be enabled/disabled and re-keyed, but not deleted.
    var isBuiltin: Bool { action != nil }

    var display: String {
        guard let keyCode else { return "—" }
        return SnapKeys.display(keyCode: keyCode, carbonFlags: carbonFlags)
    }
}

/// The presets the product ships with, in the order they are shown: the ones a person reaches
/// for first, then the rest.
enum SnapCatalog {
    /// Built-in cases that deserve a picture in the catalog, with the names people use.
    static let featured: [(action: SnapAction, title: String, group: String, unit: UnitRect)] = [
        (.leftHalf, "Left Half", "Halves", UnitRect(x: 0, y: 0, width: 0.5, height: 1)),
        (.rightHalf, "Right Half", "Halves", UnitRect(x: 0.5, y: 0, width: 0.5, height: 1)),
        (.firstThird, "Left Third", "Thirds", UnitRect(x: 0, y: 0, width: 1.0 / 3, height: 1)),
        (.centerThird, "Center Third", "Thirds", UnitRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1)),
        (.lastThird, "Right Third", "Thirds", UnitRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)),
        (.firstTwoThirds, "Left Two Thirds", "Thirds", UnitRect(x: 0, y: 0, width: 2.0 / 3, height: 1)),
        (.lastTwoThirds, "Right Two Thirds", "Thirds", UnitRect(x: 1.0 / 3, y: 0, width: 2.0 / 3, height: 1)),
        (.topLeft, "Top Left Quarter", "Corners", UnitRect(x: 0, y: 0, width: 0.5, height: 0.5)),
        (.topRight, "Top Right Quarter", "Corners", UnitRect(x: 0.5, y: 0, width: 0.5, height: 0.5)),
        (.bottomLeft, "Bottom Left Quarter", "Corners", UnitRect(x: 0, y: 0.5, width: 0.5, height: 0.5)),
        (.bottomRight, "Bottom Right Quarter", "Corners", UnitRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)),
        (.maximize, "Full Screen", "Full size", UnitRect(x: 0, y: 0, width: 1, height: 1)),
        (.almostMaximize, "Almost Full", "Full size", UnitRect(x: 0.03, y: 0.03, width: 0.94, height: 0.94)),
        (.center, "Centered", "Full size", UnitRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8)),
    ]

    /// The unit rectangle behind a preset, used to draw its glyph.
    static func unit(for preset: SnapPreset) -> UnitRect? {
        if let unit = preset.unit { return unit }
        if let action = preset.action {
            return featured.first { $0.action == action }?.unit
        }
        return nil
    }
}

/// Custom presets the person drew, plus the two centred sizes that are not a `SnapAction`.
final class SnapCustomPresets: ObservableObject {
    static let shared = SnapCustomPresets()
    private static let fileName = "snap-presets.json"

    @Published private(set) var items: [SnapPreset] = []
    var onChange: (() -> Void)?

    private init() {
        if let saved = WindowModulesStorage.load([SnapPreset].self, from: Self.fileName), !saved.isEmpty {
            items = saved
        } else {
            items = Self.starter
            save()
        }
    }

    /// Seeded once, so "centred but compact" exists without the person having to draw it.
    private static let starter: [SnapPreset] = [
        SnapPreset(id: "custom:centered-compact", name: "Centered Compact",
                   action: nil, unit: UnitRect(x: 0.2, y: 0.15, width: 0.6, height: 0.7),
                   enabled: true, keyCode: nil, carbonFlags: 0),
        SnapPreset(id: "custom:centered-wide", name: "Centered Wide",
                   action: nil, unit: UnitRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
                   enabled: true, keyCode: nil, carbonFlags: 0),
    ]

    func add(_ preset: SnapPreset) {
        items.append(preset)
        save()
        onChange?()
    }

    func update(_ preset: SnapPreset) {
        guard let index = items.firstIndex(where: { $0.id == preset.id }) else { return }
        items[index] = preset
        save()
        onChange?()
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }
        save()
        onChange?()
    }

    func item(_ id: String) -> SnapPreset? { items.first { $0.id == id } }

    private func save() {
        WindowModulesStorage.save(items, to: Self.fileName)
    }
}

extension SnapModule {
    /// Every assignable preset: the featured built-ins (read from the Snap shortcut table) and the
    /// custom ones. One list for the menu, the settings page and the deep links.
    static func catalog() -> [SnapPreset] {
        let shortcuts = SnapShortcutStore.shared
        var result: [SnapPreset] = SnapCatalog.featured.map { entry in
            let item = shortcuts.item(entry.action)
            return SnapPreset(id: "builtin:\(entry.action.rawValue)",
                              name: entry.title,
                              action: entry.action,
                              unit: nil,
                              enabled: item?.enabled ?? true,
                              keyCode: item?.keyCode,
                              carbonFlags: item?.carbonFlags ?? 0)
        }
        result.append(contentsOf: SnapCustomPresets.shared.items)
        return result
    }

    /// Finds a preset by id (`custom:centered-wide`, `builtin:leftHalf`), by bare id
    /// (`centered-wide`), by name (`Centered Wide`) or by a built-in action name (`left-half`).
    static func preset(matching raw: String) -> SnapPreset? {
        let wanted = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return nil }
        let all = catalog()
        if let exact = all.first(where: { $0.id == wanted }) { return exact }
        let key = SnapAction.linkKey(wanted)
        if let byName = all.first(where: { SnapAction.linkKey($0.name) == key }) { return byName }
        if let byId = all.first(where: {
            $0.id.hasPrefix("custom:")
                && SnapAction.linkKey(String($0.id.dropFirst("custom:".count))) == key
        }) { return byId }
        // `builtin:topHalf` and `topHalf` both name the action; a built-in without a catalog card
        // (a half, a sixth) still resolves to its action.
        let bare = wanted.hasPrefix("builtin:") ? String(wanted.dropFirst("builtin:".count)) : wanted
        if let action = SnapAction.linkName(bare) {
            return all.first { $0.action == action }
        }
        return nil
    }

    /// Runs a preset by id or name. Safe from menus, shortcuts and `altspace://snap-preset/<id>`.
    @discardableResult
    static func performPreset(id: String) -> Bool {
        if let preset = preset(matching: id) {
            guard preset.enabled else { return false }
            if let action = preset.action {
                SnapEngine.shared.perform(action)
                return true
            }
            if let unit = preset.unit {
                SnapEngine.shared.applyUnitRect(unit)
                return true
            }
            return false
        }
        // A built-in without a catalog card (a sixth, a fourth) still runs by name.
        let bare = id.hasPrefix("builtin:") ? String(id.dropFirst("builtin:".count)) : id
        guard let action = SnapAction.linkName(bare) else { return false }
        SnapEngine.shared.perform(action)
        return true
    }

    /// Custom presets that are enabled and keyed, for the hot-key table.
    static func customBindings() -> [CarbonHotKeys.Binding] {
        guard isEnabled, !hotKeysSuspended else { return [] }
        return SnapCustomPresets.shared.items.compactMap { preset in
            guard preset.enabled, let code = preset.keyCode, preset.carbonFlags != 0 else { return nil }
            return CarbonHotKeys.Binding(keyCode: code, carbonModifiers: preset.carbonFlags) {
                if let unit = preset.unit { SnapEngine.shared.applyUnitRect(unit) }
            }
        }
    }
}

extension SnapEngine {
    /// Applies a fraction of the visible frame to the focused window. Same guards as `perform`.
    func applyUnitRect(_ unit: UnitRect) {
        guard SnapModule.isEnabled, WindowAX.isTrusted else { return }
        guard let window = WindowAX.frontWindow(),
              !SnapSettings.shared.isIgnored(bundleID: window.bundleID),
              !WindowAX.isFullscreen(window), !WindowAX.isMinimized(window),
              let current = WindowAX.frame(of: window) else { NSSound.beep(); return }

        let screens = WindowAX.screens(stageInset: SnapSettings.shared.stageInset)
        guard let screen = WindowAX.screen(for: current, in: screens) else { return }
        AXUIElementSetMessagingTimeout(window.element, 1.0)
        let target = SnapGeometry.frame(unit: unit.sanitized().cgRect, in: screen.visible)
        // A preset is a snap too: keep the frame it had before, so Restore (⌃⌥⌫) and unsnapping
        // by dragging work after a custom preset exactly as after a built-in one.
        if WindowAX.restoreFrame(for: window) == nil {
            WindowAX.rememberRestoreFrame(current, for: window)
        }
        applyUnit(target, to: window, from: current, visible: screen.visible)
    }

    /// Public wrapper over the private `apply`, so presets move windows the same way actions do
    /// (footprint flash, Accessibility write, remembered frame for Restore).
    func applyUnit(_ target: CGRect, to window: WindowAX.Window, from current: CGRect, visible: CGRect) {
        SnapFootprint.shared.flash(from: current, to: target)
        _ = WindowAX.apply(target, to: window, visible: visible)
    }
}
