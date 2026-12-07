import Foundation

public struct LightningSegment: Equatable, Sendable {
    public let start: SIMD2<Float>
    public let end: SIMD2<Float>
    public let width: Float
    public let endWidth: Float
    public let brightness: Float
    public let endBrightness: Float
    public let startProgress: Float
    public let endProgress: Float
    public let order: UInt8

    public init(
        start: SIMD2<Float>,
        end: SIMD2<Float>,
        width: Float,
        endWidth: Float? = nil,
        brightness: Float,
        endBrightness: Float? = nil,
        startProgress: Float = 0,
        endProgress: Float = 1,
        order: UInt8 = 0
    ) {
        self.start = start
        self.end = end
        self.width = width
        self.endWidth = endWidth ?? width
        self.brightness = brightness
        self.endBrightness = endBrightness ?? brightness
        self.startProgress = startProgress
        self.endProgress = endProgress
        self.order = order
    }
}

/// Seeded, multi-scale stepped-leader displacement with a 3-tier branching hierarchy.
/// Geometry is built once at strike onset and never regenerated per animation frame.
public enum FractalLightning {
    public static let maximumSegments = 640
    public static let trunkSegmentCount = 128

    public static func segments(for strike: LightningSample) -> [LightningSegment] {
        guard strike.seed.isFinite, strike.origin.isFinite, strike.reach.isFinite else { return [] }
        var builder = Builder(seed: UInt64(abs(Double(strike.seed)).truncatingRemainder(dividingBy: 1_000_000) * 65536) &+ 1)
        // Enter seamlessly from the upper thunderhead rather than showing a blunt stump in mid-air.
        let reach = max(0.15, min(0.95, strike.reach))
        let start = SIMD2(max(0.10, min(0.90, strike.origin)), reach >= 0.80 ? -0.015 : (0.04 + builder.unit() * 0.03))
        let endY: Float = reach >= 0.80 ? 1.02 : min(0.99, start.y + reach)
        let end = SIMD2(max(0.10, min(0.90, start.x + builder.signed() * 0.16)), endY)

        let trunk = builder.path(
            from: start,
            to: end,
            displacement: reach * (0.075 + builder.unit() * 0.022),
            levels: 7,
            macroDecay: 0.56,
            microDecay: 0.59,
            kinkiness: 0.42,
            splitJitter: 0.14,
            clampX: 0.05...0.95
        )

        // Commandingly thick main return-stroke channel that stays stout all the way down,
        // with subtle smooth organic plasma width modulation.
        let trunkBaseWidth: Float = 0.0046 + builder.unit() * 0.0007
        let trunkWidths = builder.trunkWidthProfile(count: trunk.count, baseWidth: trunkBaseWidth)
        let trunkBrightness = (0..<trunk.count).map { index -> Float in
            let t = Float(index) / Float(max(1, trunk.count - 1))
            return 1.0 - t * 0.06
        }
        let trunkProgress = builder.progressProfile(for: trunk, startY: max(0, start.y), reach: reach)
        builder.append(trunk, widths: trunkWidths, brightnesses: trunkBrightness, progresses: trunkProgress, order: 0)

        // Curvature-biased Tier-1 primary forks cascading downward and outward from trunk elbows.
        let bends = builder.bendScores(along: trunk)
        let primaryCount = 4 + (builder.unit() < 0.70 ? 1 : 0) + (builder.unit() < 0.35 ? 1 : 0)
        let majorCount = builder.unit() < 0.55 ? 2 : 1
        var majorIndices = Set<Int>()
        majorIndices.insert(builder.unit() < 0.65 ? 0 : 1)
        if majorCount > 1 && primaryCount >= 3 {
            majorIndices.insert(majorIndices.contains(0) ? 1 + (builder.unit() < 0.55 ? 0 : 1) : 0)
        }

        struct BranchRecord {
            let points: [SIMD2<Float>]
            let widths: [Float]
            let brightnesses: [Float]
            let progresses: [Float]
            let length: Float
            let side: Float
            let isMajor: Bool
        }
        var primaries: [BranchRecord] = []
        primaries.reserveCapacity(primaryCount)

        let minIndex = 10
        let maxIndex = max(minIndex + 1, trunk.count - 18)
        let span = Float(maxIndex - minIndex)
        var lastSide: Float = builder.unit() < 0.5 ? -1 : 1
        var sameSideStreak = 0

        for branch in 0..<primaryCount {
            let bandStart = minIndex + Int(Float(branch) / Float(primaryCount) * span)
            let bandEnd = minIndex + Int(Float(branch + 1) / Float(primaryCount) * span)
            let anchor = builder.bestElbow(in: bandStart...max(bandStart, bandEnd), bends: bends)
            let root = trunk[anchor]
            let bend = bends[anchor]
            var side: Float
            if abs(bend) > 0.18 && builder.unit() < 0.70 {
                side = bend > 0 ? 1 : -1
            } else {
                side = -lastSide
            }
            if side == lastSide {
                sameSideStreak += 1
                if sameSideStreak >= 2 {
                    side = -lastSide
                    sameSideStreak = 0
                }
            } else {
                sameSideStreak = 0
            }
            lastSide = side

            let isMajor = majorIndices.contains(branch)
            let length = (isMajor ? (0.34 + builder.unit() * 0.24) : (0.14 + builder.unit() * 0.16)) * reach
            // Keep horizontal spread calibrated for widescreen aspect so forks cascade gracefully downward (~22-42 deg).
            let dx = side * length * (isMajor ? (0.20 + builder.unit() * 0.20) : (0.22 + builder.unit() * 0.24))
            let dy = length * (isMajor ? (0.76 + builder.unit() * 0.24) : (0.68 + builder.unit() * 0.30))
            let tip = SIMD2(max(-0.04, min(1.04, root.x + dx)), min(0.995, root.y + dy))

            // High subdivision on every fork so branches share the same short-segment organic texture as the trunk.
            let levels = isMajor ? 6 : 5
            let points = builder.path(
                from: root,
                to: tip,
                displacement: length * (0.095 + builder.unit() * 0.030),
                levels: levels,
                macroDecay: 0.58,
                microDecay: 0.61,
                kinkiness: 0.44,
                splitJitter: 0.13,
                clampX: -0.06...1.06
            )
            let startWidth = trunkWidths[anchor] * (isMajor ? (0.32 + builder.unit() * 0.08) : (0.22 + builder.unit() * 0.07))
            let endWidth = max(0.00036, startWidth * (isMajor ? 0.24 : 0.28))
            let startBrightness = isMajor ? (0.64 + builder.unit() * 0.16) : (0.46 + builder.unit() * 0.18)
            let endBrightness = startBrightness * 0.22
            let widths = builder.taperProfile(count: points.count, from: startWidth, to: endWidth)
            let brightnesses = builder.taperProfile(count: points.count, from: startBrightness, to: endBrightness)
            let progresses = builder.branchProgressProfile(count: points.count, from: trunkProgress[anchor], length: length, reach: reach)

            builder.append(points, widths: widths, brightnesses: brightnesses, progresses: progresses, order: 1)
            primaries.append(BranchRecord(points: points, widths: widths, brightnesses: brightnesses,
                                          progresses: progresses, length: length, side: side, isMajor: isMajor))
        }

        // Tier-2 delicate secondary twigs with 4 levels (16 short organic segments each).
        for primary in primaries {
            let twigCount = primary.isMajor ? (builder.unit() < 0.60 ? 3 : 2) : (builder.unit() < 0.78 ? 1 : 0)
            guard twigCount > 0, primary.points.count >= 8 else { continue }
            for twig in 0..<twigCount {
                let frac = (0.18 + (Float(twig) + 0.30 + builder.unit() * 0.45) / Float(twigCount) * 0.58)
                let anchor = max(3, min(primary.points.count - 4, Int(frac * Float(primary.points.count - 1))))
                let root = primary.points[anchor]
                let tangent = Builder.normalized(primary.points[min(primary.points.count - 1, anchor + 3)] - primary.points[max(0, anchor - 3)])
                let side: Float = (twig % 2 == 0 ? primary.side : -primary.side) * (builder.unit() < 0.25 ? -1 : 1)
                let angle = side * (0.24 + builder.unit() * 0.42)
                let c = cos(angle), s = sin(angle)
                var dir = SIMD2(tangent.x * c - tangent.y * s, tangent.x * s + tangent.y * c)
                dir.x *= 0.68
                dir.y = max(0.55, dir.y)
                dir = Builder.normalized(dir)

                let length = primary.length * (0.28 + builder.unit() * 0.26)
                let tip = SIMD2(max(-0.06, min(1.06, root.x + dir.x * length)), min(0.998, root.y + dir.y * length))
                let points = builder.path(
                    from: root,
                    to: tip,
                    displacement: length * (0.115 + builder.unit() * 0.035),
                    levels: 4,
                    macroDecay: 0.60,
                    microDecay: 0.62,
                    kinkiness: 0.45,
                    splitJitter: 0.13,
                    clampX: -0.08...1.08
                )
                let startWidth = max(0.00042, primary.widths[anchor] * (0.58 + builder.unit() * 0.14))
                let endWidth = max(0.00030, startWidth * 0.38)
                let startBrightness = min(0.52, primary.brightnesses[anchor] * (0.72 + builder.unit() * 0.14))
                let endBrightness = startBrightness * 0.20
                let widths = builder.taperProfile(count: points.count, from: startWidth, to: endWidth)
                let brightnesses = builder.taperProfile(count: points.count, from: startBrightness, to: endBrightness)
                let progresses = builder.branchProgressProfile(count: points.count, from: primary.progresses[anchor], length: length, reach: reach)
                builder.append(points, widths: widths, brightnesses: brightnesses, progresses: progresses, order: 2)
            }
        }

        // One or two delicate wispy offshoots directly off trunk elbows (16 short segments each).
        let wispCount = builder.unit() < 0.65 ? 2 : 1
        for wisp in 0..<wispCount {
            let anchor = minIndex + 8 + Int(((Float(wisp) * 0.45 + 0.18 + builder.unit() * 0.26).truncatingRemainder(dividingBy: 0.76)) * span)
            let safeAnchor = max(minIndex, min(maxIndex, anchor))
            let root = trunk[safeAnchor]
            let side: Float = (wisp % 2 == 0 ? 1 : -1) * (builder.unit() < 0.35 ? -1 : 1)
            let length = (0.075 + builder.unit() * 0.085) * reach
            let tip = SIMD2(max(-0.06, min(1.06, root.x + side * length * (0.48 + builder.unit() * 0.32))),
                            min(0.995, root.y + length * (0.45 + builder.unit() * 0.45)))
            let points = builder.path(
                from: root,
                to: tip,
                displacement: length * 0.125,
                levels: 4,
                macroDecay: 0.60,
                microDecay: 0.62,
                kinkiness: 0.45,
                splitJitter: 0.13,
                clampX: -0.08...1.08
            )
            let startWidth = max(0.00044, trunkWidths[safeAnchor] * (0.16 + builder.unit() * 0.04))
            let widths = builder.taperProfile(count: points.count, from: startWidth, to: 0.00030)
            let brightnesses = builder.taperProfile(count: points.count, from: 0.38 + builder.unit() * 0.12, to: 0.09)
            let progresses = builder.branchProgressProfile(count: points.count, from: trunkProgress[safeAnchor], length: length, reach: reach)
            builder.append(points, widths: widths, brightnesses: brightnesses, progresses: progresses, order: 2)
        }

        return builder.segments
    }

