// Based on SiriGlass (MIT License, Copyright (c) 2026 Haplo LLC).
// Integrates the exact iOS 27 Dynamic Island Liquid Glass droplet geometry, Accelerate vDSP
// 3-band voice FFT analyzer, staggered damped harmonic spring engine, and SwiftUI Metal shader
// (`SiriGlass.metal` -> `ShaderLibrary.default.siriGlassDrop`), while preserving the approved
// bottom Gemini-style live voice composer bar.

import Accelerate
import SwiftUI
import UIKit

// MARK: - SiriGlass State & Spectral Voice Levels

enum WorkspacePilotSiriDropState: Equatable, Sendable {
    case idle
    case listening
    case thinking
}

struct WorkspacePilotSiriVoiceLevels: Equatable, Sendable {
    var loudness: Float = 0
    var low: Float = 0
    var mid: Float = 0
    var high: Float = 0
}

/// Measures one window of mono audio samples into loudness and 3 frequency bands
/// (low 80–400 Hz vowels, mid 400–2000 Hz body, high 2000–6000 Hz consonants) using vDSP FFT.
/// One analyzer per audio queue (not thread-safe across threads).
final class WorkspacePilotSiriVoiceAnalyzer: @unchecked Sendable {
    static let windowSize = 1024
    private let fft: vDSP.FFT<DSPSplitComplex>?
    private let window: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var outReal: [Float]
    private var outImag: [Float]
    private var power: [Float]
    /// Loudest speech heard lately (dBFS), falling 6 dB/s.
    private var peak: Float = -32

    init() {
        let n = Self.windowSize
        fft = vDSP.FFT(log2n: vDSP_Length(log2(Double(n))), radix: .radix2, ofType: DSPSplitComplex.self)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        windowed = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        outReal = [Float](repeating: 0, count: n / 2)
        outImag = [Float](repeating: 0, count: n / 2)
        power = [Float](repeating: 0, count: n / 2)
    }

    func measure(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double, elapsed: Double) -> WorkspacePilotSiriVoiceLevels {
        let n = Self.windowSize
        let count = min(samples.count, n)
        guard count > 0, sampleRate > 0, let fft else { return WorkspacePilotSiriVoiceLevels() }

        let rms = vDSP.rootMeanSquare(UnsafeBufferPointer(rebasing: samples[0..<count]))
        guard rms.isFinite else { return WorkspacePilotSiriVoiceLevels() }
        let db = 20 * log10(max(rms, 1e-7))
        peak = max(db, peak - 6 * Float(elapsed))
        peak = max(peak, -32)
        let gate = Self.smooth(-54, -42, db)
        let norm = min(max((db - (peak - 22)) / 22, 0), 1)
        let level = pow(norm, 1.15) * gate

        for i in 0..<n {
            windowed[i] = i < count ? samples[i] * window[i] : 0
        }
        let half = n / 2
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                outReal.withUnsafeMutableBufferPointer { oRe in
                    outImag.withUnsafeMutableBufferPointer { oIm in
                        guard let reBase = re.baseAddress,
                              let imBase = im.baseAddress,
                              let oReBase = oRe.baseAddress,
                              let oImBase = oIm.baseAddress else { return }
                        let packed = DSPSplitComplex(realp: reBase, imagp: imBase)
                        var split = packed
                        windowed.withUnsafeBufferPointer { w in
                            guard let wBase = w.baseAddress else { return }
                            wBase.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                                vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                            }
                        }
                        var spectrum = DSPSplitComplex(realp: oReBase, imagp: oImBase)
                        fft.forward(input: packed, output: &spectrum)
                        oImBase[0] = 0
                        power.withUnsafeMutableBufferPointer { p in
                            guard let pBase = p.baseAddress else { return }
                            vDSP_zvmags(&spectrum, 1, pBase, 1, vDSP_Length(half))
                        }
                    }
                }
            }
        }
        let hz = sampleRate / Double(n)
        func band(_ from: Double, _ to: Double) -> Float {
            let a = max(1, Int(from / hz))
            let b = min(n / 2 - 1, Int(to / hz))
            guard b > a else { return 0 }
            return vDSP.sum(power[a...b])
        }
        let low = band(80, 400)
        let mid = band(400, 2_000)
        let high = band(2_000, 6_000)
        let total = low + mid + high + 1e-12
        func share(_ e: Float) -> Float { min(level * (0.45 + 1.65 * e / total), 1) }
        return WorkspacePilotSiriVoiceLevels(loudness: level, low: share(low), mid: share(mid), high: share(high))
    }

    private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Smoothed voice levels (fast rise, slower fall) and strand phases that accelerate with loudness.
