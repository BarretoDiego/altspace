// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// Two Spaces whose contents a card drag wants to exchange (asked on the target card).
struct SpaceSwapRequest: Equatable {
    let source: CGSSpaceID
    let target: CGSSpaceID
}

/// What the overview shows while Spaces are being added or removed.
final class SpaceLifecycleUI: ObservableObject {
    static let shared = SpaceLifecycleUI()

    /// Displays with a Desktop being added (their "+" tile shows progress).
    @Published fileprivate(set) var creatingOn: Set<String> = []
    /// Spaces being removed (their card dims while macOS confirms).
    @Published fileprivate(set) var removing: Set<CGSSpaceID> = []
    /// The card asking "Remove Desktop N?" — only Spaces that hold windows ask.
    @Published var confirming: CGSSpaceID? { didSet { confirmingSince = Date() } }
    private var confirmingSince = Date.distantPast
    /// The card asking "Swap with Desktop N?" after another card was dropped on it.
    @Published var swapping: SpaceSwapRequest?

    /// A question left over from an overview that was closed (Esc) while asking is dropped when
    /// the next overview opens; one asked by a deep link a moment ago survives the open.
    func dropStaleConfirmation() {
        if confirming != nil, Date().timeIntervalSince(confirmingSince) > 1 { confirming = nil }
        swapping = nil
    }
    /// Extra darkness over the overview's backdrop while the native Mission Control is under it.
    @Published private(set) var veil = false

    func setVeil(_ on: Bool) {
        guard veil != on else { return }
        let motion = AppearanceStore.shared.motion
        withAnimation(.easeInOut(duration: motion.duration(on ? 0.12 : 0.22))) { veil = on }
    }

    fileprivate func setCreating(_ on: Bool, display: String) {
        withAnimation(AppearanceStore.shared.motion.ease(0.18)) {
            if on { creatingOn.insert(display) } else { creatingOn.remove(display) }
        }
    }

    fileprivate func setRemoving(_ on: Bool, space: CGSSpaceID) {
        withAnimation(AppearanceStore.shared.motion.ease(0.18)) {
            if on { removing.insert(space) } else { removing.remove(space) }
        }
    }
}

/// Entry points for creating and removing Spaces from the overview, the keyboard, the menu and
/// deep links. All main-thread.
enum OverviewSpaceControls {
    /// Grid reflow after a Space appears or disappears, at the theme's speed and bounce
    /// (`nil` under Reduce Motion: the grid snaps).
    static var reflow: Animation? { AppearanceStore.shared.motion.spring(response: 0.42) }

    /// Set to true once the host routes overview keys through `handleKey(_:)` (e.g. first line of
    /// `OverviewKeyboard.handle`). Until then a local monitor installed by the overview does it.
    static var hostRoutesKeys = false
    private static var monitor: Any?

    // MARK: - Create

    /// Adds a Desktop to `displayUUID` (the display under the pointer when nil), animates the
    /// new card in and selects it, so Return goes there.
    static func create(on displayUUID: String? = nil, then: ((SpaceRef) -> Void)? = nil) {
        guard let display = displayUUID ?? SpaceLifecycle.displayUnderMouse() else { return }
        let ui = SpaceLifecycleUI.shared
        ui.confirming = nil
        ui.setCreating(true, display: display)
        SpaceLifecycle.shared.create(on: display) { result in
            let model = SpacesModel.shared
            withAnimation(reflow) {
                ui.creatingOn.remove(display)
                model.refresh()
            }
            switch result {
            case .success(let id):
                if let index = model.visibleSpaces.firstIndex(where: { $0.id == id }) {
                    model.selection = index
                    let created = model.visibleSpaces[index]
                    let name = Store.shared.name(for: created)
                    let added = Panels.shared.mode == .overview
                        ? String(localized: "\(name) added — ↵ to go there") : String(localized: "\(name) added")
                    OverviewFeedback.shared.show(added, isError: false)
                    then?(created)
                }
                model.prefetchThumbnails()
            case .failure(let error):
                OverviewFeedback.shared.show(error.errorDescription ?? String(localized: "Couldn’t add a Desktop."), isError: true)
            }
        }
    }

    // MARK: - Remove

    /// Windows that would move if `space` were removed (windows pinned to every Space stay put).
    static func windowCount(of space: SpaceRef) -> Int {
        SpacesModel.shared.windows(on: space).filter { $0.spaceIDs.count == 1 }.count
    }

