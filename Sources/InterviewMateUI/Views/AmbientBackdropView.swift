import AppKit
import InterviewMateCore
import SwiftUI

/// Stealth-compliant surface backdrop supporting both Matte Obsidian and Frosted Glass
/// inside the single `StealthPanel` — ZERO child windows, ZERO native sheets/popovers.
///
/// In live execution, `.frostedGlass` hosts a single in-panel `NSVisualEffectView`
/// (`.hudWindow`, `.behindWindow`, `.active`) layered beneath a smoked obsidian scrim so
/// monochrome text stays crisp over bright white browser/IDE backgrounds.
/// In `--render-preview` (`ImageRenderer`), falls back to a faithful SwiftUI frosted-glass
/// visual layer because `ImageRenderer` does not rasterize AppKit `NSVisualEffectView`.
struct AmbientBackdropView: View {
    let surfaceStyle: AmbientSurfaceStyle
    let cornerRadius: CGFloat
    var stateAccent: Color? = nil
    var isPreviewMode: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let borderColor: Color = {
            if let stateAccent {
                return stateAccent.opacity(surfaceStyle == .frostedGlass ? 0.40 : 0.30)
            }
            return surfaceStyle == .frostedGlass ? Color.white.opacity(0.18) : HUDTheme.borderOuter
        }()

        ZStack {
            switch surfaceStyle {
            case .matteObsidian:
                HUDTheme.canvas.opacity(0.94)

            case .frostedGlass:
                if isPreviewMode {
                    previewFrostedGlassSurface
                } else {
                    StealthVisualEffectBackdrop(cornerRadius: cornerRadius)
                        .allowsHitTesting(false)
                    // Smoked obsidian legibility scrim over live wallpaper/editor blur
                    HUDTheme.canvas.opacity(0.50)
                }

                // Subtle top specular inner sheen for realistic frosted glass edge
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.10),
                        Color.white.opacity(0.025),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(borderColor, lineWidth: 0.9)
        )
    }

    private var previewFrostedGlassSurface: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.115, green: 0.135, blue: 0.180).opacity(0.84),
                    Color(red: 0.070, green: 0.082, blue: 0.115).opacity(0.88),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [
                    Color.white.opacity(0.11),
                    Color.white.opacity(0.02),
                    Color.clear,
                ],
                center: .topLeading,
                startRadius: 4,
                endRadius: 280
            )
        }
    }
}

/// Pure in-window `NSVisualEffectView` wrapper (inherits parent `StealthPanel` sharingType == `.none`
/// and spawns ZERO auxiliary windows).
private struct StealthVisualEffectBackdrop: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != .hudWindow {
            nsView.material = .hudWindow
        }
        if nsView.blendingMode != .behindWindow {
            nsView.blendingMode = .behindWindow
        }
        if nsView.state != .active {
            nsView.state = .active
        }
        if nsView.layer?.cornerRadius != cornerRadius {
            nsView.layer?.cornerRadius = cornerRadius
        }
        if nsView.layer?.masksToBounds != true {
            nsView.layer?.masksToBounds = true
        }
    }
}
