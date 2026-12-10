// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
import Carbon.HIToolbox

/// The Snap catalog: what a window can be snapped to, with a picture for each preset, the
/// shortcut, a switch, and a canvas to draw new ones.
struct SnapPresetsView: View {
    @ObservedObject private var customs = SnapCustomPresets.shared
    @State private var editing: SnapPreset?
    @State private var recording: String?
    @State private var monitor: Any?
    @State private var note: String?

    @ObservedObject private var settings = SnapSettings.shared

    private var builtins: [SnapPreset] { SnapModule.catalog().filter(\.isBuiltin) }
    private var almostMaximize: CGSize {
        CGSize(width: settings.data.almostMaximizeWidth, height: settings.data.almostMaximizeHeight)
    }
    private var grouped: [(String, [SnapPreset])] {
        var order: [String] = []
        var buckets: [String: [SnapPreset]] = [:]
        for entry in SnapCatalog.featured {
            if buckets[entry.group] == nil { order.append(entry.group) }
            if let preset = builtins.first(where: { $0.action == entry.action }) {
                buckets[entry.group, default: []].append(preset)
            }
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            header

            ForEach(grouped, id: \.0) { group, presets in
                VStack(alignment: .leading, spacing: 8) {
                    SettingsGroupLabel(group)
                    SettingsCard {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
                                  spacing: 10) {
                            ForEach(presets) { preset in
                                PresetTile(preset: preset,
                                           unit: SnapCatalog.unit(for: preset, almostMaximize: almostMaximize),
                                           isRecording: recording == preset.id,
                                           onApply: { SnapModule.performPreset(id: preset.id) },
                                           onToggle: { setEnabled(preset, $0) },
                                           onShortcut: { record(preset) },
                                           onEdit: nil,
                                           onDelete: nil)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SettingsGroupLabel("Your presets")
                    Spacer()
                    SoftButton(title: "Draw a preset…", prominent: true) {
                        editing = SnapPreset(id: "custom:\(UUID().uuidString)", name: "",
                                             action: nil, unit: UnitRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                                             enabled: true, keyCode: nil, carbonFlags: 0)
                    }
                }
                SettingsCard {
                    if customs.items.isEmpty {
                        Text("No custom presets yet. Draw one and it appears here and in the Window menu.")
                            .font(Design.Typeface.body)
                            .foregroundStyle(SettingsPalette.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(Array(customs.items.enumerated()), id: \.element.id) { index, preset in
                                if index > 0 { SettingsDivider() }
                                HStack(spacing: 10) {
                                    PresetGlyph(unit: preset.unit)
                                        .frame(width: 46, height: 29)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.name.isEmpty ? String(localized: "Untitled") : preset.name)
                                            .font(Design.Typeface.emphasis)
                                        Text(loc(preset.unit?.summary ?? ""))
                                            .font(Design.Typeface.label)
                                            .foregroundStyle(SettingsPalette.secondaryText)
                                    }
                                    Spacer()
                                    ShortcutChip(text: preset.display, recording: recording == preset.id) {
                                        record(preset)
                                    }
                                    Toggle(String(localized: "Enable \(preset.name)"), isOn: Binding(
                                        get: { preset.enabled },
                                        set: { setEnabled(preset, $0) }))
                                        .labelsHidden()
                                        .toggleStyle(.switch)
                                        .controlSize(.small)
                                    SettingsIconButton(icon: .rename, help: String(localized: "Edit “\(preset.name)”")) { editing = preset }
                                    SettingsIconButton(icon: .close, help: String(localized: "Delete “\(preset.name)”")) { customs.remove(preset.id) }
                                }
                            }
                        }
                    }
                }
            }

            if let note {
                SettingsNoticeView(message: SettingsMessage(text: note, tone: .success))
            }
        }
        .sheet(item: $editing) { preset in
            SnapPresetEditor(preset: preset) { saved in
                if customs.item(saved.id) == nil { customs.add(saved) } else { customs.update(saved) }
                note = String(localized: "Preset “\(saved.name)” saved. Assign a shortcut to use it from the keyboard.")
                editing = nil
            } onCancel: {
                editing = nil
            }
            .frame(width: 620, height: 520)
        }
        .onDisappear { stopRecording() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            let unassigned = (builtins + customs.items).filter { $0.enabled && $0.keyCode == nil }.count
            SettingsFootnote(String(localized: "Click a preset to try it on the window in front. Click its key chip and type a combination to give it a shortcut (Esc cancels).")
                             + (unassigned > 0 ? " " + String(localized: "\(unassigned) presets have no shortcut yet — look for “Add key”.") : ""))
        }
    }