    /// "Its 3 windows move to Desktop 2." — nil when the Space is empty.
    /// `done`: the same, once it happened ("Its 3 windows moved to Desktop 2.").
    static func consequence(of space: SpaceRef, done: Bool = false) -> String? {
        let count = windowCount(of: space)
        guard count > 0 else { return nil }
        let destination = SpaceLifecycle.shared.neighbor(of: space).map { Store.shared.name(for: $0) }
            ?? String(localized: "another Desktop")
        return done ? String(localized: "Its \(count) windows moved to \(destination).")
                    : String(localized: "Its \(count) windows move to \(destination).")
    }

    /// First step of a removal: a Space with windows asks first, an empty one goes right away.
    /// `confirmed` skips the question (second ⌘⌫, the confirm button, deep links with `force`).
    static func requestRemove(_ space: SpaceRef, confirmed: Bool = false) {
        let ui = SpaceLifecycleUI.shared
        if let reason = SpaceLifecycle.shared.removability(of: space) {
            OverviewFeedback.shared.show(reason.errorDescription ?? String(localized: "That Space can’t be removed."), isError: true)
            return
        }
        if !confirmed, windowCount(of: space) > 0, ui.confirming != space.id {
            withAnimation(AppearanceStore.shared.motion.spring(response: 0.28)) {
                ui.swapping = nil
                ui.confirming = space.id
            }
            return
        }
        withAnimation(AppearanceStore.shared.motion.ease(0.15)) {
            ui.confirming = nil
            ui.swapping = nil
        }
        performRemove(space)
    }

    static func cancelRemove() {
        withAnimation(AppearanceStore.shared.motion.ease(0.15)) { SpaceLifecycleUI.shared.confirming = nil }
    }

    private static func performRemove(_ space: SpaceRef) {
        let ui = SpaceLifecycleUI.shared
        let name = Store.shared.name(for: space)
        let consequence = consequence(of: space, done: true)
        ui.setRemoving(true, space: space.id)
        SpaceLifecycle.shared.remove(space) { result in
            let model = SpacesModel.shared
            withAnimation(reflow) {
                ui.removing.remove(space.id)
                model.refresh()
            }
            switch result {
            case .success:
                let moved = consequence.map { " · " + $0 } ?? ""
                OverviewFeedback.shared.show(String(localized: "\(name) removed") + moved, isError: false)
                model.prefetchThumbnails()
            case .failure(let error):
                OverviewFeedback.shared.show(error.errorDescription ?? String(localized: "Couldn’t remove \(name)."), isError: true)
            }
        }
    }

    // MARK: - Keyboard

    /// ⌘N adds a Desktop on the display under the pointer; ⌘⌫ removes the selected Space (asks
    /// first when it has windows; ⌘⌫ again or Return confirms, Esc cancels). Overview only.
    static func handleKey(_ event: NSEvent) -> Bool {
        guard Panels.shared.mode == .overview else { return false }
        let ui = SpaceLifecycleUI.shared
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let model = SpacesModel.shared
        let selected = model.visibleSpaces[safe: model.selection]

        if ui.swapping != nil {
            switch event.keyCode {
            case 53: OverviewSpaceActions.cancelSwap(); return true                 // esc
            case 36, 76: OverviewSpaceActions.confirmSwap(); return true           // return
            default: break
            }
        }
        if let confirming = ui.confirming {
            switch event.keyCode {
            case 53: cancelRemove(); return true                                   // esc
            case 36, 76:                                                           // return
                if let space = model.spaces.first(where: { $0.id == confirming }) { requestRemove(space, confirmed: true) }
                return true
            default: break
            }
        }
        guard flags == .command else { return false }
        switch event.keyCode {
        case 45: // N
            create()
            return true
        case 51, 117: // delete, forward delete
            // While the search field holds text, ⌘⌫ keeps its text-editing meaning.
            guard model.filter.isEmpty, let selected else { return false }
            requestRemove(selected, confirmed: ui.confirming == selected.id)
            return true
        default:
            return false
        }
    }