struct WorkspacePilotSiriVoiceDrive: Sendable, Equatable {
    var levels = WorkspacePilotSiriVoiceLevels()
    var phases = SIMD4<Double>(0.6, 2.1, 4.0, 0)

    static let restSpeed = SIMD4<Double>(1.6, -2.3, 2.9, 1.0)
    static let voiceSpeed = SIMD4<Double>(4.6, -5.6, 6.8, 2.6)

    mutating func advance(toward raw: WorkspacePilotSiriVoiceLevels, dt: Double) {
        guard dt > 0 else { return }
        levels.loudness = Self.follow(levels.loudness, raw.loudness, dt, rise: 0.035, fall: 0.16)
        levels.low = Self.follow(levels.low, raw.low, dt, rise: 0.05, fall: 0.22)
        levels.mid = Self.follow(levels.mid, raw.mid, dt, rise: 0.04, fall: 0.18)
        levels.high = Self.follow(levels.high, raw.high, dt, rise: 0.03, fall: 0.14)
        phases += (Self.restSpeed + Self.voiceSpeed * Double(levels.loudness)) * dt
    }

    private static func follow(_ value: Float, _ target: Float, _ dt: Double, rise: Double, fall: Double) -> Float {
        let tau = target > value ? rise : fall
        let k = Float(1 - exp(-dt / tau))
        return value + (target - value) * k
    }
}

// MARK: - Window Metrics & Dynamic Island Geometry

struct WorkspacePilotSiriWindowMetrics: Equatable, Sendable {
    var size: CGSize
    var safeAreaTop: CGFloat
    var isPhone: Bool

    var isPortrait: Bool { size.height >= size.width }
}

struct WorkspacePilotSiriWindowReader: UIViewRepresentable {
    let onChange: @MainActor (WorkspacePilotSiriWindowMetrics) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
    }

    final class ProbeView: UIView {
        var onChange: (@MainActor (WorkspacePilotSiriWindowMetrics) -> Void)?
        private var last: WorkspacePilotSiriWindowMetrics?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            guard let window else { return }
            let metrics = WorkspacePilotSiriWindowMetrics(
                size: window.bounds.size,
                safeAreaTop: window.safeAreaInsets.top,
                isPhone: traitCollection.userInterfaceIdiom == .phone
            )
            guard metrics != last else { return }
            last = metrics
            let callback = onChange
            DispatchQueue.main.async { callback?(metrics) }
        }
    }
}

enum WorkspacePilotSiriDropGeometry {
    static let islandSize = CGSize(width: 126.67, height: 37.33)
    /// Large, uncompromised pure-ellipse iOS 27 Dynamic Island droplet (232 x 196 pt, ratio 1.184:1).
    /// Completely envelops the physical Dynamic Island pill on its own with zero top-pill bulge.
    static let aspectRatio = 232.0 / 196.0
    static let top = 12.0
    static let bottom = 208.0
    static let halfWidth = 116.0
    static let halfHeight = 98.0
    static let size = CGSize(width: 232, height: 196)
    static let reach = 286.0

    static func settledHalfWidth(for windowWidth: CGFloat, hasIsland: Bool) -> Double {
        guard hasIsland else { return 108.0 }
        return max(halfWidth, min(122.0, Double(windowWidth) * 0.285))
    }

    static func hasIsland(_ window: WorkspacePilotSiriWindowMetrics) -> Bool {
        window.isPhone && window.isPortrait && window.safeAreaTop >= 51
    }

    static func island(in window: WorkspacePilotSiriWindowMetrics) -> CGRect {
        let x = (window.size.width - islandSize.width) / 2
        guard hasIsland(window) else {
            return CGRect(x: x, y: -islandSize.height - 6, width: islandSize.width, height: islandSize.height)
        }
        let y = min(max(11.33 + (window.safeAreaTop - 59) * 0.78, 9), 20)
        return CGRect(x: x, y: y, width: islandSize.width, height: islandSize.height)
    }
}

// MARK: - Shader Uniforms & Exact SDF Outline

struct WorkspacePilotSiriDropFrame: Equatable, Sendable {
    var island: CGRect = .zero
    var drop = SIMD4<Float>(0, 0, 1, 1)
    var exponent: Float = 3
    var presence: Float = 0
    var neck: Float = 0
    var time: Float = 0
    var amps = SIMD4<Float>(0, 0, 0, 0)
    var phases = SIMD4<Float>(0, 0, 0, 0)
    var light = SIMD4<Float>(0, 0, 0, 0)
    var extra = SIMD4<Float>(0, 0, 1, 0)
    var clock: Double = 0

