import SwiftUI
import UIKit

/// iOS / iPadOS 27 fluid spring physics (WWDC23 Animate with Springs), Reduce Motion guard,
/// touch-down press feedback, rubber-banding, and pre-warmed tactile engine.
enum WorkspacePilotMotion {
    static let snappy = Animation.spring(duration: 0.28, bounce: 0.14)
    static let bouncy = Animation.spring(duration: 0.36, bounce: 0.26)
    static let drawer = Animation.spring(duration: 0.36, bounce: 0.0)
    static let popover = Animation.spring(duration: 0.32, bounce: 0.16)
    static let smooth = Animation.spring(duration: 0.42, bounce: 0.0)
    static let gentle = Animation.spring(duration: 0.50, bounce: 0.0)
    static let interactive = Animation.spring(duration: 0.22, bounce: 0.20)

    /// Apple Fluid Interfaces progressive edge rubber-banding formula.
    static func rubberband(_ overshoot: CGFloat, dimension: CGFloat, constant: CGFloat = 0.55) -> CGFloat {
        let d = max(1, dimension)
        return (overshoot * d * constant) / (d + constant * abs(overshoot))
    }

    @MainActor
    static func perform(
        _ animation: Animation = WorkspacePilotMotion.snappy,
        reduceMotion: Bool,
        _ body: () -> Void
    ) {
        if reduceMotion {
            body()
        } else {
            withAnimation(animation, body)
        }
    }
}

/// Immediate touch-down tactile scale button style with spring release (WWDC Fluid Interfaces).
struct WorkspacePilotSpringPressButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.93
    var pressedOpacity: Double = 0.86

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1.0 : pressedScale)
            .opacity(configuration.isPressed ? pressedOpacity : 1.0)
            .animation(
                configuration.isPressed
                    ? .easeOut(duration: 0.10)
                    : (reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.26, bounce: 0.22)),
                value: configuration.isPressed
            )
    }
}

/// Subtle press feedback style for menu rows, navigation cells, and full-width list items.
struct WorkspacePilotRowPressButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.985

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1.0 : pressedScale)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(
                configuration.isPressed
                    ? .easeOut(duration: 0.08)
                    : (reduceMotion ? .easeOut(duration: 0.10) : .spring(duration: 0.22, bounce: 0.0)),
                value: configuration.isPressed
            )
    }
}

/// Compositor-only entrance motion for newly appended chat bubbles (skipped for history).
/// Never starts at `opacity: 0` so rapid session switches or coalesced `onAppear` can never leave invisible bubbles.
struct WorkspacePilotMessageEntranceModifier: ViewModifier {
    let isUser: Bool
    let animate: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        let shouldAnimate = animate && !reduceMotion
        content
            .opacity(1.0)
            .scaleEffect(!shouldAnimate || appeared ? 1.0 : 0.985, anchor: isUser ? .bottomTrailing : .bottomLeading)
            .offset(y: !shouldAnimate || appeared ? 0 : 6)
            .onAppear {
                guard shouldAnimate, !appeared else { return }
                withAnimation(WorkspacePilotMotion.smooth) {
                    appeared = true
                }
            }
    }
}

@MainActor
final class WorkspacePilotHaptics {
    static let shared = WorkspacePilotHaptics()
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let selection = UISelectionFeedbackGenerator()
    private let notification = UINotificationFeedbackGenerator()

    private init() {
        lightImpact.prepare()
        selection.prepare()
    }

    func tick() {
        selection.selectionChanged()
        selection.prepare()
    }

    func tap() {
        lightImpact.impactOccurred(intensity: 0.7)
        lightImpact.prepare()
    }

    func impact() {
        mediumImpact.impactOccurred(intensity: 0.85)
        mediumImpact.prepare()
    }

    func success() {
        notification.notificationOccurred(.success)
    }
}