    // MARK: - Mutations

    private func setEnabled(_ preset: SnapPreset, _ enabled: Bool) {
        if let action = preset.action {
            SnapShortcutStore.shared.setEnabled(action, enabled)
        } else if var custom = customs.item(preset.id) {
            custom.enabled = enabled
            customs.update(custom)
        }
        SnapModule.notifyChange()
    }

    /// Records the next combination. Requires a real modifier, so a bare key never becomes global.
    private func record(_ preset: SnapPreset) {
        stopRecording()
        recording = preset.id
        SnapModule.suspendHotKeys(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            if event.keyCode == 53 { stopRecording(); return nil }
            var carbon: UInt32 = 0
            if flags.contains(.control) { carbon |= UInt32(controlKey) }
            if flags.contains(.option) { carbon |= UInt32(optionKey) }
            if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
            if flags.contains(.command) { carbon |= UInt32(cmdKey) }
            guard carbon != 0 else { return nil }   // ignore the modifier-only press
            apply(keyCode: UInt32(event.keyCode), carbonFlags: carbon, to: preset)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording != nil {
            recording = nil
            SnapModule.suspendHotKeys(false)
            SnapModule.notifyChange()
        }
    }

    private func apply(keyCode: UInt32, carbonFlags: UInt32, to preset: SnapPreset) {
        if let action = preset.action {
            SnapShortcutStore.shared.set(action, keyCode: keyCode, carbonFlags: carbonFlags)
        } else if var custom = customs.item(preset.id) {
            custom.keyCode = keyCode
            custom.carbonFlags = carbonFlags
            customs.update(custom)
        }
        SnapModule.notifyChange()
    }
}

// MARK: - Pieces

private struct PresetTile: View {
    let preset: SnapPreset
    let unit: UnitRect?
    let isRecording: Bool
    let onApply: () -> Void
    let onToggle: (Bool) -> Void
    let onShortcut: () -> Void
    let onEdit: (() -> Void)?
    let onDelete: (() -> Void)?

    var body: some View {
        let name = loc(preset.name)
        return VStack(alignment: .leading, spacing: 7) {
            Button(action: onApply) {
                PresetGlyph(unit: unit)
                    .frame(height: 64)
                    .frame(maxWidth: .infinity)
                    .background(SettingsPalette.cardFill,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(SettingsPalette.cardStroke, lineWidth: 1)
                    )
                    .opacity(preset.enabled ? 1 : 0.4)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Apply “\(name)” to the window in front"))

            Text(name)
                .font(Design.Typeface.label)
                .foregroundStyle(preset.enabled ? SettingsPalette.primaryText : SettingsPalette.secondaryText)
                .lineLimit(1)

            HStack(spacing: 6) {
                ShortcutChip(text: preset.display, recording: isRecording, action: onShortcut)
                    .accessibilityLabel(preset.keyCode == nil ? String(localized: "Add a shortcut for \(name)")
                                                              : String(localized: "Shortcut for \(name): \(preset.display). Click to change"))
                Spacer(minLength: 0)
                Toggle(String(localized: "Enable \(name)"), isOn: Binding(get: { preset.enabled }, set: onToggle))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        }
    }
}

/// A tiny screen with the preset's rectangle filled in. The picture is the label.
private struct PresetGlyph: View {
    let unit: UnitRect?

    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = 4
            let inner = CGRect(x: inset, y: inset,
                               width: max(1, geo.size.width - inset * 2),
                               height: max(1, geo.size.height - inset * 2))
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(SettingsPalette.cardFill)
                if let unit, unit.width < 0.999 || unit.height < 0.999, unit.width >= 0.75, unit.height >= 0.75 {
                    // Near-full presets: the full area dashed behind, so the margin reads.
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2.5, 2]))
                        .frame(width: inner.width, height: inner.height)
                        .offset(x: inner.minX, y: inner.minY)
                }
                if let unit {
                    let r = CGRect(x: inner.minX + unit.x * inner.width,
                                   y: inner.minY + unit.y * inner.height,
                                   width: max(2, unit.width * inner.width),
                                   height: max(2, unit.height * inner.height))
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Color.accentColor.opacity(0.55))
                        .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1))
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
            }
        }
    }
}