    var isVisible: Bool { presence > 0.001 }
    var scale: Double { Double(extra.z) }

    @MainActor var shader: Shader {
        Shader(function: ShaderFunction(library: .default, name: "siriGlassDrop"), arguments: [
            .float4(Float(island.minX), Float(island.minY), Float(island.width), Float(island.height)),
            .float4(drop.x, drop.y, drop.z, drop.w),
            .float4(exponent, presence, neck, time),
            .float4(amps.x, amps.y, amps.z, amps.w),
            .float4(phases.x, phases.y, phases.z, phases.w),
            .float4(light.x, light.y, light.z, light.w),
            .float4(extra.x, extra.y, extra.z, extra.w),
        ])
    }
}

/// Exact Swift mirror of `SiriGlass.metal`'s signed distance field so iOS 26+ `.glassEffect(.clear)`
/// refracts along the exact same pixel contour as the Metal shader.
struct WorkspacePilotSiriDropField {
    let island: SIMD4<Double>
    let drop: SIMD4<Double>
    let n: Double
    let neck: Double
    let scale: Double

    init(_ frame: WorkspacePilotSiriDropFrame) {
        island = SIMD4(frame.island.minX, frame.island.minY, frame.island.width, frame.island.height)
        drop = SIMD4(Double(frame.drop.x), Double(frame.drop.y), Double(frame.drop.z), Double(frame.drop.w))
        n = Double(frame.exponent)
        neck = Double(frame.neck)
        scale = max(frame.scale, 0.01)
    }

    private func pill(_ px: Double, _ py: Double) -> Double {
        let hx = island.z * 0.5
        let hy = island.w * 0.5
        let cx = island.x + hx
        let cy = island.y + hy
        let rad = min(hx, hy)
        let qx = abs(px - cx) - (hx - rad)
        let qy = abs(py - cy) - (hy - rad)
        let ox = max(qx, 0)
        let oy = max(qy, 0)
        return (ox * ox + oy * oy).squareRoot() + min(max(qx, qy), 0) - rad
    }

    private func bead(_ px: Double, _ py: Double) -> Double {
        let qx = max(abs(px - drop.x) / drop.z, 1e-4)
        let qy = max(abs(py - drop.y) / drop.w, 1e-4)
        let nx = pow(qx, n)
        let ny = pow(qy, n)
        let s = nx + ny
        let r = pow(s, 1 / n)
        let k = pow(s, 1 / n - 1)
        let gx = k * (nx / qx) / drop.z
        let gy = k * (ny / qy) / drop.w
        return (r - 1) / max((gx * gx + gy * gy).squareRoot(), 1e-5)
    }

    private func smin(_ a: Double, _ b: Double, _ k: Double) -> Double {
        let h = max(k - abs(a - b), 0) / max(k, 1e-4)
        return min(a, b) - h * h * k * 0.25
    }

    func distance(at point: CGPoint) -> Double {
        let qx = drop.x + (Double(point.x) - drop.x) / scale
        let qy = drop.y + (Double(point.y) - drop.y) / scale
        let b = bead(qx, qy)
        guard island.z > 0.5, island.w > 0.5 else { return b }
        return smin(pill(qx, qy), b, neck)
    }