/// Minimalist line-art sitting cat brand mark rendered from the official Workspace Pilot template asset.
struct WorkspacePilotCatSketchMark: View {
    var size: CGFloat = 24
    let palette: WorkspacePilotPalette
    var animated: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        let breathing = animated && !reduceMotion && pulse
        Image("WorkspacePilotCatSketch")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(palette.primaryText)
            .frame(width: size, height: size)
            .scaleEffect(breathing ? 1.07 : 1.0)
            .rotationEffect(.degrees(breathing ? 2.5 : (animated && !reduceMotion ? -2.5 : 0.0)))
            .opacity(breathing ? 0.78 : 1.0)
            .onAppear {
                guard animated && !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
            .onChange(of: animated) { _, nowAnimating in
                if nowAnimating && !reduceMotion {
                    withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                        pulse = true
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.22)) {
                        pulse = false
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

/// Exact Reference 1 bottom royal-navy ambient glow radiating upward beneath the composer
/// while keeping the top half pure pitch-black `#000000` (Dark) or crisp `#FFFFFF` (Light).
struct WorkspacePilotGeminiAmbientCanvas: View {
    let palette: WorkspacePilotPalette
    var showAura: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            palette.background

            Group {
                if colorScheme == .dark {
                    // Pure OLED black top fading into deep royal-indigo sapphire behind composer
                    LinearGradient(
                        stops: [
                            .init(color: Color.black, location: 0.0),
                            .init(color: Color.black, location: 0.34),
                            .init(color: Color(red: 0.024, green: 0.047, blue: 0.145), location: 0.56),
                            .init(color: Color(red: 0.067, green: 0.141, blue: 0.416), location: 0.80),
                            .init(color: Color(red: 0.086, green: 0.173, blue: 0.478), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    RadialGradient(
                        colors: [
                            Color(red: 0.141, green: 0.275, blue: 0.722).opacity(0.68),
                            Color(red: 0.067, green: 0.133, blue: 0.388).opacity(0.28),
                            Color.clear,
                        ],
                        center: UnitPoint(x: 0.5, y: 0.76),
                        startRadius: 24,
                        endRadius: 360
                    )
                } else {
                    LinearGradient(
                        stops: [
                            .init(color: Color.white, location: 0.0),
                            .init(color: Color.white, location: 0.42),
                            .init(color: Color(red: 0.922, green: 0.949, blue: 1.0), location: 0.78),
                            .init(color: Color(red: 0.835, green: 0.898, blue: 0.996), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .opacity(showAura && contrast != .increased ? 1.0 : 0.0)
            .animation(reduceMotion ? nil : WorkspacePilotMotion.smooth, value: showAura)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Pixel-Exact Custom Gemini Vector Icons (References 1 & 2)

/// Two horizontal rounded bars (`=`) matching Reference 1 top-left menu button.
struct WorkspacePilotTwoLineMenuIcon: View {
    var color: Color
    var body: some View {
        VStack(spacing: 5.5) {
            Capsule().fill(color).frame(width: 17, height: 1.8)
            Capsule().fill(color).frame(width: 17, height: 1.8)
        }
        .accessibilityHidden(true)
    }
}

/// Dashed circle enclosing a diagonal compose pencil matching Reference 1 top-right icon.
struct WorkspacePilotDashedComposeIcon: View {
    var color: Color
    var body: some View {
        ZStack {
            Circle()
                .stroke(
                    color,
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [1.4, 3.3])
                )
                .frame(width: 21, height: 21)
            Image(systemName: "pencil")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .offset(x: 1, y: -1)
        }
        .accessibilityHidden(true)
    }
}

/// Speaking profile silhouette + 3 curved sound waves matching Reference 1 rightmost composer button.
struct WorkspacePilotGeminiVoiceWaveIcon: View {
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            // Side-profile speaking head outline (left half)
            var head = Path()
            head.move(to: CGPoint(x: w * 0.24, y: h * 0.80))
            head.addQuadCurve(
                to: CGPoint(x: w * 0.30, y: h * 0.62),
                control: CGPoint(x: w * 0.24, y: h * 0.70)
            )
            head.addQuadCurve(
                to: CGPoint(x: w * 0.22, y: h * 0.38),
                control: CGPoint(x: w * 0.16, y: h * 0.50)
            )
            head.addQuadCurve(
                to: CGPoint(x: w * 0.42, y: h * 0.22),
                control: CGPoint(x: w * 0.24, y: h * 0.20)
            )
            head.addQuadCurve(
                to: CGPoint(x: w * 0.54, y: h * 0.42),
                control: CGPoint(x: w * 0.56, y: h * 0.26)
            )
            head.addLine(to: CGPoint(x: w * 0.59, y: h * 0.52))
            head.addLine(to: CGPoint(x: w * 0.54, y: h * 0.55))
            head.addQuadCurve(
                to: CGPoint(x: w * 0.50, y: h * 0.68),
                control: CGPoint(x: w * 0.55, y: h * 0.63)
            )
            head.addQuadCurve(
                to: CGPoint(x: w * 0.42, y: h * 0.80),
                control: CGPoint(x: w * 0.42, y: h * 0.73)
            )
            ctx.stroke(
                head,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )

            // 3 curved radiating sound wave arcs (right half)
            let cx = w * 0.58
            let cy = h * 0.50
            for (r, sweep) in [(w * 0.10, 0.46), (w * 0.19, 0.56), (w * 0.28, 0.64)] {
                var arc = Path()
                arc.addArc(
                    center: CGPoint(x: cx, y: cy),
                    radius: r,
                    startAngle: .radians(-sweep),
                    endAngle: .radians(sweep),
                    clockwise: false
                )
                ctx.stroke(
                    arc,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
                )
            }
        }
        .frame(width: 21, height: 21)
        .accessibilityHidden(true)
    }
}

/// Upright thin-stroke outline thumbtack matching Reference 2 pinned session rows.
struct WorkspacePilotPinOutlineIcon: View {
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var path = Path()
            // Top flat cap
            path.move(to: CGPoint(x: w * 0.28, y: h * 0.14))
            path.addLine(to: CGPoint(x: w * 0.72, y: h * 0.14))
            // Right stem flaring to flange
            path.move(to: CGPoint(x: w * 0.64, y: h * 0.14))
            path.addLine(to: CGPoint(x: w * 0.64, y: h * 0.44))
            path.addLine(to: CGPoint(x: w * 0.78, y: h * 0.60))
            path.addLine(to: CGPoint(x: w * 0.22, y: h * 0.60))
            path.addLine(to: CGPoint(x: w * 0.36, y: h * 0.44))
            path.addLine(to: CGPoint(x: w * 0.36, y: h * 0.14))
            // Bottom needle
            path.move(to: CGPoint(x: w * 0.50, y: h * 0.60))
            path.addLine(to: CGPoint(x: w * 0.50, y: h * 0.90))
            ctx.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

/// Thin-stroke rounded funnel matching Reference 2 `全部` filter icon.
struct WorkspacePilotFunnelOutlineIcon: View {
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var path = Path()
            path.move(to: CGPoint(x: w * 0.14, y: h * 0.20))
            path.addLine(to: CGPoint(x: w * 0.86, y: h * 0.20))
            path.addQuadCurve(
                to: CGPoint(x: w * 0.84, y: h * 0.29),
                control: CGPoint(x: w * 0.90, y: h * 0.24)
            )
            path.addLine(to: CGPoint(x: w * 0.58, y: h * 0.56))
            path.addLine(to: CGPoint(x: w * 0.58, y: h * 0.84))
            path.addQuadCurve(
                to: CGPoint(x: w * 0.42, y: h * 0.84),
                control: CGPoint(x: w * 0.50, y: h * 0.90)
            )
            path.addLine(to: CGPoint(x: w * 0.42, y: h * 0.56))
            path.addLine(to: CGPoint(x: w * 0.16, y: h * 0.29))
            path.addQuadCurve(
                to: CGPoint(x: w * 0.14, y: h * 0.20),
                control: CGPoint(x: w * 0.10, y: h * 0.24)
            )
            path.closeSubpath()
            ctx.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 19, height: 19)
        .accessibilityHidden(true)
    }
}

/// Circular Liquid Glass icon chrome matching References 1–3 (`=`, dashed-pen, gear, `X`).
struct WorkspacePilotGeminiGlassCircle: ViewModifier {
    let interactive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let isDark = (colorScheme == .dark)
        let rim = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(isDark ? 0.34 : 0.72), location: 0.0),
                .init(color: Color.white.opacity(isDark ? 0.08 : 0.18), location: 0.5),
                .init(color: Color.white.opacity(isDark ? 0.22 : 0.42), location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        if #available(iOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: .circle)
                .overlay {
                    if contrast == .increased {
                        Circle().strokeBorder(isDark ? Color.white : Color.black, lineWidth: 1.0)
                    } else {
                        Circle().strokeBorder(rim, lineWidth: 0.65)
                    }
                }
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay {
                    Circle().strokeBorder(rim, lineWidth: 0.65)
                }
        }
    }
}

/// Single-row translucent Liquid Glass pill prompt bar matching Reference 1 exactly.
struct WorkspacePilotGeminiComposerSurface: ViewModifier {
    let palette: WorkspacePilotPalette
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let isDark = (colorScheme == .dark)
        let highContrast = (contrast == .increased)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let rim = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(isDark ? 0.28 : 0.76), location: 0.0),
                .init(color: Color.white.opacity(isDark ? 0.06 : 0.18), location: 0.5),
                .init(color: Color.white.opacity(isDark ? 0.18 : 0.44), location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        if #available(iOS 26.0, *) {
            content
                .background(palette.composerSurface, in: shape)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
                .overlay {
                    if highContrast {
                        shape.strokeBorder(isDark ? Color.white : Color.black, lineWidth: 1.0)
                    } else {
                        shape.strokeBorder(rim, lineWidth: 0.7)
                    }
                }
                .shadow(
                    color: Color.black.opacity(isDark ? 0.34 : 0.06),
                    radius: 16,
                    x: 0,
                    y: 6
                )
        } else {
            content
                .background(palette.composerSurface, in: shape)
                .overlay {
                    shape.strokeBorder(rim, lineWidth: 0.7)
                }
                .shadow(
                    color: Color.black.opacity(isDark ? 0.34 : 0.06),
                    radius: 16,
                    x: 0,
                    y: 6
                )
        }
    }
}

/// Ambient optical light-field canvas retained for backwards compatibility where needed.
struct WorkspacePilotAmbientGlassCanvas: View {
    let palette: WorkspacePilotPalette

    var body: some View {
        WorkspacePilotGeminiAmbientCanvas(palette: palette, showAura: false)
    }
}

/// Native iOS 26/27 Liquid Glass surface modifier preserving Apple's unobstructed GPU lensing,
/// accented by a razor-thin 0.5pt directional specular micro-caustic and subtle lift shadow.
struct WorkspacePilotLiquidGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    let interactive: Bool
    let clear: Bool
    let tint: Color?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let isDark = (colorScheme == .dark)
        let highContrast = (contrast == .increased)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        let rimGradient = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(isDark ? 0.24 : 0.72), location: 0.0),
                .init(color: Color.white.opacity(isDark ? 0.02 : 0.08), location: 0.45),
                .init(color: Color.white.opacity(isDark ? 0.12 : 0.36), location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        let shadowColor = Color.black.opacity(isDark ? 0.28 : 0.045)

        if #available(iOS 26.0, *) {
            let base: Glass = clear ? .clear : .regular
            let styled: Glass = {
                if let tint {
                    return interactive ? base.tint(tint).interactive() : base.tint(tint)
                }
                return interactive ? base.interactive() : base
            }()

            content
                .glassEffect(styled, in: .rect(cornerRadius: cornerRadius))
                .overlay {
                    if highContrast {
                        shape.strokeBorder(isDark ? Color.white.opacity(0.38) : Color.black.opacity(0.28), lineWidth: 1.0)
                    } else {
                        shape.strokeBorder(rimGradient, lineWidth: 0.5)
                    }
                }
                .shadow(color: shadowColor, radius: 14, x: 0, y: 5)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(rimGradient, lineWidth: 0.5)
                }
                .shadow(color: shadowColor, radius: 14, x: 0, y: 5)
        }
    }
}

