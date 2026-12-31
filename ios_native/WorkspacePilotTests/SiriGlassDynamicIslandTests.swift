import CoreGraphics
import Foundation
import XCTest
@testable import WorkspacePilot

final class SiriGlassDynamicIslandTests: XCTestCase {
    @MainActor
    func testDropEngineLifecyclePourThinkRetract() {
        let engine = WorkspacePilotSiriDropEngine()
        let island = CGRect(x: 137.67, y: 13.67, width: 126.67, height: 37.33)

        let idle = engine.stepForTesting(clock: 0.0, requested: .idle, island: island)
        XCTAssertTrue(idle.resting)
        XCTAssertFalse(idle.frame.isVisible)
        XCTAssertTrue(idle.outline.isEmpty)

        var last = idle
        let speaking = WorkspacePilotSiriVoiceLevels(loudness: 0.72, low: 0.65, mid: 0.58, high: 0.42)
        for i in 1...40 {
            let t = Double(i) * 0.025
            last = engine.stepForTesting(clock: t, requested: .listening, rawLevels: speaking, island: island)
        }
        XCTAssertFalse(last.resting)
        XCTAssertTrue(last.frame.isVisible)
        XCTAssertGreaterThan(last.frame.presence, 0.9)
        XCTAssertGreaterThan(last.frame.extra.x, 0.85) // grown
        XCTAssertGreaterThan(last.frame.light.x, 0.9) // ignited
        XCTAssertGreaterThan(last.frame.amps.x, 0.5)
        XCTAssertEqual(last.outline.count, 180)
        // Settled droplet becomes a large, mathematically pure ellipse (n = 2.0, neck = 0.0).
        XCTAssertEqual(last.frame.exponent, 2.0, accuracy: 0.001)
        XCTAssertLessThanOrEqual(last.frame.neck, 0.01)
        XCTAssertGreaterThanOrEqual(last.frame.drop.z, 114.0)
        XCTAssertGreaterThanOrEqual(last.frame.drop.w, 96.0)

        var thinking = last
        for i in 41...65 {
            let t = Double(i) * 0.025
            thinking = engine.stepForTesting(clock: t, requested: .thinking, island: island)
        }
        XCTAssertGreaterThan(thinking.frame.light.y, 0.9)

        var retracting = thinking
        for i in 66...100 {
            let t = Double(i) * 0.025
            retracting = engine.stepForTesting(clock: t, requested: .idle, island: island)
        }
        XCTAssertTrue(retracting.resting)
        XCTAssertFalse(retracting.frame.isVisible)
    }

    func testDropFieldOutlineMatchesSettledDropletBounds() {
        var frame = WorkspacePilotSiriDropFrame()
        frame.island = CGRect(x: 137.67, y: 13.67, width: 126.67, height: 37.33)
        frame.drop = SIMD4<Float>(201.0, 101.17, 116.0, 98.0)
        frame.exponent = 2.0
        frame.neck = 0.0
        frame.presence = 1.0
        frame.extra = SIMD4<Float>(1.0, 0.0, 1.0, 0.0)

        let points = WorkspacePilotSiriDropField(frame).outline(count: 180)
        XCTAssertEqual(points.count, 180)
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        let width = (xs.max() ?? 0) - (xs.min() ?? 0)
        let height = (ys.max() ?? 0) - (ys.min() ?? 0)
        XCTAssertEqual(width, 232.0, accuracy: 2.0)
        XCTAssertEqual(height, 196.0, accuracy: 2.0)
    }

    @MainActor
    func testIPadFloatingOvalHasZeroTopFlare() {
        let engine = WorkspacePilotSiriDropEngine()
        let fakeOffscreenIsland = CGRect(x: 280, y: -43.33, width: 126.67, height: 37.33)
        var settled = engine.stepForTesting(
            clock: 0.0,
            requested: .idle,
            island: fakeOffscreenIsland,
            windowWidth: 686,
            hasIsland: false
        )
        for i in 1...45 {
            settled = engine.stepForTesting(
                clock: Double(i) * 0.025,
                requested: .listening,
                island: fakeOffscreenIsland,
                windowWidth: 686,
                hasIsland: false
            )
        }
        XCTAssertEqual(settled.frame.island, .zero)
        XCTAssertEqual(settled.frame.neck, 0.0, accuracy: 0.001)
        let minY = settled.outline.map(\.y).min() ?? -999
        let maxY = settled.outline.map(\.y).max() ?? -999
        XCTAssertGreaterThanOrEqual(minY, 10.0, "iPad floating oval top must never shoot up to offscreen pill")
        XCTAssertEqual(maxY - minY, 182.0, accuracy: 4.0)
    }