    func outline(count: Int = 180) -> [CGPoint] {
        let centre = CGPoint(x: drop.x, y: drop.y)
        let footDesign = CGPoint(x: island.x + island.z / 2, y: island.y + island.w / 2 + 3)
        let foot = CGPoint(
            x: centre.x + (footDesign.x - centre.x) * scale,
            y: centre.y + (footDesign.y - centre.y) * scale
        )
        let origin: CGPoint
        if distance(at: centre) < -8.0 {
            origin = centre
        } else if island.z > 0.5 && distance(at: foot) < 0 {
            origin = foot
        } else {
            origin = centre
        }
        guard distance(at: origin) < 0 else { return [] }

        var corners = [
            CGPoint(x: centre.x - drop.z * 1.1 * scale, y: centre.y - drop.w * 1.1 * scale),
            CGPoint(x: centre.x + drop.z * 1.1 * scale, y: centre.y + drop.w * 1.1 * scale),
        ]
        if island.z > 0.5, island.w > 0.5 {
            corners.append(CGPoint(x: centre.x + (island.x - drop.x - 4) * scale, y: centre.y + (island.y - drop.y - 4) * scale))
            corners.append(CGPoint(x: centre.x + (island.x + island.z - drop.x + 4) * scale, y: centre.y + (island.y + island.w - drop.y + 4) * scale))
        }
        let reach = (corners.map { hypot($0.x - origin.x, $0.y - origin.y) }.max() ?? 100) + neck * scale + 4
        let steps = 40
        var points: [CGPoint] = []
        points.reserveCapacity(count)
        for i in 0..<count {
            let angle = Double(i) / Double(count) * 2 * .pi
            let dx = cos(angle)
            let dy = sin(angle)
            func at(_ r: Double) -> CGPoint { CGPoint(x: origin.x + dx * r, y: origin.y + dy * r) }
            var lastInside = 0.0
            var exited = false
            for k in 1...steps {
                let r = reach * Double(k) / Double(steps)
                if distance(at: at(r)) < 0 {
                    if !exited { lastInside = r }
                } else {
                    exited = true
                    break
                }
            }
            var lo = lastInside
            var hi = min(lastInside + reach / Double(steps), reach)
            for _ in 0..<14 {
                let mid = (lo + hi) / 2
                if distance(at: at(mid)) < 0 { lo = mid } else { hi = mid }
            }
            points.append(at((lo + hi) / 2))
        }
        return points
    }
}