struct WorkspacePilotLiquidGlassCapsule: ViewModifier {
    let interactive: Bool
    let clear: Bool
    let tint: Color?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let isDark = (colorScheme == .dark)
        let highContrast = (contrast == .increased)

        let rimGradient = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(isDark ? 0.24 : 0.72), location: 0.0),
                .init(color: Color.white.opacity(isDark ? 0.02 : 0.08), location: 0.45),
                .init(color: Color.white.opacity(isDark ? 0.12 : 0.36), location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        let shadowColor = Color.black.opacity(isDark ? 0.28 : 0.045)

        if #available(iOS 26.0, *) {
            let base: Glass = clear ? .clear : .regular
            let styled: Glass = {
                if let tint {
                    return interactive ? base.tint(tint).interactive() : base.tint(tint)
                }
                return interactive ? base.interactive() : base
            }()

            content
                .glassEffect(styled, in: .capsule)
                .overlay {
                    if highContrast {
                        Capsule().strokeBorder(isDark ? Color.white.opacity(0.38) : Color.black.opacity(0.28), lineWidth: 1.0)
                    } else {
                        Capsule().strokeBorder(rimGradient, lineWidth: 0.5)
                    }
                }
                .shadow(color: shadowColor, radius: 14, x: 0, y: 5)
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(rimGradient, lineWidth: 0.5)
                }
                .shadow(color: shadowColor, radius: 14, x: 0, y: 5)
        }
    }
}