    private struct Builder {
        var seed: UInt64
        var segments: [LightningSegment] = []
        init(seed: UInt64) { self.seed = seed; segments.reserveCapacity(maximumSegments) }

        mutating func unit() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float((seed >> 40) & 0xFFFFFF) / Float(0xFFFFFF)
        }
        mutating func signed() -> Float { unit() * 2 - 1 }
        mutating func gaussian() -> Float { (signed() + signed() + signed()) / 1.7 }
        mutating func kink(_ kinkiness: Float) -> Float {
            let g = gaussian()
            let shaped = g * (0.68 + kinkiness * abs(g))
            return max(-1.95, min(1.95, shaped))
        }

        static func normalized(_ v: SIMD2<Float>) -> SIMD2<Float> {
            let len = max(0.00001, sqrt(v.x * v.x + v.y * v.y))
            return v / len
        }

        mutating func path(
            from start: SIMD2<Float>,
            to end: SIMD2<Float>,
            displacement: Float,
            levels: Int,
            macroDecay: Float,
            microDecay: Float,
            kinkiness: Float,
            splitJitter: Float,
            clampX: ClosedRange<Float>
        ) -> [SIMD2<Float>] {
            var points = [start, end]
            var amplitude = displacement
            for level in 0..<levels {
                var refined: [SIMD2<Float>] = []
                refined.reserveCapacity(points.count * 2 - 1)
                let jitterScale: Float = level < 3 ? splitJitter : splitJitter * 0.8
                for index in 0..<(points.count - 1) {
                    let a = points[index], b = points[index + 1]
                    let delta = b - a
                    let length = max(0.00001, sqrt(delta.x * delta.x + delta.y * delta.y))
                    let perpendicular = SIMD2(-delta.y, delta.x) / length
                    let split = 0.5 + signed() * jitterScale
                    var offset = amplitude * kink(kinkiness)
                    if level >= 3 {
                        let limit = length * 0.36
                        offset = max(-limit, min(limit, offset))
                    }
                    var midpoint = a + delta * split + perpendicular * offset
                    midpoint.x = max(clampX.lowerBound, min(clampX.upperBound, midpoint.x))
                    // Prevent pathological upward loop-backs while retaining organic horizontal kinks.
                    let minY = min(a.y, b.y) - length * 0.10
                    midpoint.y = max(max(-0.02, minY), min(1.02, midpoint.y))
                    refined.append(a)
                    refined.append(midpoint)
                }
                refined.append(end)
                points = refined
                amplitude *= level < 2 ? macroDecay : microDecay
            }
            return points
        }