struct WorkspacePilotSiriDropOutline: Shape {
    var points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let n = points.count
        guard n > 2 else { return path }
        path.move(to: points[0])
        for i in 0..<n {
            let p0 = points[(i - 1 + n) % n]
            let p1 = points[i]
            let p2 = points[(i + 1) % n]
            let p3 = points[(i + 2) % n]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - Damped Harmonic Spring Physics Engine

private struct WorkspacePilotSiriRamp: Equatable {
    var from = 0.0
    var to = 0.0
    var at = 0.0

    func value(at t: Double) -> Double {
        let u = min(max((t - at) / WorkspacePilotSiriDropEngine.thinkTime, 0), 1)
        return WorkspacePilotSiriDropEngine.mix(from, to, WorkspacePilotSiriDropEngine.easeInOut(u))
    }

    mutating func set(_ target: Double, at t: Double) {
        guard target != to else { return }
        from = value(at: t)
        to = target
        at = t
    }
}

@MainActor
final class WorkspacePilotSiriDropEngine {
    struct Output {
        var frame: WorkspacePilotSiriDropFrame
        var outline: [CGPoint]
        var resting: Bool
    }

    private(set) var mode: WorkspacePilotSiriDropState = .idle
    private var summonedAt: Double?
    private var dismissedAt: Double?
    private var think = WorkspacePilotSiriRamp()
    private var swirl = 0.0
    private var epoch: Date?
    private var lastClock: Double?
    private var drive = WorkspacePilotSiriVoiceDrive()

    nonisolated static let leaveTime = 0.5
    nonisolated static let restAfterLeaving = 0.65
    nonisolated static let thinkTime = 0.35

    func frame(
        at date: Date,
        requested: WorkspacePilotSiriDropState,
        rawLevels: WorkspacePilotSiriVoiceLevels,
        island: CGRect,
        backdrop: Double,
        reduceMotion: Bool,
        windowWidth: CGFloat = 402,
        hasIsland: Bool = true
    ) -> Output {
        if epoch == nil { epoch = date }
        let clock = max(date.timeIntervalSince(epoch ?? date), 0)
        let dt = lastClock.map { min(max(clock - $0, 0), 0.1) } ?? 0
        lastClock = clock

        if requested != mode {
            apply(requested, at: clock, triggerHaptics: true)
        }
        let targetLevels = (mode == .listening) ? rawLevels : WorkspacePilotSiriVoiceLevels()
        drive.advance(toward: targetLevels, dt: dt)
        swirl += think.value(at: clock) * dt

        let frame = render(
            clock: clock,
            island: island,
            backdrop: backdrop,
            reduceMotion: reduceMotion,
            windowWidth: windowWidth,
            hasIsland: hasIsland
        )
        let outline = frame.isVisible ? WorkspacePilotSiriDropField(frame).outline() : []
        let home = dismissedAt.map { clock - $0 > Self.restAfterLeaving } ?? (summonedAt == nil)
        let resting = mode == .idle && home && drive.levels.loudness < 0.001
        return Output(frame: frame, outline: outline, resting: resting)
    }

    /// Deterministic clock-based step for unit testing spring physics without SwiftUI timelines.
    func stepForTesting(
        clock: Double,
        requested: WorkspacePilotSiriDropState,
        rawLevels: WorkspacePilotSiriVoiceLevels = WorkspacePilotSiriVoiceLevels(),
        island: CGRect = CGRect(x: 137.67, y: 13.67, width: 126.67, height: 37.33),
        backdrop: Double = 0.0,
        windowWidth: CGFloat = 402,
        hasIsland: Bool = true
    ) -> Output {
        let dt = lastClock.map { min(max(clock - $0, 0), 0.1) } ?? 0
        lastClock = clock
        if requested != mode {
            apply(requested, at: clock, triggerHaptics: false)
        }
        let targetLevels = (mode == .listening) ? rawLevels : WorkspacePilotSiriVoiceLevels()
        drive.advance(toward: targetLevels, dt: dt)
        swirl += think.value(at: clock) * dt
        let frame = render(
            clock: clock,
            island: island,
            backdrop: backdrop,
            reduceMotion: false,
            windowWidth: windowWidth,
            hasIsland: hasIsland
        )
        let outline = frame.isVisible ? WorkspacePilotSiriDropField(frame).outline() : []
        let home = dismissedAt.map { clock - $0 > Self.restAfterLeaving } ?? (summonedAt == nil)
        let resting = mode == .idle && home && drive.levels.loudness < 0.001
        return Output(frame: frame, outline: outline, resting: resting)
    }

    func stop() {
        mode = .idle
        summonedAt = nil
        dismissedAt = nil
        think = WorkspacePilotSiriRamp()
        drive = WorkspacePilotSiriVoiceDrive()
        lastClock = nil
        epoch = nil
    }

    private func apply(_ target: WorkspacePilotSiriDropState, at now: Double, triggerHaptics: Bool) {
        guard target != mode else { return }
        let old = mode
        mode = target
        switch target {
        case .listening:
            if old == .idle { summon(at: now, triggerHaptics: triggerHaptics) }
            think.set(0, at: now)
        case .thinking:
            if old == .idle { summon(at: now, triggerHaptics: triggerHaptics) }
            think.set(1, at: now)
        case .idle:
            dismissedAt = now
            if triggerHaptics {
                UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
            }
        }
    }

    private func summon(at now: Double, triggerHaptics: Bool) {
        var since = 0.0
        if let dismissedAt, let summonedAt, now - dismissedAt < Self.leaveTime {
            let current = Self.fill(now - summonedAt) * Self.leave(now - dismissedAt)
            while since < 0.6 && Self.fill(since) < current { since += 0.005 }
        }
        summonedAt = now - since
        dismissedAt = nil
        if triggerHaptics {
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.9)
        }
    }

    private func render(
        clock: Double,
        island: CGRect,
        backdrop: Double,
        reduceMotion: Bool,
        windowWidth: CGFloat,
        hasIsland: Bool
    ) -> WorkspacePilotSiriDropFrame {
        var f = WorkspacePilotSiriDropFrame()
        f.clock = clock
        f.time = Float(clock.truncatingRemainder(dividingBy: 1000))

        let padX: CGFloat = 0
        let padY: CGFloat = 0
        let paddedIsland = CGRect(
            x: island.minX - padX,
            y: island.minY - padY,
            width: island.width + padX * 2,
            height: island.height + padY * 2
        )

        guard let summonedAt, clock >= summonedAt else {
            f.island = island
            return f
        }
        let since = clock - summonedAt
        let level = Double(drive.levels.loudness)

        let drip = reduceMotion ? 1.0 : Self.spring(since, delay: 0.0, frequency: 2.3, damping: 0.78)
        let lengthen = reduceMotion ? 1.0 : Self.spring(since, delay: 0.03, frequency: 2.0, damping: 0.62)
        let fill = reduceMotion ? 1.0 : Self.fill(since)
        let leave = dismissedAt.map {
            clock >= $0 ? (reduceMotion ? max(0, 1 - (clock - $0) / 0.22) : Self.leave(clock - $0)) : 1
        } ?? 1
        let thinking = think.value(at: clock)
        let concentrate = 1 - 0.04 * thinking

        let breath = reduceMotion ? 1.0 : (1 + 0.006 * sin(clock * 2 * .pi * 0.38))
        let baseHalfW = WorkspacePilotSiriDropGeometry.settledHalfWidth(for: windowWidth, hasIsland: hasIsland)
        let baseHalfH = hasIsland ? (baseHalfW / WorkspacePilotSiriDropGeometry.aspectRatio) : 91.0
        let settledHalfW = baseHalfW * (1 + 0.032 * level) * breath * concentrate
        let settledHalfH = baseHalfH * (1 + 0.026 * level) * breath * concentrate
        let seedHalfW = hasIsland ? 48.0 : 20.0
        let seedHalfH = hasIsland ? 18.0 : 14.0

        let kDrip = drip * leave
        let kLength = lengthen * leave
        let kFill = fill * leave
        let halfW = Self.mix(seedHalfW, settledHalfW, kFill)
        let halfH = Self.mix(seedHalfH, settledHalfH, kLength)
        let grown = min(max(kFill, 0), 1)
        let presence = min(max((drip * leave + lengthen * leave) * 2.5, 0), 1)

        let foot = CGPoint(x: island.midX, y: island.midY)
        let dropTop = hasIsland ? max(1.0, island.minY - 10.5) : WorkspacePilotSiriDropGeometry.top
        let centre = CGPoint(x: foot.x, y: Self.mix(foot.y, dropTop + settledHalfH, kDrip))

        // On Dynamic Island devices, neck organically out of the hardware pill during pour-out,
        // then let neck reach 0.0 once settled so the pure ellipse (n = 2.0) swallows it cleanly.
        // On non-island devices (iPad), pass a zero-sized island so the droplet is always a pure floating oval.
        f.island = hasIsland ? island : .zero
        let pureT = Self.easeInOut(min(max((grown - 0.55) / 0.40, 0), 1))
        let neck = hasIsland ? Self.mix(16.0, 0.0, pureT) : 0.0

        f.drop = SIMD4(Float(centre.x), Float(centre.y), Float(max(halfW, 1)), Float(max(halfH, 1)))
        f.exponent = 2.0
        f.neck = Float(neck)
        f.presence = Float(presence)
        f.extra = SIMD4(Float(grown), 0, 1.0, Float(backdrop))

        var ignite = reduceMotion ? 1.0 : Self.easeInOut(min(max((since - 0.16) / 0.42, 0), 1))
        if let dismissedAt, clock >= dismissedAt {
            ignite *= 1 - Self.easeInOut(min(max((clock - dismissedAt) / 0.22, 0), 1))
        }

        let lv = drive.levels
        let a1 = Self.mix(3.2 + 10.5 * Double(lv.low), 7.2, thinking)
        let a2 = Self.mix(2.0 + 6.8 * Double(lv.mid), 3.6, thinking)
        let a3 = Self.mix(1.35 + 4.8 * Double(lv.high), 2.2, thinking)
        f.amps = SIMD4(Float(a1 * ignite), Float(a2 * ignite), Float(a3 * ignite), Float(level * (1 - thinking)))
        let p = drive.phases + WorkspacePilotSiriVoiceDrive.restSpeed * 1.6 * swirl
        func wrap(_ x: Double) -> Float { Float(x.truncatingRemainder(dividingBy: 2 * .pi)) }
        f.phases = SIMD4(wrap(p.x), wrap(p.y), wrap(p.z), wrap(p.w))
        f.light = SIMD4(Float(ignite), Float(thinking), Float(0.03 * halfH), Float(hasIsland ? paddedIsland.maxY : 0))
        return f
    }

    nonisolated static func fill(_ t: Double) -> Double {
        spring(t, delay: 0.09, frequency: 1.7, damping: 0.6)
    }

    nonisolated static func leave(_ t: Double) -> Double {
        let u = t / leaveTime
        guard u < 1 else { return 0 }
        let puff = 0.035 * sin(min(u / 0.28, 1) * .pi)
        return (1 + puff) * (1 - easeInOut(min(max((u - 0.12) / 0.88, 0), 1)))
    }

    nonisolated static func spring(_ t: Double, delay: Double, frequency: Double, damping: Double) -> Double {
        let t = t - delay
        guard t > 0 else { return 0 }
        let w0 = 2 * .pi * frequency
        let wd = w0 * (1 - damping * damping).squareRoot()
        let decay = exp(-damping * w0 * t)
        return 1 - decay * (cos(wd * t) + damping * w0 / wd * sin(wd * t))
    }

    nonisolated static func easeInOut(_ t: Double) -> Double { t * t * (3 - 2 * t) }
    nonisolated static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
}

// MARK: - Persistent Dynamic Island Liquid Glass Overlay

struct DynamicIslandSiriVoiceOverlay: View {
    let state: WorkspacePilotSiriDropState
    let voiceLevels: WorkspacePilotSiriVoiceLevels
    let palette: WorkspacePilotPalette
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var engine = WorkspacePilotSiriDropEngine()
    @State private var resting = true
    @State private var windowMetrics: WorkspacePilotSiriWindowMetrics?