extension View {
    func workspacePilotSpringPress(scale: CGFloat = 0.93, opacity: Double = 0.86) -> some View {
        buttonStyle(WorkspacePilotSpringPressButtonStyle(pressedScale: scale, pressedOpacity: opacity))
    }

    func workspacePilotRowPress(scale: CGFloat = 0.985) -> some View {
        buttonStyle(WorkspacePilotRowPressButtonStyle(pressedScale: scale))
    }

    func workspacePilotMessageEntrance(isUser: Bool, animate: Bool) -> some View {
        modifier(WorkspacePilotMessageEntranceModifier(isUser: isUser, animate: animate))
    }

    func workspacePilotGeminiGlassCircle(interactive: Bool = true) -> some View {
        modifier(WorkspacePilotGeminiGlassCircle(interactive: interactive))
    }

    func workspacePilotGeminiComposerSurface(
        palette: WorkspacePilotPalette,
        cornerRadius: CGFloat = 28
    ) -> some View {
        modifier(WorkspacePilotGeminiComposerSurface(palette: palette, cornerRadius: cornerRadius))
    }

    func workspacePilotGlassCard(
        cornerRadius: CGFloat = 20,
        interactive: Bool = false,
        clear: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(WorkspacePilotLiquidGlassSurface(cornerRadius: cornerRadius, interactive: interactive, clear: clear, tint: tint))
    }

