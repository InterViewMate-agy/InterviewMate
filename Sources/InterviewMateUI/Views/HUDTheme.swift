import SwiftUI

/// Calm, minimalist matte obsidian HUD design system (Raycast / Apple HUD aesthetic).
/// 90% monochrome surfaces & typography; color strictly reserved for semantic status dots,
/// active CTA focus (`#6CA6FF`), and muted green/red code diff lines.
enum HUDTheme {
    // Matte obsidian surfaces
    static let canvas = Color(red: 0.047, green: 0.055, blue: 0.075)         // #0C0E13
    static let canvasOverlay = Color(red: 0.059, green: 0.067, blue: 0.090)  // #0F1117
    static let surfaceCode = Color(red: 0.031, green: 0.039, blue: 0.059)    // #080A0F
    static let surfaceSubtle = Color.white.opacity(0.045)
    static let surfaceHover = Color.white.opacity(0.085)
    static let surfaceChip = Color.white.opacity(0.058)
    static let surfaceInput = Color.white.opacity(0.045)

    // Hairline borders & dividers (single hairline only — never double-nested)
    static let hairline = Color.white.opacity(0.075)
    static let borderOuter = Color.white.opacity(0.105)
    static let borderInput = Color.white.opacity(0.095)

    // Monochrome text hierarchy
    static let textPrimary = Color.white.opacity(0.93)
    static let textSecondary = Color.white.opacity(0.58)
    static let textMuted = Color.white.opacity(0.36)

    // Restrained semantic accents
    static let accent = Color(red: 0.424, green: 0.651, blue: 1.0)           // #6CA6FF
    static let accentSoft = Color(red: 0.424, green: 0.651, blue: 1.0).opacity(0.15)
    static let statusGreen = Color(red: 0.220, green: 0.800, blue: 0.520)    // stealth / live dot & diff +
    static let statusAmber = Color(red: 0.920, green: 0.700, blue: 0.280)    // warnings
    static let statusRed = Color(red: 0.900, green: 0.410, blue: 0.460)      // errors & diff -

    // Restrained syntax palette (high contrast, zero garish neon)
    static let syntaxKeyword = Color(red: 0.725, green: 0.785, blue: 0.965)
    static let syntaxType = Color(red: 0.600, green: 0.820, blue: 0.945)
    static let syntaxString = Color(red: 0.620, green: 0.840, blue: 0.705)
    static let syntaxNumber = Color(red: 0.880, green: 0.765, blue: 0.585)
    static let syntaxComment = Color.white.opacity(0.36)
    static let syntaxPlain = Color.white.opacity(0.87)

    // Geometry
    static let windowCornerRadius: CGFloat = 14
    static let drawerCornerRadius: CGFloat = 12
    static let defaultHUDSize = CGSize(width: 780, height: 560)
}