    var body: some View {
        let paused = resting && state == .idle
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: nil, paused: paused)) { context in
                dropLayer(at: context.date, in: proxy)
            }
        }
        .background {
            WorkspacePilotSiriWindowReader { windowMetrics = $0 }
        }
        .overlay(alignment: .top) {
            if state != .idle {
                Button(action: onCancel) {
                    Color.clear
                        .frame(width: 256, height: 216)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(true)
                .accessibilityLabel("取消語音輸入")
                .accessibilityIdentifier("siri_island_cancel_button")
            }
        }
        .allowsHitTesting(state != .idle)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("siri_dynamic_island_overlay")
        .onDisappear {
            engine.stop()
            resting = true
        }
    }

    @ViewBuilder
    private func dropLayer(at date: Date, in proxy: GeometryProxy) -> some View {
        let global = proxy.frame(in: .global)
        let metrics = windowMetrics ?? WorkspacePilotSiriWindowMetrics(
            size: CGSize(width: max(global.maxX, 320), height: max(global.maxY, 568)),
            safeAreaTop: proxy.safeAreaInsets.top + global.minY,
            isPhone: UIDevice.current.userInterfaceIdiom == .phone
        )
        let hasIsland = WorkspacePilotSiriDropGeometry.hasIsland(metrics)
        let layerWidth: CGFloat = hasIsland ? metrics.size.width : max(proxy.size.width, 320)
        let offsetX: CGFloat = hasIsland ? -global.minX : 0
        let island: CGRect = hasIsland
            ? WorkspacePilotSiriDropGeometry.island(in: metrics)
            : CGRect(
                x: (layerWidth - WorkspacePilotSiriDropGeometry.islandSize.width) / 2,
                y: -WorkspacePilotSiriDropGeometry.islandSize.height - 6,
                width: WorkspacePilotSiriDropGeometry.islandSize.width,
                height: WorkspacePilotSiriDropGeometry.islandSize.height
            )
        let backdrop = colorScheme == .light ? (contrast == .increased ? 1.0 : 0.85) : 0.0
        let out = engine.frame(
            at: date,
            requested: state,
            rawLevels: voiceLevels,
            island: island,
            backdrop: backdrop,
            reduceMotion: reduceMotion,
            windowWidth: layerWidth,
            hasIsland: hasIsland
        )
        let _ = syncResting(out.resting)
        let islandBottom = hasIsland ? island.maxY : 0

        ZStack(alignment: .topLeading) {
            if out.frame.isVisible {
                if colorScheme == .dark {
                    let glowStrength = Double(out.frame.presence * out.frame.light.x)
                    let dropBottomY = CGFloat(out.frame.drop.y + out.frame.drop.w)
                    Ellipse()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(0.32 * glowStrength),
                                    Color(red: 0.56, green: 0.72, blue: 1.0).opacity(0.14 * glowStrength),
                                    Color.clear,
                                ],
                                center: .center,
                                startRadius: 2,
                                endRadius: 76
                            )
                        )
                        .frame(width: 156, height: 46)
                        .position(x: CGFloat(out.frame.drop.x), y: dropBottomY + 5)
                        .blur(radius: 8)
                        .allowsHitTesting(false)
                }
                WorkspacePilotSiriDropGlass(points: out.outline)
                    .mask {
                        if colorScheme == .dark {
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .clear, location: max(0.0, min(0.35, (islandBottom + 2) / WorkspacePilotSiriDropGeometry.reach))),
                                    .init(color: .white, location: max(0.05, min(0.48, (islandBottom + 18) / WorkspacePilotSiriDropGeometry.reach))),
                                    .init(color: .white, location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        } else {
                            Color.white
                        }
                    }
                Rectangle()
                    .fill(.white)
                    .colorEffect(out.frame.shader)
            } else {
                Color.clear
            }
        }
        .frame(width: layerWidth, height: WorkspacePilotSiriDropGeometry.reach)
        .offset(x: offsetX, y: -global.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func syncResting(_ isNowResting: Bool) {
        if isNowResting != resting {
            let next = isNowResting
            DispatchQueue.main.async {
                resting = next
            }
        }
    }
}