    func workspacePilotGlassCapsule(
        interactive: Bool = true,
        clear: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(WorkspacePilotLiquidGlassCapsule(interactive: interactive, clear: clear, tint: tint))
    }

    @ViewBuilder
    func workspacePilotGlassButtonStyle(prominent: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                if let tint {
                    self.buttonStyle(.glassProminent).tint(tint)
                } else {
                    self.buttonStyle(.glassProminent)
                }
            } else {
                if let tint {
                    self.buttonStyle(.glass).tint(tint)
                } else {
                    self.buttonStyle(.glass)
                }
            }
        } else {
            if prominent {
                if let tint {
                    self.buttonStyle(.borderedProminent).tint(tint)
                } else {
                    self.buttonStyle(.borderedProminent)
                }
            } else {
                if let tint {
                    self.buttonStyle(.bordered).tint(tint)
                } else {
                    self.buttonStyle(.bordered)
                }
            }
        }
    }

    @ViewBuilder
    func workspacePilotScrollEdgeGlass(_ edges: Edge.Set = .all) -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            self
        }
    }
}

/// Groups adjacent Liquid Glass elements so they refract and morph seamlessly as one layer.
struct WorkspacePilotGlassContainer<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Native iOS 27 Liquid Glass destructive confirmation sheet presented from the root view
/// so drawer/sidebar rows never trigger narrow overflowing popovers.
struct WorkspacePilotDestructiveConfirmSheet: View {
    let icon: String
    let title: String
    let message: String
    let confirmTitle: String
    var cancelTitle: String = "取消"
    let onConfirm: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast)
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.top, 10)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)

            Spacer(minLength: 8)

            WorkspacePilotGlassContainer(spacing: 10) {
                VStack(spacing: 10) {
                    Button(role: .destructive) {
                        WorkspacePilotHaptics.shared.impact()
                        dismiss()
                        onConfirm()
                    } label: {
                        Text(confirmTitle)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .workspacePilotGlassButtonStyle(prominent: true, tint: .red)
                    .controlSize(.large)
                    .accessibilityIdentifier("destructive_confirm_button")

                    Button(role: .cancel) {
                        WorkspacePilotHaptics.shared.tick()
                        dismiss()
                    } label: {
                        Text(cancelTitle)
                            .font(.body.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .workspacePilotGlassButtonStyle(prominent: false)
                    .controlSize(.large)
                    .accessibilityIdentifier("destructive_cancel_button")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 26)
        .padding(.bottom, 16)
        .presentationDetents([.height(344)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
    }
}