    @MainActor
    func testSettledDropletCompletelyCoversPhysicalDynamicIsland() {
        let islandOrigins: [CGFloat] = [11.33, 13.67]
        for originY in islandOrigins {
            let physicalIsland = CGRect(x: 137.67, y: originY, width: 126.67, height: 37.33)
            let engine = WorkspacePilotSiriDropEngine()
            var settled = engine.stepForTesting(clock: 0.0, requested: .idle, island: physicalIsland, windowWidth: 402)
            for i in 1...45 {
                settled = engine.stepForTesting(
                    clock: Double(i) * 0.025,
                    requested: .listening,
                    rawLevels: WorkspacePilotSiriVoiceLevels(loudness: 0.0, low: 0.0, mid: 0.0, high: 0.0),
                    island: physicalIsland,
                    windowWidth: 402
                )
            }
            var thinking = settled
            for i in 46...75 {
                thinking = engine.stepForTesting(
                    clock: Double(i) * 0.025,
                    requested: .thinking,
                    island: physicalIsland,
                    windowWidth: 402
                )
            }

            for (label, output) in [("listening", settled), ("thinking", thinking)] {
                let field = WorkspacePilotSiriDropField(output.frame)
                let midX = physicalIsland.midX
                let midY = physicalIsland.midY
                let perimeter: [CGPoint] = [
                    CGPoint(x: physicalIsland.minX, y: midY),
                    CGPoint(x: physicalIsland.maxX, y: midY),
                    CGPoint(x: midX, y: physicalIsland.minY),
                    CGPoint(x: midX, y: physicalIsland.maxY),
                    CGPoint(x: physicalIsland.minX + 18.67, y: physicalIsland.minY),
                    CGPoint(x: physicalIsland.maxX - 18.67, y: physicalIsland.minY),
                    CGPoint(x: physicalIsland.minX + 18.67, y: physicalIsland.maxY),
                    CGPoint(x: physicalIsland.maxX - 18.67, y: physicalIsland.maxY),
                ]
                for pt in perimeter {
                    XCTAssertLessThan(field.distance(at: pt), -0.5, "[\(label) y=\(originY)] Dynamic Island perimeter point \(pt) must sit strictly inside pure ellipse")
                }

                // Prove mathematical top/bottom ellipse symmetry (zero top-pill bulge or waist pinch).
                let centerY = CGFloat(output.frame.drop.y)
                for dy in [CGFloat(20), 40, 60, 75] {
                    func halfWidth(at y: CGFloat) -> CGFloat {
                        var lo: CGFloat = 0
                        var hi: CGFloat = 150
                        for _ in 0..<18 {
                            let mid = (lo + hi) * 0.5
                            if field.distance(at: CGPoint(x: midX + mid, y: y)) < 0 {
                                lo = mid
                            } else {
                                hi = mid
                            }
                        }
                        return (lo + hi) * 0.5
                    }
                    let topW = halfWidth(at: centerY - dy) * 2
                    let botW = halfWidth(at: centerY + dy) * 2
                    XCTAssertEqual(topW, botW, accuracy: 1.5, "[\(label) y=\(originY)] Ellipse must be symmetrical at dy=\(dy)")
                }
            }
        }
    }

    func testVoiceAnalyzerMeasures440HzMidBand() {
        let analyzer = WorkspacePilotSiriVoiceAnalyzer()
        let sampleRate = 48_000.0
        let count = 1024
        var samples = [Float](repeating: 0, count: count)
        for i in 0..<count {
            samples[i] = 0.5 * sin(Float(2.0 * .pi * 440.0 * Double(i) / sampleRate))
        }
        let levels = samples.withUnsafeBufferPointer { ptr in
            analyzer.measure(ptr, sampleRate: sampleRate, elapsed: 0.03)
        }
        XCTAssertTrue(levels.loudness.isFinite)
        XCTAssertGreaterThan(levels.loudness, 0.2)
        XCTAssertGreaterThan(levels.mid, levels.low * 0.5)
        XCTAssertGreaterThan(levels.mid, levels.high)
    }
}