        mutating func trunkWidthProfile(count: Int, baseWidth: Float) -> [Float] {
            let nodeCount = 9
            var nodes = [Float](repeating: 1, count: nodeCount)
            for i in 1..<(nodeCount - 1) {
                nodes[i] = 1.0 + signed() * 0.11
            }
            return (0..<count).map { index in
                let t = Float(index) / Float(max(1, count - 1))
                let scaled = t * Float(nodeCount - 1)
                let i0 = min(nodeCount - 2, Int(scaled))
                let f = scaled - Float(i0)
                let smooth = f * f * (3 - 2 * f)
                let modulation = nodes[i0] + (nodes[i0 + 1] - nodes[i0]) * smooth
                return baseWidth * (1.0 - t * 0.20) * modulation
            }
        }

        func taperProfile(count: Int, from startValue: Float, to endValue: Float) -> [Float] {
            (0..<count).map { index in
                let t = Float(index) / Float(max(1, count - 1))
                let curve = pow(t, 0.85)
                return startValue + (endValue - startValue) * curve
            }
        }

        func progressProfile(for points: [SIMD2<Float>], startY: Float, reach: Float) -> [Float] {
            let invReach = 1.0 / max(0.1, reach)
            var result: [Float] = []
            result.reserveCapacity(points.count)
            var highest: Float = 0
            for point in points {
                let p = max(highest, min(1, max(0, (point.y - startY) * invReach)))
                highest = p
                result.append(p)
            }
            return result
        }