private struct WorkspacePilotSiriDropGlass: View {
    let points: [CGPoint]

    var body: some View {
        let outline = WorkspacePilotSiriDropOutline(points: points)
        if #available(iOS 26.0, *) {
            Color.clear
                .glassEffect(.clear, in: outline)
        } else {
            outline.fill(.ultraThinMaterial)
        }
    }
}

// MARK: - Approved Bottom Gemini Voice Composer Bar (Preserved Intact)

/// Bottom Gemini-style live voice composer inner bar (sits inside `composerBar`'s existing pill
/// with zero nested glass modifiers).
struct GeminiVoiceComposerContent: View {
    let audioLevel: Double
    let isTranscribing: Bool
    let liveTranscript: String
    let palette: WorkspacePilotPalette
    let onCancel: () -> Void
    let onFinish: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = min(1.0, max(0.0, audioLevel))

        HStack(alignment: .center, spacing: 10) {
            // Left cancel circular button
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                    .frame(width: 38, height: 38)
                    .background(
                        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消語音輸入")
            .accessibilityIdentifier("voice_cancel_button")

            // Center waveform + live caption
            Group {
                if isTranscribing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(palette.googleBluePill)
                        Text("正在轉寫語音…")
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                } else if liveTranscript.isEmpty {
                    HStack(spacing: 12) {
                        GeminiLiveWaveformBars(audioLevel: level, barCount: 15)
                        Text("請說話…")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    HStack(spacing: 10) {
                        GeminiLiveWaveformBars(audioLevel: level, barCount: 5)
                        Text(liveTranscript)
                            .font(.system(size: 15.5, weight: .regular))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, 2)

            // Right glowing Gemini blue primary finish button
            Button(action: onFinish) {
                ZStack {
                    if !reduceMotion && !isTranscribing {
                        Circle()
                            .fill(palette.googleBluePill.opacity(0.32 + level * 0.25))
                            .frame(width: 40 + level * 8, height: 40 + level * 8)
                    }
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.26, green: 0.62, blue: 1.0),
                                    palette.googleBluePill,
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 40, height: 40)
                    if isTranscribing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else if !liveTranscript.isEmpty {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!isTranscribing)
            .accessibilityLabel(isTranscribing ? "正在轉寫語音" : (liveTranscript.isEmpty ? "完成並轉寫" : "確認文字"))
            .accessibilityIdentifier("voice_finish_button")
        }
    }
}

/// Symmetric bell-curve Gemini live audio waveform bars rendered smoothly via TimelineView.
struct GeminiLiveWaveformBars: View {
    let audioLevel: Double
    var barCount: Int = 15

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = min(1.0, max(0.0, audioLevel))
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<barCount, id: \.self) { idx in
                    let norm = barCount > 1 ? Double(idx) / Double(barCount - 1) : 0.5
                    let bell = pow(sin(norm * .pi), 0.75)
                    let wobble = reduceMotion ? 0.72 : (0.48 + 0.52 * abs(sin(t * 6.2 + Double(idx) * 0.72)))
                    let h = max(4.0, (5.0 + 21.0 * (0.28 + level * 0.85)) * bell * wobble)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.34, green: 0.86, blue: 1.0),
                                    Color(red: 0.25, green: 0.54, blue: 1.0),
                                    Color(red: 0.54, green: 0.38, blue: 1.0),
                                ],
                                startPoint: .bottom,
                                endPoint: .top
                            )
                        )
                        .frame(width: 3.2, height: min(26.0, h))
                }
            }
            .frame(height: 28)
        }
        .accessibilityHidden(true)
    }
}

/// Animated Gemini luminous cyan-blue-violet edge border applied around the composer pill while dictating.
struct GeminiVoiceBorderOverlay: View {
    let audioLevel: Double
    var cornerRadius: CGFloat = 28

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = min(1.0, max(0.0, audioLevel))
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
            shape
                .strokeBorder(
                    AngularGradient(
                        colors: [
                            Color(red: 0.34, green: 0.88, blue: 1.0),
                            Color(red: 0.26, green: 0.56, blue: 1.0),
                            Color(red: 0.61, green: 0.38, blue: 1.0),
                            Color(red: 0.94, green: 0.38, blue: 0.84),
                            Color(red: 0.34, green: 0.88, blue: 1.0),
                        ],
                        center: .center,
                        angle: .degrees((t * 62).truncatingRemainder(dividingBy: 360))
                    ),
                    lineWidth: 1.55 + level * 0.6
                )
                .shadow(
                    color: Color(red: 0.28, green: 0.58, blue: 1.0).opacity(0.35 + level * 0.25),
                    radius: 12 + level * 6
                )
        }
        .allowsHitTesting(false)
    }
}