/// Borderless quiet icon/text button with subtle hover fill (ZERO hard pill outlines).
struct QuietGhostButton: View {
    var systemImage: String? = nil
    var label: String? = nil
    var shortcut: String? = nil
    var tint: Color = HUDTheme.textSecondary
    var hoverTint: Color = HUDTheme.textPrimary
    var isActive: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: .medium))
                }
                if let label {
                    Text(label)
                        .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                        .lineLimit(1)
                }
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                        .lineLimit(1)
                }
            }
            .fixedSize()
            .foregroundStyle(isActive ? HUDTheme.textPrimary : (isHovering ? hoverTint : tint))
            .padding(.horizontal, label == nil && shortcut == nil ? 6.5 : 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? HUDTheme.surfaceHover : (isHovering ? HUDTheme.surfaceSubtle : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

/// Calm monochrome ghost capsule chip (NO colored outlines).
struct QuietChipButton: View {
    var systemImage: String? = nil
    let label: String
    var shortcut: String? = nil
    var isSelected: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isSelected ? HUDTheme.accent : HUDTheme.textSecondary)
                }
                Text(label)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? HUDTheme.textPrimary : Color.white.opacity(isHovering && !isDisabled ? 0.90 : 0.74))
                    .lineLimit(1)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                        .lineLimit(1)
                }
            }
            .fixedSize()
            .padding(.horizontal, 9.5)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? HUDTheme.accentSoft : (isHovering && !isDisabled ? HUDTheme.surfaceHover : HUDTheme.surfaceChip))
            )
            .opacity(isDisabled ? 0.50 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

/// Primary restrained action CTA button (soft `#6CA6FF` accent fill).
struct QuietPrimaryButton: View {
    var systemImage: String? = nil
    let label: String
    var isLoading: Bool = false
    var isDestructive: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let baseColor = isDestructive ? HUDTheme.statusRed : HUDTheme.accent
        return Button(action: action) {
            HStack(spacing: 5.5) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(baseColor)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(isDisabled ? HUDTheme.textMuted : (isDestructive ? HUDTheme.statusRed : HUDTheme.textPrimary))
            .padding(.horizontal, 12)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(
                        isDisabled
                            ? HUDTheme.surfaceSubtle
                            : baseColor.opacity(isHovering ? 0.28 : 0.20)
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isLoading)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

/// 100% inline calm monochrome segmented control — NEVER spawns native macOS popup menus or child windows.
struct InlineSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    let onSelect: (Option) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    onSelect(option)
                } label: {
                    Text(title(option))
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? HUDTheme.textPrimary : HUDTheme.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .fill(isSelected ? Color.white.opacity(0.11) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(HUDTheme.surfaceSubtle)
        )
    }
}

/// Calm inline toggle row rendered purely with SwiftUI shapes.
struct InlineToggleRow: View {
    let title: String
    var subtitle: String? = nil
    let isOn: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        Button {
            onToggle(!isOn)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HUDTheme.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(HUDTheme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(isOn ? HUDTheme.accent : Color.white.opacity(0.14))
                        .frame(width: 32, height: 18)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 14, height: 14)
                        .padding(2)
                }
                .animation(.easeInOut(duration: 0.14), value: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Calm flat inline drawer header with generous padding and bottom hairline only.
struct InlineDrawerHeader: View {
    let title: String
    var subtitle: String? = nil
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HUDTheme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(HUDTheme.textMuted)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button(action: onClose) {
                HStack(spacing: 4) {
                    Text("Esc")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(HUDTheme.textMuted)
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(HUDTheme.textSecondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(HUDTheme.surfaceSubtle)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

/// Calm subtle inline tag (zero bright neon borders).
struct QuietTag: View {
    let text: String
    var dotColor: Color? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
            }
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HUDTheme.textSecondary)
                .lineLimit(1)
        }
        .fixedSize()
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(HUDTheme.surfaceChip)
        )
    }
}

/// Styled single-line text input that works cleanly in both live editing and static preview renders.
struct InlineTextFieldBox: View {
    let placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var isPreviewMode: Bool = false
    var monospaced: Bool = false
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        Group {
            if isPreviewMode {
                HStack {
                    if text.isEmpty {
                        Text(placeholder)
                            .foregroundStyle(HUDTheme.textMuted)
                    } else if isSecure {
                        Text(String(repeating: "•", count: min(26, max(12, text.count))))
                            .foregroundStyle(HUDTheme.textPrimary)
                    } else {
                        Text(text)
                            .foregroundStyle(HUDTheme.textPrimary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .font(monospaced ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
            } else if isSecure {
                SecureField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(monospaced ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                    .foregroundStyle(HUDTheme.textPrimary)
                    .onSubmit { onSubmit?() }
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(monospaced ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                    .foregroundStyle(HUDTheme.textPrimary)
                    .onSubmit { onSubmit?() }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .fill(HUDTheme.surfaceInput)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(HUDTheme.borderInput, lineWidth: 0.75)
        )
    }
}

/// Styled multi-line text editor that renders cleanly in both live AppKit HUD and static previews.
struct InlineTextEditorBox: View {
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = 72
    var isPreviewMode: Bool = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if isPreviewMode {
                Text(text.isEmpty ? placeholder : text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(text.isEmpty ? HUDTheme.textMuted : HUDTheme.textPrimary)
                    .lineSpacing(2.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
            } else {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HUDTheme.textMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HUDTheme.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
            }
        }
        .frame(height: height, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .fill(HUDTheme.surfaceInput)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(HUDTheme.borderInput, lineWidth: 0.75)
        )
    }
}

/// Renders a real `ScrollView` during interactive app execution, and a top-aligned
/// clipped viewport during static `ImageRenderer` preview export (since macOS
/// `NSScrollView`-backed `ScrollView` renders empty in `ImageRenderer`).
struct PreviewSafeScrollView<Content: View>: View {
    let axes: Axis.Set
    let showsIndicators: Bool
    let isPreviewMode: Bool
    @ViewBuilder let content: () -> Content

    init(
        _ axes: Axis.Set = .vertical,
        showsIndicators: Bool = true,
        isPreviewMode: Bool,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.axes = axes
        self.showsIndicators = showsIndicators
        self.isPreviewMode = isPreviewMode
        self.content = content
    }

    var body: some View {
        if isPreviewMode {
            if axes == .horizontal {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
            } else {
                Color.clear
                    .overlay(alignment: .topLeading) {
                        content()
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .clipped()
            }
        } else {
            ScrollView(axes, showsIndicators: showsIndicators) {
                content()
            }
        }
    }
}
