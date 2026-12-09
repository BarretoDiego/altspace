import SwiftUI
import AppKit

enum Design {
    static let panelRadius: CGFloat = 22
    static let cardRadius: CGFloat = 14
    static let gap: CGFloat = 18

    static var backdrop: some View {
        VisualEffect(material: .hudWindow, blending: .behindWindow)
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}

/// Shown while Accessibility or Screen Recording is missing.
struct PermissionBanner: View {
    let needsAccessibility: Bool
    let needsScreen: Bool
    let grant: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(.orange)
            Text(needsAccessibility
                 ? "AltSpace needs Accessibility to catch its shortcuts."
                 : "Grant Screen Recording so the previews can show your windows.")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
            Spacer()
            Button("Open Settings", action: grant)
                .buttonStyle(.borderless)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}
