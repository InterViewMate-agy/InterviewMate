import SwiftUI

/// Isolated leaf organic 5-bar waveform subscribing directly to `AudioMeterState`
/// so 10–20 Hz audio updates invalidate ONLY this tiny leaf view (never parent HUD views).
/// Respects `@Environment(\.accessibilityReduceMotion)` and `--render-preview`.
struct AmbientWaveformView: View {
    let meter: AudioMeterState
    let isListening: Bool
    let isThinking: Bool
    var isPreviewMode: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let barWeights: [Double] = [0.46, 0.84, 1.0, 0.78, 0.50]

    var body: some View {
        Group {
            if isThinking && !reduceMotion && !isPreviewMode {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                    waveformCanvas(phase: context.date.timeIntervalSinceReferenceDate * 4.2)
                }
            } else {
                waveformCanvas(phase: 0.75)
            }
        }
        .frame(width: 19, height: 12)
        .accessibilityHidden(true)
    }

    private func waveformCanvas(phase: Double) -> some View {
        let level = Double(min(1.0, max(0.0, meter.level)))
        let isWarning = meter.isWarning

        return Canvas { context, size in
            let count = barWeights.count
            let barWidth: CGFloat = 2.1
            let spacing: CGFloat = 2.0
            let totalWidth = CGFloat(count) * barWidth + CGFloat(count - 1) * spacing
            let startX = (size.width - totalWidth) * 0.5

            let fillColor: Color = {
                if isThinking {
                    return HUDTheme.accent
                }
                if isListening {
                    return isWarning ? HUDTheme.statusAmber : HUDTheme.statusGreen
                }
                return Color.white.opacity(0.28)
            }()

            for idx in 0..<count {
                let normalizedHeight: Double
                if isThinking {
                    if reduceMotion || isPreviewMode {
                        normalizedHeight = 0.35 + 0.45 * barWeights[idx]
                    } else {
                        let wave = 0.5 + 0.5 * sin(phase + Double(idx) * 0.85)
                        normalizedHeight = 0.28 + 0.68 * wave * (0.65 + 0.35 * barWeights[idx])
                    }
                } else if isListening {
                    let dynamic = max(0.18, min(1.0, level * barWeights[idx] + 0.20 * barWeights[idx]))
                    normalizedHeight = dynamic
                } else {
                    normalizedHeight = 0.24 + 0.10 * barWeights[idx]
                }

                let barHeight = max(2.4, CGFloat(normalizedHeight) * size.height)
                let x = startX + CGFloat(idx) * (barWidth + spacing)
                let y = (size.height - barHeight) * 0.5
                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)
                context.fill(path, with: .color(fillColor))
            }
        }
    }
}
