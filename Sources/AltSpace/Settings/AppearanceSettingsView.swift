import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Settings ▸ Appearance. A live preview that can be collapsed, then the same
/// `SettingsGroupLabel` + `SettingsCard` language as every other page. Edits write straight to the
/// shared `AppearanceStore`, so open panels update live.
///
/// It does not scroll itself: `SettingsView` owns the one ScrollView for the page.
struct AppearanceSettingsView: View {
    @Environment(\.appearance) private var store
    @State private var surface: AppearanceSurface = .overview
    @State private var message: String?
    @State private var showPreview = true
    @State private var confirmReset = false

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 16) {
            previewGroup
            themeGroup(store: store)
            colorsGroup(store: store)
            translucencyGroup(store: store)
            shapeGroup(store: store)
            sizeGroup(store: store)
            labelsGroup(store: store)
            motionGroup(store: store)
            perSurfaceGroup(store: store)
            filesGroup(store: store)
        }
        .animation(.easeOut(duration: 0.15), value: store.appearance)
        .animation(.easeOut(duration: 0.18), value: showPreview)
        .confirmationDialog("Reset every appearance setting?", isPresented: $confirmReset) {
            Button("Reset to Default", role: .destructive) { store.reset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Theme, colours, translucency, shape, size, labels and motion go back to their defaults.")
        }
    }

    // MARK: Layout

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsGroupLabel(title)
            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
            }
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(Design.Typeface.emphasis)
                .foregroundStyle(.primary.opacity(0.90))
            Spacer(minLength: 8)
            content()
        }
    }

    // MARK: Preview

    private var previewGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SettingsGroupLabel("Live preview")
                Spacer(minLength: 8)
                SoftButton(title: showPreview ? "Hide Preview" : "Show Preview") {
                    showPreview.toggle()
                }
            }
            if showPreview {
                AppearancePreviewStage(overview: store.surface(.overview),
                                       switcher: store.surface(.switcher))
                    .frame(height: 210)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )
            }
        }
    }

    // MARK: Theme

    private func themeGroup(store: AppearanceStore) -> some View {
        group("Theme") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 170), spacing: 10)], spacing: 10) {
                ForEach(AppearancePresetID.allCases) { preset in
                    PresetTile(preset: preset, system: store.system,
                               isSelected: store.appearance.basePreset == preset) {
                        store.apply(preset: preset)
                    }
                }
            }
            .padding(.vertical, 2)

            Divider().opacity(0.5)

            HStack(spacing: 10) {
                Text(store.appearance.matchesBasePreset
                     ? "Using \(AppearancePresets.title(store.appearance.basePreset))."
                     : "Based on \(AppearancePresets.title(store.appearance.basePreset)), modified.")
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                SoftButton(title: "Revert to Preset") { store.apply(preset: store.appearance.basePreset) }
                    .disabled(store.appearance.matchesBasePreset)
                    .opacity(store.appearance.matchesBasePreset ? 0.45 : 1)
            }
        }
    }

    // MARK: Colours

    private func colorsGroup(store: AppearanceStore) -> some View {
        @Bindable var store = store
        return group("Colors") {
            row("Appearance") {
                Picker("Appearance", selection: $store.appearance.colorScheme) {
                    ForEach(AppearanceColorScheme.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 280)
            }

            Toggle("Use system accent color", isOn: Binding(
                get: { store.appearance.accentHex == nil },
                set: { store.appearance.accentHex = $0 ? nil : HexColor(Color.accentColor) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(Design.Typeface.emphasis)

            if store.appearance.accentHex != nil {
                row("Accent color") {
                    ColorPicker("Accent color", selection: Binding(
                        get: { store.appearance.accentHex?.color ?? .accentColor },
                        set: { store.appearance.accentHex = HexColor($0) }
                    ), supportsOpacity: false)
                    .labelsHidden()
                }
            }

            TintControls(value: $store.appearance.tint)
        }
    }

    // MARK: Translucency

    private func translucencyGroup(store: AppearanceStore) -> some View {
        @Bindable var store = store
        return group("Translucency") {
            TranslucencyControls(value: $store.appearance.translucency)
            if store.system.reduceTransparency && store.appearance.motion.reduceTransparencyFallback {
                note("Reduce Transparency is on in System Settings, so overlays are drawn opaque.")
            }
        }
    }

    // MARK: Shape

    private func shapeGroup(store: AppearanceStore) -> some View {
        @Bindable var store = store
        return group("Shape") {
            LabeledSlider("Corner radius", value: $store.appearance.shape.cornerScale,
                          range: ShapeSettings.ranges.corner, format: .multiplier)
            LabeledSlider("Border width", value: $store.appearance.shape.borderWidth,
                          range: ShapeSettings.ranges.borderWidth, format: .points)
            LabeledSlider("Border opacity", value: $store.appearance.shape.borderOpacity,
                          range: ShapeSettings.ranges.borderOpacity, format: .percent)
            LabeledSlider("Shadow", value: $store.appearance.shape.shadowStrength,
                          range: ShapeSettings.ranges.shadow, format: .percent)
        }
    }

    // MARK: Size

    private func sizeGroup(store: AppearanceStore) -> some View {
        @Bindable var store = store
        return group("Size & Density") {
            SizeControls(value: $store.appearance.size)
            note("Sizes adapt to each screen first (a 13\" laptop gets smaller cards than a 4K display); these settings multiply that.")
        }
    }

    // MARK: Labels

    private func labelsGroup(store: AppearanceStore) -> some View {
        @Bindable var store = store
        return group("Labels") {
            toggle("Window titles", $store.appearance.labels.windowTitles)
            toggle("App names", $store.appearance.labels.appNames)
            toggle("Space numbers", $store.appearance.labels.spaceNumbers)
            toggle("“Current” badge", $store.appearance.labels.currentBadge)
            toggle("App icons on cards", $store.appearance.labels.appIcons)
        }
    }

    private func toggle(_ title: String, _ binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding)
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(Design.Typeface.emphasis)
    }

    // MARK: Motion

    private func motionGroup(store: AppearanceStore) -> some View {
        @Bindable var store = store
        return group("Motion") {
            LabeledSlider("Animation speed", value: $store.appearance.motion.speed,
                          range: MotionSettings.ranges.speed, format: .multiplier)
            LabeledSlider("Spring bounciness", value: $store.appearance.motion.bounciness,
                          range: MotionSettings.ranges.bounce, format: .percent)
            Picker("Space change", selection: $store.appearance.motion.spaceTransition) {
                ForEach(SpaceTransitionStyle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .font(Design.Typeface.emphasis)
            toggle("Follow Reduce Motion", $store.appearance.motion.honorReduceMotion)
            toggle("Go opaque with Reduce Transparency", $store.appearance.motion.reduceTransparencyFallback)
            if store.system.reduceMotion && store.appearance.motion.honorReduceMotion {
                note("Reduce Motion is on: movement is replaced by short fades.")
            }
        }
    }

    // MARK: Per-surface

    private func perSurfaceGroup(store: AppearanceStore) -> some View {
        @Bindable var store = store
        return group("Per-surface") {
            Picker("Surface", selection: $surface) {
                ForEach(AppearanceSurface.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            SurfaceOverrideEditor(surface: surface)

            if store.appearance.overrides[surface] != nil {
                SoftButton(title: "Use Global Settings for \(surface.title)") { store.clearOverride(surface) }
            }

            note("Each overlay inherits the settings above unless you customise it here.")
        }
    }

    // MARK: Files

    private func filesGroup(store: AppearanceStore) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            group("Theme file") {
                HStack(spacing: 8) {
                    SoftButton(title: "Import…") { importTheme() }
                    SoftButton(title: "Export…") { exportTheme() }
                    Spacer(minLength: 8)
                }
                if let message = message ?? store.lastError {
                    note(message)
                }
                note("Saved automatically to ~/Library/Application Support/AltSpace/appearance.json.")
            }

            group("Reset") {
                HStack(alignment: .center, spacing: 10) {
                    Text("Put every appearance setting back to the Default theme.")
                        .font(Design.Typeface.label)
                        .foregroundStyle(.primary.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    SoftButton(title: "Reset to Default") { confirmReset = true }
                }
            }
        }
    }

    private func importTheme() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an AltSpace theme (.json)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.importTheme(from: url)
            message = "Imported \(url.lastPathComponent)."
        } catch {
            message = store.lastError ?? "Could not import \(url.lastPathComponent)."
        }
    }

    private func exportTheme() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "AltSpace Theme.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.export(to: url)
            message = "Exported to \(url.lastPathComponent)."
        } catch {
            message = "Could not export: \(error.localizedDescription)"
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Design.Typeface.label)
            .foregroundStyle(.primary.opacity(0.62))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Preset tile

private struct PresetTile: View {
    let preset: AppearancePresetID
    let system: SystemAccessibility
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let appearance = AppearancePresets.appearance(for: preset)
        let screen = AppearanceScreen.reference
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                AppearancePreviewStage(
                    overview: AppearanceResolver.resolve(appearance, surface: .overview, system: system, screen: screen),
                    switcher: AppearanceResolver.resolve(appearance, surface: .switcher, system: system, screen: screen),
                    zoom: 0.42
                )
                .frame(height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                                      lineWidth: isSelected ? 2.5 : 1)
                )
                Text(AppearancePresets.title(preset))
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                Text(AppearancePresets.summary(preset))
                    .font(Design.Typeface.label)
                    .foregroundStyle(.primary.opacity(0.62))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(AppearancePresets.title(preset)) theme")
        .accessibilityHint(AppearancePresets.summary(preset))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Reusable controls

private struct TranslucencyControls: View {
    @Binding var value: TranslucencySettings

    var body: some View {
        Picker("Material", selection: $value.material) {
            ForEach(AppearanceMaterial.allCases) { Text($0.title).tag($0) }
        }
        Toggle("Blur the background", isOn: $value.backgroundBlur)
        LabeledSlider("Panel opacity", value: $value.panelOpacity,
                      range: TranslucencySettings.ranges.panelOpacity, format: .percent)
        LabeledSlider("Backdrop scrim", value: $value.scrimOpacity,
                      range: TranslucencySettings.ranges.scrimOpacity, format: .percent)
        Toggle("Let the wallpaper colour through", isOn: $value.wallpaperThrough)
    }
}

private struct TintControls: View {
    @Binding var value: TintSettings

    var body: some View {
        Picker("Surface tint", selection: $value.source) {
            ForEach(TintSource.allCases) { Text($0.title).tag($0) }
        }
        if value.source == .custom {
            ColorPicker("Tint color", selection: Binding(
                get: { value.customHex.color },
                set: { value.customHex = HexColor($0) }
            ), supportsOpacity: false)
        }
        if value.source != .none {
            LabeledSlider("Tint strength", value: $value.strength, range: 0...1, format: .percent)
        }
    }
}

private struct SizeControls: View {
    @Binding var value: SizeSettings

    var body: some View {
        Picker("Card size", selection: $value.cardSize) {
            ForEach(CardSize.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        LabeledSlider("Card fine-tune", value: $value.cardScale, range: SizeSettings.ranges.card, format: .multiplier)
        LabeledSlider("Thumbnails (switcher, Exposé)", value: $value.thumbnailScale,
                      range: SizeSettings.ranges.thumbnail, format: .multiplier)
        LabeledSlider("Spacing", value: $value.spacingScale, range: SizeSettings.ranges.spacing, format: .multiplier)
        LabeledSlider("Text size", value: $value.fontScale, range: SizeSettings.ranges.font, format: .multiplier)
    }
}

/// Toggles per group ("Custom translucency" …) that copy the global values into an override, and
/// the group's controls bound to the override while it is on.
private struct SurfaceOverrideEditor: View {
    let surface: AppearanceSurface
    @Environment(\.appearance) private var store

    var body: some View {
        group("Custom translucency", \.translucency, global: \.translucency) { binding in
            TranslucencyControls(value: binding)
        }
        group("Custom tint", \.tint, global: \.tint) { binding in
            TintControls(value: binding)
        }
        group("Custom size", \.size, global: \.size) { binding in
            SizeControls(value: binding)
        }
    }

    @ViewBuilder
    private func group<T: Equatable, Content: View>(
        _ title: String, _ path: WritableKeyPath<SurfaceOverride, T?>, global: KeyPath<Appearance, T>,
        @ViewBuilder content: (Binding<T>) -> Content
    ) -> some View {
        let enabled = Binding<Bool>(
            get: { store.appearance.overrides[surface]?[keyPath: path] != nil },
            set: { on in
                var override = store.appearance.overrides[surface] ?? SurfaceOverride()
                override[keyPath: path] = on ? store.appearance[keyPath: global] : nil
                store.appearance.overrides[surface] = override.isEmpty ? nil : override
            }
        )
        Toggle("\(title) for \(surface.title)", isOn: enabled)
        if enabled.wrappedValue {
            content(Binding<T>(
                get: { store.appearance.overrides[surface]?[keyPath: path] ?? store.appearance[keyPath: global] },
                set: { newValue in
                    var override = store.appearance.overrides[surface] ?? SurfaceOverride()
                    override[keyPath: path] = newValue
                    store.appearance.overrides[surface] = override
                }
            ))
        }
    }
}

struct LabeledSlider: View {
    enum Format { case percent, multiplier, points }

    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: Format

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, format: Format) {
        self.title = title
        self._value = value
        self.range = range
        self.format = format
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                Slider(value: $value, in: range)
                    .frame(minWidth: 140)
                    .accessibilityLabel(title)
                    .accessibilityValue(formatted)
                Text(formatted)
                    .font(Design.Typeface.label)
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.66))
                    .frame(width: 46, alignment: .trailing)
            }
        } label: {
            Text(title)
                .font(Design.Typeface.emphasis)
                .foregroundStyle(.primary.opacity(0.90))
        }
    }

    private var formatted: String {
        switch format {
        case .percent: return "\(Int((value * 100).rounded()))%"
        case .multiplier: return String(format: "%.2f×", value)
        case .points: return String(format: "%.1f pt", value)
        }
    }
}