        func branchProgressProfile(count: Int, from rootProgress: Float, length: Float, reach: Float) -> [Float] {
            let span = min(1 - rootProgress, max(0.05, length / max(0.1, reach)))
            return (0..<count).map { index in
                let t = Float(index) / Float(max(1, count - 1))
                return min(1, rootProgress + t * span)
            }
        }

        func bendScores(along points: [SIMD2<Float>]) -> [Float] {
            var scores = [Float](repeating: 0, count: points.count)
            let stride = 4
            guard points.count > stride * 2 else { return scores }
            for i in stride..<(points.count - stride) {
                let incoming = Self.normalized(points[i] - points[i - stride])
                let outgoing = Self.normalized(points[i + stride] - points[i])
                scores[i] = incoming.x * outgoing.y - incoming.y * outgoing.x
            }
            return scores
        }

        mutating func bestElbow(in range: ClosedRange<Int>, bends: [Float]) -> Int {
            var best = range.lowerBound
            var bestScore: Float = -1
            for i in range {
                let score = abs(bends[i]) + unit() * 0.14
                if score > bestScore {
                    bestScore = score
                    best = i
                }
            }
            return best
        }

        mutating func append(
            _ points: [SIMD2<Float>],
            widths: [Float],
            brightnesses: [Float],
            progresses: [Float],
            order: UInt8
        ) {
            for i in 0..<(points.count - 1) where segments.count < maximumSegments {
                segments.append(LightningSegment(
                    start: points[i],
                    end: points[i + 1],
                    width: widths[i],
                    endWidth: widths[i + 1],
                    brightness: brightnesses[i],
                    endBrightness: brightnesses[i + 1],
                    startProgress: progresses[i],
                    endProgress: progresses[i + 1],
                    order: order
                ))
            }
        }
    }
}