    /// Idempotent; called from the overview's `onAppear`.
    static func installKeyMonitorIfNeeded() {
        SpaceLifecycleUI.shared.dropStaleConfirmation()
        guard monitor == nil, !hostRoutesKeys else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !hostRoutesKeys else { return event }
            return handleKey(event) ? nil : event
        }
    }

    static func showsAddTile(filter: String) -> Bool {
        filter.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// Commands for the menu and `altspace://space/...` links.
enum SpaceLifecycleCommands {
    /// `altspace://space/new` — a Desktop on the display under the pointer.
    static func createOnDisplayUnderMouse() {
        OverviewSpaceControls.create(on: nil)
    }

    /// `altspace://space/remove/<n>` — removes Space number `n` (global, Mission Control order).
    /// Without `force`, a Space holding windows only opens the overview with the question asked.
    static func remove(number: Int, force: Bool = false) {
        let model = SpacesModel.shared
        model.refresh()
        guard let space = model.spaces.first(where: { $0.number == number }) else {
            HotkeyLog.write("lifecycle remove \(number): no such Space (have \(model.spaces.count))")
            return
        }
        if !force, OverviewSpaceControls.windowCount(of: space) > 0 {
            Panels.shared.ensureOverview()
            if let index = model.visibleSpaces.firstIndex(of: space) { model.selection = index }
            OverviewSpaceControls.requestRemove(space)
            return
        }
        OverviewSpaceControls.requestRemove(space, confirmed: true)
    }
}

// MARK: - Grid pieces

extension AnyTransition {
    /// New cards grow in, removed ones shrink and fade.
    static var spaceCard: AnyTransition {
        .asymmetric(insertion: .scale(scale: 0.6).combined(with: .opacity),
                    removal: .scale(scale: 0.82).combined(with: .opacity))
    }
}

/// Hooks a card into the lifecycle: the "×" on the selected card, the "remove?" question, the
/// dimmed in-progress state, the grow-in / shrink-out transition and the matched-geometry reflow.
struct SpaceCardLifecycle: ViewModifier {
    let space: SpaceRef
    let isSelected: Bool
    let size: CGSize
    let namespace: Namespace.ID
    /// The windows the layout button arranges (dock order); empty hides it.
    var arrangeWindows: [WindowInfo] = []
    var snapEnabled = false

    @ObservedObject private var ui = SpaceLifecycleUI.shared
    @ObservedObject private var dock = OverviewDockUI.shared
    @SurfaceTokens(.overview) private var style

    func body(content: Content) -> some View {
        let isRemoving = ui.removing.contains(space.id)
        let isConfirming = ui.confirming == space.id
        let swapSource = ui.swapping?.target == space.id ? ui.swapping?.source : nil
        let reduceMotion = style.motion.reduceMotion
        // While this card's Arrange sheet is open its "×" and ⊞ step aside: the sheet's scrim
        // already covers them, and a stray "×" next to an open sheet invites the wrong click.
        let isArranging = dock.arranging == space.id
        let removable = SpaceLifecycle.shared.removability(of: space) == nil
        // Any desktop with windows (not full screen): when arranging is unavailable (Snap off,
        // too many windows…) the sheet says why and offers the fix.
        let arrangeable = !arrangeWindows.isEmpty && !space.isFullscreen
        content
            .opacity(isRemoving ? 0.45 : 1)
            .scaleEffect(isRemoving ? style.motion.scale(0.94) : 1)
            .overlay {
                if isConfirming {
                    RemoveConfirmation(space: space, size: size)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                } else if let swapSource {
                    SwapConfirmation(source: swapSource, target: space, size: size)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                } else if isRemoving {
                    ProgressView().controlSize(.small).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isSelected, !isRemoving, !isConfirming, swapSource == nil, !isArranging, removable || arrangeable {
                    // Inside the card, not hanging off the corner: the floating "×" read as a
                    // stray button and collided with the badge on the other side. The layout
                    // button sits beside it, so layouts are one click from the card itself.
                    HStack(spacing: 6) {
                        if arrangeable {
                            ArrangeSpaceButton(space: space, windows: arrangeWindows, cardWidth: size.width)
                        }
                        if removable {
                            RemoveSpaceButton(space: space, cardWidth: size.width)
                        }
                    }
                    .padding(8)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .animation(style.motion.spring(response: 0.26), value: isSelected)
            .matchedGeometryEffect(id: space.id, in: namespace)
            .transition(reduceMotion ? .opacity : .spaceCard)
    }
}

/// The round layout button beside the "×" on the selected card: opens the Arrange sheet (the
/// same one as the dock's ⊞), for any desktop, on screen or not.
struct ArrangeSpaceButton: View {
    let space: SpaceRef
    let windows: [WindowInfo]
    let cardWidth: CGFloat
    @ObservedObject private var placement = WindowLanding.shared
    @State private var hovering = false
    @SurfaceTokens(.overview) private var style

    var body: some View {
        let size = RemoveSpaceButton.diameter(for: cardWidth)
        let pending = placement.pendingLayout(for: space.id)
        let name = Store.shared.name(for: space)
        Button {
            OverviewDockUI.shared.toggleArrange(space, windows: windows)
        } label: {
            let shadow = style.shadow(2)
            Image(systemName: "rectangle.split.2x2")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(hovering || pending != nil ? style.accent : style.primaryText)
                .frame(width: size, height: size)
                // The selection tint over the scrim, so it stays legible on any wallpaper.
                .background(Circle().fill(hovering ? style.selectedFill : .clear))
                .background(Circle().fill(style.scrimColor.opacity(0.78)))
                .overlay(Circle().strokeBorder(hovering ? style.accent : style.foreground.opacity(0.35),
                                               lineWidth: max(1, style.borderWidth)))
                .shadow(color: shadow.color, radius: shadow.radius * 0.35, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(style.motion.ease(0.12), value: hovering)
        .help("Arrange windows")
        .accessibilityLabel("Arrange \(name)")
        .accessibilityHint(pending.map { String(localized: "\($0.title) applies when \(name) opens") }
                           ?? String(localized: "Opens the Arrange sheet for this desktop"))
    }
}

/// The round "×" hanging off a card's corner, like the native Mission Control's.
struct RemoveSpaceButton: View {
    let space: SpaceRef
    let cardWidth: CGFloat
    @State private var hovering = false
    @SurfaceTokens(.overview) private var style

    /// 26–28 pt: a clear target on every grid density (a smaller circle on dense grids was hard
    /// to hit and read as a badge). Shared by the ⊞ beside it so the pair matches.
    static func diameter(for cardWidth: CGFloat) -> CGFloat {
        min(28, max(26, cardWidth * 0.07)).rounded()
    }

    var body: some View {
        let size = Self.diameter(for: cardWidth)
        Button {
            OverviewSpaceControls.requestRemove(space)
        } label: {
            let shadow = style.shadow(2)
            Image(systemName: "xmark")
                .font(.system(size: size * 0.42, weight: .bold))
                // White on the destructive red; the scheme's ink on the scheme's scrim at rest.
                .foregroundStyle(hovering ? Color.white : style.primaryText)
                .frame(width: size, height: size)
                .background(Circle().fill(hovering ? Color(red: 0.86, green: 0.28, blue: 0.26) : style.scrimColor.opacity(0.78)))
                .overlay(Circle().strokeBorder(style.foreground.opacity(0.35), lineWidth: max(1, style.borderWidth)))
                .shadow(color: shadow.color, radius: shadow.radius * 0.35, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(style.motion.ease(0.12), value: hovering)
        .help("Remove \(Store.shared.name(for: space)) (⌘⌫)")
        .accessibilityLabel("Remove \(Store.shared.name(for: space))")
    }
}

/// "Remove Desktop 3? Its 4 windows move to Desktop 2." laid over the card, shrinking to what
/// fits: full sentence, title only, then just the two buttons on the smallest cards.
private struct RemoveConfirmation: View {
    let space: SpaceRef
    let size: CGSize
    @SurfaceTokens(.overview) private var style

    var body: some View {
        let name = Store.shared.name(for: space)
        let detail = OverviewSpaceControls.consequence(of: space)
        ZStack {
            RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
                .fill(style.scrimColor.opacity(0.78))
            ViewThatFits(in: .vertical) {
                content(title: String(localized: "Remove \(name)?"), detail: detail)
                content(title: String(localized: "Remove \(name)?"), detail: nil)
                buttons
            }
            .padding(10)
        }
        .overlay(RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
            .strokeBorder(style.border, lineWidth: max(1, style.borderWidth)))
        .accessibilityElement(children: .contain)
    }

    private func content(title: String, detail: String?) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(style.type.title)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let detail {
                Text(detail)
                    .font(style.type.body)
                    .foregroundStyle(style.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            buttons.padding(.top, 4)
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            SoftButton(title: "Cancel") { OverviewSpaceControls.cancelRemove() }
            SoftButton(title: "Remove", prominent: true) {
                OverviewSpaceControls.requestRemove(space, confirmed: true)
            }
        }
        .fixedSize()
    }
}

/// "Swap with Desktop 2? Windows, name, icon and colour change places." on the card another card
/// was dropped on, shrinking to what fits like `RemoveConfirmation`.
private struct SwapConfirmation: View {
    let source: CGSSpaceID
    let target: SpaceRef
    let size: CGSize
    @SurfaceTokens(.overview) private var style

    var body: some View {
        let sourceName = SpacesModel.shared.spaces.first { $0.id == source }.map { Store.shared.name(for: $0) } ?? String(localized: "that Space")
        let title = String(localized: "Swap with \(sourceName)?")
        let detail = String(localized: "Windows, name, icon and colour change places with \(Store.shared.name(for: target)).")
        ZStack {
            RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
                .fill(style.scrimColor.opacity(0.78))
            ViewThatFits(in: .vertical) {
                content(title: title, detail: detail)
                content(title: title, detail: nil)
                buttons
            }
            .padding(10)
        }
        .overlay(RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
            .strokeBorder(style.accent, lineWidth: max(1.5, style.borderWidth)))
        .accessibilityElement(children: .contain)
    }

    private func content(title: String, detail: String?) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(style.type.title)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let detail {
                Text(detail)
                    .font(style.type.body)
                    .foregroundStyle(style.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            buttons.padding(.top, 4)
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            SoftButton(title: "Cancel") { OverviewSpaceActions.cancelSwap() }
            SoftButton(title: "Swap", prominent: true) { OverviewSpaceActions.confirmSwap() }
        }
        .fixedSize()
    }
}

/// The "+" cell at the end of a display's grid. Same footprint as a card, so it never clips and
/// never shrinks to a speck whatever the grid density; its content scales with the cell.
struct AddSpaceTile: View {
    let displayUUID: String
    let spaceCount: Int
    let size: CGSize
    let namespace: Namespace.ID

    @ObservedObject private var ui = SpaceLifecycleUI.shared
    @State private var hovering = false
    @State private var dropTargeted = false
    @SurfaceTokens(.overview) private var style

    var body: some View {
        let busy = ui.creatingOn.contains(displayUUID)
        let full = spaceCount >= SpaceLifecycle.maxSpacesPerDisplay
        let lit = hovering && !full
        let labelHeight = SpaceCard.labelHeight(for: style)
        let preview = max(0, size.height - labelHeight)
        let icon = min(40, max(16, min(size.width, preview) * 0.16))

        Button {
            guard !busy, !full else { return }
            OverviewSpaceControls.create(on: displayUUID)
        } label: {
            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
                        .fill(lit ? style.controlFill : style.foreground.opacity(0.035))
                    RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
                        .strokeBorder(style.foreground.opacity(lit ? 0.42 : max(0.2, style.shape.borderOpacity)),
                                      style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                    if busy {
                        ProgressView().controlSize(icon > 28 ? .regular : .small)
                            .transition(.opacity)
                    } else {
                        Image(systemName: full ? "nosign" : "plus")
                            .font(.system(size: icon, weight: .light))
                            .foregroundStyle(full ? style.quaternaryText : (hovering ? style.primaryText : style.secondaryText))
                            .scaleEffect(lit ? style.motion.scale(1.08) : 1)
                            .transition(.opacity)
                    }
                }
                .frame(height: preview)
                Text(full ? String(localized: "Limit of \(SpaceLifecycle.maxSpacesPerDisplay)")
                          : (busy ? String(localized: "Adding…") : String(localized: "New Desktop")))
                    .font(style.type.label)
                    .foregroundStyle(full ? style.quaternaryText : style.secondaryText)
                    .legible(style)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(height: labelHeight)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(full)
        .onHover { hovering = $0 }
        // Dropping a window here creates the Space and leaves the window on it.
        .onDrop(of: [OverviewDragPayload.contentType], isTargeted: $dropTargeted) { providers in
            guard !busy, !full, let provider = providers.first else { return false }
            _ = provider.loadDataRepresentation(forTypeIdentifier: OverviewDragPayload.typeIdentifier) { data, _ in
                guard let data, let string = OverviewDragPayload.string(from: data),
                      let wid = OverviewDragPayload.windowID(from: string) else { return }
                DispatchQueue.main.async {
                    OverviewSpaceControls.create(on: displayUUID) { created in
                        guard let window = SpacesModel.shared.windows.first(where: { $0.id == wid }) else { return }
                        OverviewWindowActions.move(window, to: created)
                    }
                }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
                    .strokeBorder(style.foreground.opacity(0.55), lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .animation(style.motion.ease(0.15), value: hovering)
        .animation(style.motion.ease(0.18), value: busy)
        .frame(width: size.width, height: size.height)
        .matchedGeometryEffect(id: "add-\(displayUUID)", in: namespace)
        .help(full ? String(localized: "macOS allows \(SpaceLifecycle.maxSpacesPerDisplay) Spaces per display")
                   : String(localized: "New Desktop (⌘N)"))
        .accessibilityLabel(full ? String(localized: "Desktop limit reached") : String(localized: "New Desktop"))
    }
}

/// Darkens (on light themes: whitens) the overview's translucent backdrop while the native
/// Mission Control runs under it.
struct SpaceLifecycleVeil: View {
    let style: SurfaceStyle
    @ObservedObject private var ui = SpaceLifecycleUI.shared

    var body: some View {
        Rectangle()
            .fill(style.scrimColor.opacity(ui.veil ? 0.45 : 0))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
