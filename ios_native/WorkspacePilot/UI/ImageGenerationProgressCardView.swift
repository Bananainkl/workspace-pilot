import SwiftUI

/// ChatGPT-style animated progress card shown inline inside the chat stream while
/// `generate_image` is rendering. Uses `ImageGenShader.metal` (`imageGenAurora`) for
/// smooth GPU aurora clouds, top-to-bottom latent focus scan, evolving Hong Kong Traditional
/// Chinese stage copy, and a monospaced elapsed timer (all Reduce Motion safe).
struct ImageGenerationProgressCardView: View {
    let aspectRatio: String
    let promptPreview: String?
    let palette: WorkspacePilotPalette

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()

    private var numericRatio: CGFloat {
        switch aspectRatio {
        case "2:3": return 2.0 / 3.0
        case "3:2": return 3.0 / 2.0
        default: return 1.0
        }
    }

    private var targetMaxWidth: CGFloat {
        switch aspectRatio {
        case "2:3": return 268
        case "3:2": return 348
        default: return 312
        }
    }

    private var seedValue: Float {
        let scalarSum = (promptPreview ?? aspectRatio).unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) % 997 }
        return Float(scalarSum) * 0.037 + 1.3
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        TimelineView(.animation(minimumInterval: nil, paused: reduceMotion)) { context in
            let elapsed = max(0.0, context.date.timeIntervalSince(startedAt))
            let progress = reduceMotion ? 0.45 : min(0.92, 1.0 - exp(-elapsed / 9.5))
            let phaseText = Self.stageText(for: elapsed)
            let isLight: Float = (colorScheme == .dark) ? 0.0 : 1.0

            Color.clear
                .aspectRatio(numericRatio, contentMode: .fit)
                .frame(maxWidth: targetMaxWidth)
                .overlay {
                    GeometryReader { geo in
                        let w = max(Float(geo.size.width), 1.0)
                        let h = max(Float(geo.size.height), 1.0)
                        ZStack {
                            if reduceMotion {
                                staticFallbackBackground
                            } else {
                                Rectangle()
                                    .fill(.white)
                                    .colorEffect(
                                        Shader(
                                            function: ShaderFunction(library: .default, name: "imageGenAurora"),
                                            arguments: [
                                                .float4(w, h, isLight, 0),
                                                .float4(Float(elapsed.truncatingRemainder(dividingBy: 1000)), Float(progress), seedValue, 0),
                                            ]
                                        )
                                    )
                            }

                            // ChatGPT-style frosted haze stronger below the descending focus line.
                            Rectangle()
                                .fill(.ultraThinMaterial)
                                .opacity(colorScheme == .dark ? 0.24 : 0.30)
                                .mask {
                                    LinearGradient(
                                        stops: [
                                            .init(color: .white.opacity(0.18), location: 0.0),
                                            .init(color: .white.opacity(0.24), location: max(0.02, min(0.94, progress - 0.12))),
                                            .init(color: .white, location: max(0.05, min(0.98, progress + 0.14))),
                                            .init(color: .white, location: 1.0),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                }
                                .allowsHitTesting(false)

                            // Bottom readability scrim
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.16), location: 0.62),
                                    .init(color: Color.black.opacity(colorScheme == .dark ? 0.62 : 0.32), location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .allowsHitTesting(false)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let prompt = promptPreview?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !prompt.isEmpty {
                            Text(prompt)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 4)
                        }

                        HStack(spacing: 8) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: !reduceMotion)

                            Text(phaseText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .contentTransition(.interpolate)

                            Spacer(minLength: 6)

                            Text(String(format: "%.1fs", elapsed))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white.opacity(0.90))
                                .contentTransition(.numericText())
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.32), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6))
                    }
                    .padding(14)
                }
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(colorScheme == .dark ? 0.28 : 0.65), location: 0.0),
                                .init(color: palette.hairline, location: 0.55),
                                .init(color: Color.white.opacity(colorScheme == .dark ? 0.14 : 0.35), location: 1.0),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                )
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.10), radius: 16, x: 0, y: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在生成圖片，\(aspectRatio)")
        .accessibilityIdentifier("image_generation_progress_card")
    }

    private var staticFallbackBackground: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [
                    Color(red: 0.06, green: 0.08, blue: 0.18),
                    Color(red: 0.14, green: 0.39, blue: 0.92).opacity(0.75),
                    Color(red: 0.49, green: 0.30, blue: 1.00).opacity(0.65),
                    Color(red: 0.96, green: 0.62, blue: 0.42).opacity(0.55),
                ]
                : [
                    Color(red: 0.957, green: 0.965, blue: 0.984),
                    Color(red: 0.576, green: 0.773, blue: 0.992).opacity(0.72),
                    Color(red: 0.769, green: 0.710, blue: 0.992).opacity(0.68),
                    Color(red: 0.992, green: 0.729, blue: 0.455).opacity(0.58),
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func stageText(for elapsed: TimeInterval) -> String {
        if elapsed < 3.0 {
            return "正在構思畫面構圖…"
        } else if elapsed < 7.0 {
            return "正在描繪光影與色彩…"
        } else if elapsed < 12.0 {
            return "正在精修細節與質感…"
        } else {
            return "即將完成高清渲染…"
        }
    }
}