private struct ShortcutChip: View {
    let text: String
    let recording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                IconView(.jump, size: 10, color: SettingsPalette.secondaryText)
                Text(recording ? String(localized: "press…") : (text == "—" ? String(localized: "Add key") : text))
                    .font(.system(size: 11, weight: text == "—" ? .regular : .semibold, design: .rounded))
                    .foregroundStyle(recording ? SettingsPalette.blue : text == "—" ? SettingsPalette.secondaryText : SettingsPalette.primaryText)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(recording ? Color.accentColor.opacity(0.14) : SettingsPalette.cardFill,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(recording ? Color.accentColor.opacity(0.5) : SettingsPalette.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Editor

/// Draw a rectangle on a mini screen. Snaps to a 12 × 12 grid so dragging always lands on a
/// proportion that divides cleanly (thirds, quarters, sixths).
private struct SnapPresetEditor: View {
    @State var preset: SnapPreset
    let onSave: (SnapPreset) -> Void
    let onCancel: () -> Void

    @State private var unit: UnitRect
    @State private var name: String
    @State private var dragStart: CGPoint?
    private let columns = 12

    init(preset: SnapPreset, onSave: @escaping (SnapPreset) -> Void, onCancel: @escaping () -> Void) {
        _preset = State(initialValue: preset)
        _unit = State(initialValue: preset.unit ?? UnitRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        _name = State(initialValue: preset.name)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Draw a preset")
                .font(Design.Typeface.title)
            Text("Drag on the screen to choose the area. It snaps to twelfths, so your rectangle lands on clean fractions.")
                .font(Design.Typeface.label)
                .foregroundStyle(SettingsPalette.secondaryText)

            GeometryReader { geo in
                let size = geo.size
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SettingsPalette.cardFill)
                    grid(size: size)
                    let r = CGRect(x: unit.x * size.width, y: unit.y * size.height,
                                   width: unit.width * size.width, height: unit.height * size.height)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.30))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 1.5))
                        .frame(width: max(8, r.width), height: max(8, r.height))
                        .offset(x: r.minX, y: r.minY)
                    Text(loc(unit.summary))
                        .font(Design.Typeface.caption)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.regularMaterial, in: Capsule())
                        .offset(x: 10, y: 10)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            let start = dragStart ?? value.startLocation
                            if dragStart == nil { dragStart = start }
                            unit = snapRect(from: start, to: value.location, in: size)
                        }
                        .onEnded { _ in dragStart = nil }
                )
            }
            .frame(height: 240)

            HStack(spacing: 12) {
                TextField("Name (e.g. Editor left)", text: $name)
                    .textFieldStyle(.roundedBorder)
                Text(loc(unit.summary))
                    .font(Design.Typeface.label)
                    .foregroundStyle(SettingsPalette.secondaryText)
                    .frame(width: 150, alignment: .leading)
            }

            HStack {
                Spacer()
                SoftButton(title: "Cancel", action: onCancel)
                SoftButton(title: "Save preset", prominent: true) {
                    var copy = preset
                    copy.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Custom") : name
                    copy.unit = unit.sanitized()
                    onSave(copy)
                }
            }
        }
        .padding(20)
    }

    private func grid(size: CGSize) -> some View {
        Path { path in
            for i in 1..<columns {
                let x = size.width * CGFloat(i) / CGFloat(columns)
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                let y = size.height * CGFloat(i) / CGFloat(columns)
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        .stroke(SettingsPalette.cardStroke, lineWidth: 0.5)
    }

    private func snapRect(from a: CGPoint, to b: CGPoint, in size: CGSize) -> UnitRect {
        let step = 1.0 / Double(columns)
        func snap(_ value: Double) -> Double { (value / step).rounded() * step }
        let x1 = min(a.x, b.x) / size.width, x2 = max(a.x, b.x) / size.width
        let y1 = min(a.y, b.y) / size.height, y2 = max(a.y, b.y) / size.height
        let sx = min(max(snap(x1), 0), 1), ex = min(max(snap(x2), 0), 1)
        let sy = min(max(snap(y1), 0), 1), ey = min(max(snap(y2), 0), 1)
        return UnitRect(x: sx, y: sy,
                        width: max(step, ex - sx),
                        height: max(step, ey - sy)).sanitized()
    }
}
