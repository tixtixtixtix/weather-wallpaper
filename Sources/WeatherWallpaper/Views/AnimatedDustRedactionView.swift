import AppKit
import CoreText
import Foundation
import SwiftUI

/// Reading direction resolved from the location string itself so RTL scripts
/// (Arabic, Hebrew, Persian, Urdu, etc.) reassemble and reveal right-to-left
/// even when macOS UI is set to an LTR language.
enum LocationTextDirection: Equatable, Sendable {
    case leftToRight
    case rightToLeft

    static func detect(for text: String) -> LocationTextDirection {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isStrongRTL(v) {
                return .rightToLeft
            }
            if isStrongLTR(v) {
                return .leftToRight
            }
        }
        return NSParagraphStyle.defaultWritingDirection(forLanguage: nil) == .rightToLeft
            ? .rightToLeft
            : .leftToRight
    }

    private static func isStrongRTL(_ v: UInt32) -> Bool {
        // Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic, Arabic Extended,
        // and Hebrew/Arabic Presentation Forms.
        (0x0590...0x08FF).contains(v)
            || (0xFB1D...0xFDFF).contains(v)
            || (0xFE70...0xFEFF).contains(v)
            || (0x10800...0x10FFF).contains(v)
            || (0x1E800...0x1EFFF).contains(v)
    }

    private static func isStrongLTR(_ v: UInt32) -> Bool {
        (0x0041...0x005A).contains(v) // A-Z
            || (0x0061...0x007A).contains(v) // a-z
            || (0x00C0...0x02AF).contains(v) // Latin Extended
            || (0x0370...0x058F).contains(v) // Greek, Cyrillic, Armenian
            || (0x0900...0x1FFF).contains(v) // Indic, Thai, Georgian, etc.
            || (0x3040...0x30FF).contains(v) // Hiragana, Katakana
            || (0x3400...0x9FFF).contains(v) // CJK
            || (0xAC00...0xD7AF).contains(v) // Hangul
    }
}

/// CoreText-sampled target point on an actual rendered letter of a revealed location title.
struct GlyphDustTarget: Equatable, Sendable {
    let x: Double
    let y: Double
    /// Normalized reading-order position in `[0, 1]`: `0` is the first letter to appear
    /// (leftmost for LTR, rightmost for RTL) and `1` is the final letter.
    let readingOrder: Double
}

/// Samples target coordinates directly from the CoreText glyph outlines of `text` so dust
/// particles physically converge onto each letter as it materializes.
/// Only constructed AFTER anonymization is turned off (never while anonymized).
struct LocationGlyphLayout: Sendable {
    let textWidth: CGFloat
    let direction: LocationTextDirection
    let targets: [GlyphDustTarget]

    static func sample(
        text: String,
        fontSize: CGFloat = 15.0,
        weight: NSFont.Weight = .semibold,
        maxWidth: CGFloat,
        rowHeight: CGFloat,
        targetCount: Int
    ) -> LocationGlyphLayout {
        let direction = LocationTextDirection.detect(for: text)
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let clampedWidth = max(12, min(maxWidth, ceil(rawWidth)))
        let baselineY = (rowHeight + ascent - descent) * 0.5

        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        var glyphBoxes: [CGRect] = []

        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRangeMake(0, 0), &glyphs)
            CTRunGetPositions(run, CFRangeMake(0, 0), &positions)

            let runAttributes = CTRunGetAttributes(run) as NSDictionary
            let runFont: CTFont = (runAttributes[kCTFontAttributeName as String] as? NSFont).map { $0 as CTFont } ?? (font as CTFont)

            for idx in 0..<count {
                let pos = positions[idx]
                guard pos.x < maxWidth else { continue }
                let glyphRect = CTFontGetBoundingRectsForGlyphs(runFont, .horizontal, &glyphs[idx], nil, 1)
                guard glyphRect.width > 0.5 && glyphRect.height > 0.5 else { continue }
                // Convert CoreText Y-up glyph box to SwiftUI Y-down coordinates inside `rowHeight`.
                let swiftUIRect = CGRect(
                    x: pos.x + glyphRect.minX,
                    y: baselineY - glyphRect.maxY,
                    width: glyphRect.width,
                    height: glyphRect.height
                )
                glyphBoxes.append(swiftUIRect)
            }
        }

        if glyphBoxes.isEmpty {
            glyphBoxes = [CGRect(x: 0, y: rowHeight * 0.22, width: clampedWidth, height: rowHeight * 0.56)]
        }

        // Order glyph boxes visually in reading order so particles sweep cleanly across every letter.
        let orderedBoxes = glyphBoxes.sorted { lhs, rhs in
            direction == .rightToLeft ? lhs.midX > rhs.midX : lhs.midX < rhs.midX
        }

        let count = max(1, targetCount)
        var rng = SplitMix64(state: 0x474C_5950_485F_5245 ^ UInt64(clampedWidth.bitPattern))
        var sampled: [GlyphDustTarget] = []
        sampled.reserveCapacity(count)

        let totalWidth = max(1.0, Double(clampedWidth))
        for i in 0..<count {
            let boxIndex = (i * orderedBoxes.count) / count
            let box = orderedBoxes[min(orderedBoxes.count - 1, boxIndex)]
            let px = Double(box.minX) + rng.nextUnit() * Double(box.width)
            let py = Double(box.minY) + rng.nextUnit() * Double(box.height)
            let clampedX = min(max(px, 1.0), max(1.0, Double(maxWidth) - 1.0))
            let clampedY = min(max(py, 1.0), max(1.0, Double(rowHeight) - 1.0))
            let rawOrder: Double
            switch direction {
            case .leftToRight:
                rawOrder = min(1.0, max(0.0, clampedX / totalWidth))
            case .rightToLeft:
                rawOrder = min(1.0, max(0.0, (totalWidth - clampedX) / totalWidth))
            }
            sampled.append(GlyphDustTarget(x: clampedX, y: clampedY, readingOrder: rawOrder))
        }

        return LocationGlyphLayout(textWidth: clampedWidth, direction: direction, targets: sampled)
    }

    /// Computes a particle's interpolated `(x, y, opacityMultiplier)` during a `0 -> 1`
    /// reassembly (`dust -> letter`) transition, sweeping in reading direction.
    static func reassembleStep(
        from dust: DustParticleSample,
        to target: GlyphDustTarget,
        progress: Double,
        particleIndex: UInt64
    ) -> (x: Double, y: Double, opacity: Double, diameter: Double) {
        // Stagger each letter's convergence along the reading-direction sweep wave:
        // first letter converges during [0.00...0.42], last letter during [0.46...0.96].
        let letterStart = target.readingOrder * 0.48
        let letterEnd = min(1.0, letterStart + 0.44)
        let u = smoothstep(edge0: letterStart, edge1: letterEnd, x: progress)

        // Subtle organic swirl arc perpendicular to travel path that decays smoothly to 0 as dust locks onto the glyph.
        let dx = target.x - dust.x
        let dy = target.y - dust.y
        let swirlSign = (particleIndex & 1) == 0 ? 1.0 : -1.0
        let swirlAmplitude = sin(u * .pi) * (2.6 + Double(particleIndex % 5) * 0.55) * swirlSign
        let len = max(1.0, hypot(dx, dy))
        let perpX = -dy / len
        let perpY = dx / len

        // Ease-in-out cubic position convergence onto the letter stroke.
        let eased = u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
        let x = dust.x + dx * eased + perpX * swirlAmplitude
        let y = dust.y + dy * eased + perpY * swirlAmplitude

        // Dust brightens briefly while condensing onto the letter, then dissolves right as the letter locks in.
        let condenseBoost = 1.0 + 0.35 * sin(u * .pi)
        let dissolveAfterReveal = 1.0 - smoothstep(edge0: 0.72, edge1: 1.0, x: u)
        let baseAlpha = max(0.32, dust.opacity)
        let opacity = min(0.98, max(0.0, baseAlpha * condenseBoost * dissolveAfterReveal))
        let diameter = dust.diameter * (1.0 - 0.25 * u)

        return (x, y, opacity, max(0.75, diameter))
    }

    /// Exact reverse of `reassembleStep`: lifts particles off each letter (sweeping backward
    /// from the trailing letter to the leading letter) and lands them seamlessly onto their
    /// live `DustParticleSample` destinations in the drifting dust cloud.
    static func disintegrateStep(
        from target: GlyphDustTarget,
        to dust: DustParticleSample,
        progress: Double,
        particleIndex: UInt64
    ) -> (x: Double, y: Double, opacity: Double, diameter: Double) {
        let reverseProgress = 1.0 - min(1.0, max(0.0, progress))
        let letterStart = target.readingOrder * 0.48
        let letterEnd = min(1.0, letterStart + 0.44)
        // `u == 1` while the letter is still solid; `u -> 0` as the letter dissolves into dust.
        let u = smoothstep(edge0: letterStart, edge1: letterEnd, x: reverseProgress)

        let dx = target.x - dust.x
        let dy = target.y - dust.y
        let swirlSign = (particleIndex & 1) == 0 ? 1.0 : -1.0
        let swirlAmplitude = sin(u * .pi) * (2.6 + Double(particleIndex % 5) * 0.55) * swirlSign
        let len = max(1.0, hypot(dx, dy))
        let perpX = -dy / len
        let perpY = dx / len

        let eased = u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
        let x = dust.x + dx * eased + perpX * swirlAmplitude
        let y = dust.y + dy * eased + perpY * swirlAmplitude

        // Particles emerge brightly as the letter breaks apart, then settle smoothly into `dust.opacity`.
        let emerge = 1.0 - smoothstep(edge0: 0.72, edge1: 1.0, x: u)
        let burstLift = 0.26 * sin(u * .pi)
        let settledOpacity = dust.opacity + burstLift
        let opacity = min(0.98, max(0.0, settledOpacity * emerge))
        let diameter = dust.diameter * (1.0 - 0.25 * u)

        return (x, y, opacity, max(0.75, diameter))
    }

    private static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }
}

/// Determines the frame rate and pause state of `AnimatedDustRedactionView` based on
/// window visibility/occlusion, Low Power Mode, Reduce Motion, sleep, and thermal state.
enum DustAnimationCadence: Equatable, Sendable {
    case active(fps: Double)
    case throttled(fps: Double)
    case paused

    var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }

    var minimumInterval: TimeInterval {
        switch self {
        case let .active(fps), let .throttled(fps):
            return 1.0 / max(1.0, fps)
        case .paused:
            return 1.0
        }
    }

    static func resolve(
        isOccluded: Bool,
        isLowPowerMode: Bool,
        isReduceMotion: Bool,
        isSuspended: Bool,
        thermalState: ProcessInfo.ThermalState = .nominal
    ) -> DustAnimationCadence {
        if isOccluded || isSuspended || isReduceMotion || thermalState == .critical {
            return .paused
        }
        if isLowPowerMode || thermalState == .serious {
            return .throttled(fps: 10)
        }
        return .active(fps: 30)
    }
}

/// Evaluated screen-space sample for one dust particle at a specific point in time.
struct DustParticleSample: Equatable, Sendable {
    let x: Double
    let y: Double
    let diameter: Double
    let white: Double
    let opacity: Double
    let cycle: Int64
}

/// Pure, deterministic particle field powering `AnimatedDustRedactionView`.
/// Stores zero location data so anonymization is structural by construction.
struct DustParticleField: Sendable {
    struct Particle: Sendable {
        let index: UInt64
        let diameter: Double
        let white: Double
        let isFringe: Bool
        let lifeDuration: Double
        let lifeOffset: Double
        let driftX: Double
        let driftY: Double
        let turbFreqX: Double
        let turbFreqY: Double
        let turbPhaseX: Double
        let turbPhaseY: Double
        let turbAmpX: Double
        let turbAmpY: Double
        let pulseFreq: Double
        let pulsePhase: Double
        let minOpacity: Double
        let maxOpacity: Double
    }

    static let defaultParticleCount = 210
    static let defaultSeed: UInt64 = 0x5745_4154_4845_5221
    static let calmSpeedMultiplier: Double = 0.60
    static let minimumDiameter: Double = 1.0
    static let maximumDiameter: Double = 2.5
    static let minimumActiveOpacity: Double = 0.15
    static let maximumActiveOpacity: Double = 0.95

    static let sharedLow = DustParticleField(particleCount: DesktopWidgetDustDensity.low.particleCount, seed: defaultSeed)
    static let sharedDefault = DustParticleField(particleCount: DesktopWidgetDustDensity.medium.particleCount, seed: defaultSeed)
    static let sharedHigh = DustParticleField(particleCount: DesktopWidgetDustDensity.high.particleCount, seed: defaultSeed)

    static func cached(particleCount: Int, seed: UInt64 = defaultSeed) -> DustParticleField {
        if seed == defaultSeed {
            switch particleCount {
            case DesktopWidgetDustDensity.low.particleCount: return sharedLow
            case DesktopWidgetDustDensity.medium.particleCount: return sharedDefault
            case DesktopWidgetDustDensity.high.particleCount: return sharedHigh
            default: break
            }
        }
        return DustParticleField(particleCount: particleCount, seed: seed)
    }

    let seed: UInt64
    let particles: [Particle]

    init(particleCount: Int = DustParticleField.defaultParticleCount, seed: UInt64 = DustParticleField.defaultSeed) {
        let clampedCount = max(1, particleCount)
        self.seed = seed
        var rng = SplitMix64(state: seed)
        var built: [Particle] = []
        built.reserveCapacity(clampedCount)

        for index in 0..<clampedCount {
            let isFringe = rng.nextUnit() < 0.22
            let sizeRoll = rng.nextUnit()
            let diameter: Double
            if isFringe {
                // Fringe speckles stay extra fine (1.0pt–1.70pt) for crisp disintegration edges.
                diameter = Self.minimumDiameter + pow(sizeRoll, 1.55) * 0.70
            } else {
                // Core speckles span 1.0pt–2.5pt, weighted toward delicate razor-crisp grains.
                diameter = Self.minimumDiameter + pow(sizeRoll, 1.75) * (Self.maximumDiameter - Self.minimumDiameter)
            }

            // Luminance variation within the dust palette.
            let white = isFringe ? (0.76 + rng.nextUnit() * 0.20) : (0.82 + rng.nextUnit() * 0.18)

            // Individual lifecycles (3.8–7.8s) staggered evenly so respawns happen continuously.
            let lifeDuration = 3.8 + rng.nextUnit() * 4.0
            let lifeOffset = rng.nextUnit() * lifeDuration

            // Gentle drift with a subtle organic dispersion bias.
            let driftAngle = rng.nextUnit() * (.pi * 2.0)
            let driftDistance = (isFringe ? 3.5 : 2.2) + rng.nextUnit() * (isFringe ? 4.5 : 3.6)
            let driftX = cos(driftAngle) * driftDistance + (isFringe ? 1.8 : 1.0)
            let driftY = sin(driftAngle) * (driftDistance * 0.45)

            // Slow, calming dual-axis turbulence.
            let turbFreqX = 0.45 + rng.nextUnit() * 0.75
            let turbFreqY = 0.40 + rng.nextUnit() * 0.70
            let turbPhaseX = rng.nextUnit() * (.pi * 2.0)
            let turbPhaseY = rng.nextUnit() * (.pi * 2.0)
            let turbAmpX = 1.0 + rng.nextUnit() * 2.1
            let turbAmpY = 0.65 + rng.nextUnit() * 1.45

            // Independent shimmer pulsing within 0.15–0.95.
            let pulseFreq = 0.9 + rng.nextUnit() * 1.8
            let pulsePhase = rng.nextUnit() * (.pi * 2.0)
            let minOpacity = Self.minimumActiveOpacity
            let maxOpacity = isFringe
                ? (0.42 + rng.nextUnit() * 0.34)
                : (0.62 + rng.nextUnit() * (Self.maximumActiveOpacity - 0.62))

            built.append(
                Particle(
                    index: UInt64(index),
                    diameter: diameter,
                    white: white,
                    isFringe: isFringe,
                    lifeDuration: lifeDuration,
                    lifeOffset: lifeOffset,
                    driftX: driftX,
                    driftY: driftY,
                    turbFreqX: turbFreqX,
                    turbFreqY: turbFreqY,
                    turbPhaseX: turbPhaseX,
                    turbPhaseY: turbPhaseY,
                    turbAmpX: turbAmpX,
                    turbAmpY: turbAmpY,
                    pulseFreq: pulseFreq,
                    pulsePhase: pulsePhase,
                    minOpacity: minOpacity,
                    maxOpacity: maxOpacity
                )
            )
        }

        self.particles = built
    }

    /// Evaluates one particle at timestamp `time` (seconds) inside a bounding box of `size`.
    func sample(
        _ particle: Particle,
        at time: TimeInterval,
        in size: CGSize,
        speedMultiplier: Double = DustParticleField.calmSpeedMultiplier
    ) -> DustParticleSample {
        let width = max(1, Double(size.width))
        let height = max(1, Double(size.height))
        let scaledTime = time * max(0.1, speedMultiplier)

        let elapsed = scaledTime + particle.lifeOffset
        let rawCycle = floor(elapsed / particle.lifeDuration)
        let cycle = Int64(rawCycle)
        let age = (elapsed - rawCycle * particle.lifeDuration) / particle.lifeDuration

        let (homeNX, homeNY) = respawnAnchor(for: particle, cycle: cycle)

        // Centered drift progression around mid-life so particles stay anchored near their home cluster.
        let centeredAge = age - 0.5
        let turbX = sin(scaledTime * particle.turbFreqX + particle.turbPhaseX) * particle.turbAmpX
            + cos(scaledTime * particle.turbFreqX * 0.63 + particle.turbPhaseY) * (particle.turbAmpX * 0.42)
        let turbY = cos(scaledTime * particle.turbFreqY + particle.turbPhaseY) * particle.turbAmpY
            + sin(scaledTime * particle.turbFreqY * 0.59 + particle.turbPhaseX) * (particle.turbAmpY * 0.42)

        let rawX = homeNX * width + particle.driftX * centeredAge + turbX
        let rawY = homeNY * height + particle.driftY * centeredAge + turbY

        let radius = particle.diameter * 0.5
        let x = min(max(rawX, radius), max(radius, width - radius))
        let y = min(max(rawY, radius), max(radius, height - radius))

        // Normalized position inside the box for soft elliptical falloff toward all edges.
        let nx = x / width
        let ny = y / height
        let edgeFade = Self.edgeFalloff(nx: nx, ny: ny, isFringe: particle.isFringe)

        // Smooth respawn fade-in and fade-out envelope.
        let fadeIn = Self.smoothstep(edge0: 0.0, edge1: 0.16, x: age)
        let fadeOut = 1.0 - Self.smoothstep(edge0: 0.80, edge1: 1.0, x: age)
        let lifeEnvelope = fadeIn * fadeOut

        // Organic independent opacity shimmer (0.15...0.95 at peak life).
        let shimmerWave = 0.5 + 0.5 * sin(scaledTime * particle.pulseFreq + particle.pulsePhase)
        let pulseOpacity = particle.minOpacity + (particle.maxOpacity - particle.minOpacity) * shimmerWave
        let finalOpacity = min(Self.maximumActiveOpacity, max(0.0, pulseOpacity * lifeEnvelope * edgeFade))

        return DustParticleSample(
            x: x,
            y: y,
            diameter: particle.diameter,
            white: particle.white,
            opacity: finalOpacity,
            cycle: cycle
        )
    }

    func samples(
        at time: TimeInterval,
        in size: CGSize,
        speedMultiplier: Double = DustParticleField.calmSpeedMultiplier
    ) -> [DustParticleSample] {
        particles.map { sample($0, at: time, in: size, speedMultiplier: speedMultiplier) }
    }

    /// Generates a deterministic center-weighted anchor `(nx, ny)` in `[0, 1] x [0, 1]`
    /// for a particle's current lifecycle generation, giving dense center clustering and
    /// soft scattered falloff toward the edges on every respawn.
    private func respawnAnchor(for particle: Particle, cycle: Int64) -> (Double, Double) {
        let mixedSeed = seed
            ^ (particle.index &+ 1) &* 0x9E37_79B9_7F4A_7C15
            ^ UInt64(bitPattern: cycle &+ 0x517C_C1B7) &* 0xBF58_476D_1CE4_E5B9
        var rng = SplitMix64(state: mixedSeed)

        if particle.isFringe {
            let nx = (rng.nextUnit() + rng.nextUnit()) * 0.5
            let ny = (rng.nextUnit() + rng.nextUnit()) * 0.5
            return (0.01 + nx * 0.98, 0.04 + ny * 0.92)
        }

        // Core cloud: mixture of a flush-left horizontal title band and a denser
        // center-weighted Irwin-Hall cluster so the dust lines up cleanly with the
        // temperature/condition left edge while retaining organic center fullness.
        let useCenterCluster = rng.nextUnit() < 0.56
        let nx: Double
        if useCenterCluster {
            let bellX = (rng.nextUnit() + rng.nextUnit() + rng.nextUnit()) / 3.0
            nx = 0.04 + bellX * 0.80
        } else {
            let softBand = rng.nextUnit() * 0.90
            nx = 0.005 + softBand
        }

        let bellY = (rng.nextUnit() + rng.nextUnit() + rng.nextUnit()) / 3.0
        let ny = 0.08 + bellY * 0.84
        return (nx, ny)
    }

    private static func edgeFalloff(nx: Double, ny: Double, isFringe: Bool) -> Double {
        // Keep the leading edge (`nx -> 0`) crisp and flush with the left text margin,
        // while letting the trailing edge (`nx -> 1`) and top/bottom edges feather organically.
        let leftFade = smoothstep(edge0: 0.0, edge1: isFringe ? 0.04 : 0.025, x: nx)
        let rightFade = 1.0 - smoothstep(edge0: isFringe ? 0.72 : 0.78, edge1: 1.0, x: nx)
        let dy = abs(ny - 0.50) * 2.0
        let verticalFade = 1.0 - smoothstep(edge0: isFringe ? 0.52 : 0.64, edge1: 1.12, x: dy)
        return max(0.24, min(leftFade, rightFade) * verticalFade)
    }

    private static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }
}

private struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextUnit() -> Double {
        Double(next() >> 11) * (1.0 / Double(UInt64(1) << 53))
    }
}

/// Reusable live animated particle "dust" redaction view (similar to iMessage Invisible Ink
/// or Telegram spoilers). Never receives or renders the underlying redacted text.
///
/// Renders `DustParticleField` inside an isolated 8-bit AppKit layer (`DustLayerNSView`) driven
/// by a coalesced 15 fps `DispatchSourceTimer` (8 fps throttled, 0 fps when paused/occluded).
/// This eliminates SwiftUI's 120 Hz `TimelineView` display link and avoids invalidating sibling
/// widget views, while preserving a 100% seamless pixel-exact handoff with `LocationReassemblyRow`.
struct AnimatedDustRedactionView: View {
    let cadence: DustAnimationCadence
    let speedMultiplier: Double
    let particleTint: WidgetRGBColor
    let particleCount: Int
    private let field: DustParticleField

    /// Fixed reference epoch shared with `LocationReassemblyRow` for seamless transition handoff.
    static let referenceOrigin = Date(timeIntervalSinceReferenceDate: 788_918_400) // 2026-01-01 UTC

    init(
        particleCount: Int = DustParticleField.defaultParticleCount,
        cadence: DustAnimationCadence = .active(fps: 30),
        speedMultiplier: Double = DustParticleField.calmSpeedMultiplier,
        particleTint: WidgetRGBColor = WidgetRGBColor(red: 0.96, green: 0.98, blue: 1.0),
        seed: UInt64 = DustParticleField.defaultSeed
    ) {
        self.particleCount = max(1, particleCount)
        self.cadence = cadence
        self.speedMultiplier = speedMultiplier
        self.particleTint = particleTint.sanitized
        self.field = DustParticleField.cached(particleCount: particleCount, seed: seed)
    }

    var body: some View {
        Group {
            if cadence.isPaused {
                staticDustSnapshot
            } else {
                DustLayerRepresentable(
                    field: field,
                    particleTint: particleTint,
                    speedMultiplier: speedMultiplier,
                    targetFPS: targetTimerFPS
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Location hidden")
    }

    /// Calm dust moves ~0.5 pt/sec, so 15 fps active (8 fps throttled) is visually identical
    /// to 30 fps while cutting wakeups by ~88% and eliminating 120 Hz display links.
    private var targetTimerFPS: Int {
        switch cadence {
        case .active:
            return 15
        case .throttled:
            return 8
        case .paused:
            return 0
        }
    }

    /// Zero-timer static dust frame rendered when occluded, in Reduce Motion, or in snapshot tests.
    private var staticDustSnapshot: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { canvasContext, size in
            guard size.width > 0, size.height > 0 else { return }
            let baseR = particleTint.red
            let baseG = particleTint.green
            let baseB = particleTint.blue
            let frozenElapsed: TimeInterval = 4.2

            for particle in field.particles {
                let sample = field.sample(
                    particle,
                    at: frozenElapsed,
                    in: size,
                    speedMultiplier: speedMultiplier
                )
                guard sample.opacity > 0.01 else { continue }

                let shade = sample.white
                let r = min(1.0, baseR * shade)
                let g = min(1.0, baseG * shade)
                let b = min(1.0, baseB * shade)

                let half = sample.diameter * 0.5
                let rect = CGRect(
                    x: sample.x - half,
                    y: sample.y - half,
                    width: sample.diameter,
                    height: sample.diameter
                )
                canvasContext.fill(
                    Path(ellipseIn: rect),
                    with: .color(Color(red: r, green: g, blue: b, opacity: sample.opacity))
                )
            }
        }
    }
}

private struct DustLayerRepresentable: NSViewRepresentable {
    let field: DustParticleField
    let particleTint: WidgetRGBColor
    let speedMultiplier: Double
    let targetFPS: Int

    func makeNSView(context: Context) -> DustLayerNSView {
        let view = DustLayerNSView()
        view.configure(
            field: field,
            tint: particleTint,
            speedMultiplier: speedMultiplier,
            targetFPS: targetFPS
        )
        return view
    }

    func updateNSView(_ nsView: DustLayerNSView, context: Context) {
        nsView.configure(
            field: field,
            tint: particleTint,
            speedMultiplier: speedMultiplier,
            targetFPS: targetFPS
        )
    }

    static func dismantleNSView(_ nsView: DustLayerNSView, coordinator: ()) {
        nsView.stopTimer()
    }
}

/// Isolated 8-bit AppKit view rendering `DustParticleField` via direct `CGContext` ellipse fills
/// driven by a coalesced `DispatchSourceTimer` (zero SwiftUI invalidations, zero 120 Hz links).
@MainActor
final class DustLayerNSView: NSView {
    private var field: DustParticleField = .sharedDefault
    private var tint: WidgetRGBColor = WidgetRGBColor(red: 0.96, green: 0.98, blue: 1.0)
    private var speedMultiplier: Double = DustParticleField.calmSpeedMultiplier
    private var targetFPS: Int = 0
    private var scheduledFPS: Int = 0
    private let timerBox = DustTimerBox()

    var isTimerRunning: Bool { timerBox.isActive }
    var activeTimerFPS: Int { scheduledFPS }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncTimer()
        if window != nil {
            needsDisplay = true
        }
    }

    func configure(
        field: DustParticleField,
        tint: WidgetRGBColor,
        speedMultiplier: Double,
        targetFPS: Int
    ) {
        let sanitizedTint = tint.sanitized
        let changedVisuals = self.field.particles.count != field.particles.count
            || self.field.seed != field.seed
            || self.tint != sanitizedTint
            || self.speedMultiplier != speedMultiplier
        self.field = field
        self.tint = sanitizedTint
        self.speedMultiplier = speedMultiplier
        self.targetFPS = max(0, targetFPS)
        syncTimer()
        if changedVisuals {
            needsDisplay = true
        }
    }

    func stopTimer() {
        scheduledFPS = 0
        timerBox.cancel()
    }

    private func syncTimer() {
        guard window != nil, targetFPS > 0 else {
            stopTimer()
            return
        }
        guard scheduledFPS != targetFPS || !timerBox.isActive else { return }
        scheduledFPS = targetFPS
        let intervalMs = max(33, Int((1000.0 / Double(targetFPS)).rounded()))
        let leewayMs = max(8, min(25, intervalMs / 4))
        timerBox.schedule(intervalMilliseconds: intervalMs, leewayMilliseconds: leewayMs) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window != nil else { return }
                self.needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        ctx.clear(bounds)
        let elapsed = Date().timeIntervalSince(AnimatedDustRedactionView.referenceOrigin)
        let baseR = tint.red
        let baseG = tint.green
        let baseB = tint.blue

        for particle in field.particles {
            let sample = field.sample(
                particle,
                at: elapsed,
                in: size,
                speedMultiplier: speedMultiplier
            )
            guard sample.opacity > 0.01 else { continue }

            let shade = sample.white
            let r = min(1.0, baseR * shade)
            let g = min(1.0, baseG * shade)
            let b = min(1.0, baseB * shade)

            if sample.diameter >= 1.85 && sample.opacity >= 0.42 {
                let haloDiameter = sample.diameter * 1.30
                let haloHalf = haloDiameter * 0.5
                ctx.setFillColor(red: r, green: g, blue: b, alpha: sample.opacity * 0.11)
                ctx.fillEllipse(
                    in: CGRect(
                        x: sample.x - haloHalf,
                        y: sample.y - haloHalf,
                        width: haloDiameter,
                        height: haloDiameter
                    )
                )
            }

            let half = sample.diameter * 0.5
            ctx.setFillColor(red: r, green: g, blue: b, alpha: sample.opacity)
            ctx.fillEllipse(
                in: CGRect(
                    x: sample.x - half,
                    y: sample.y - half,
                    width: sample.diameter,
                    height: sample.diameter
                )
            )
        }
    }
}

private final class DustTimerBox {
    private var timer: DispatchSourceTimer?
    var isActive: Bool { timer != nil }

    func schedule(
        intervalMilliseconds: Int,
        leewayMilliseconds: Int,
        handler: @escaping () -> Void
    ) {
        cancel()
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(
            deadline: .now() + .milliseconds(intervalMilliseconds),
            repeating: .milliseconds(intervalMilliseconds),
            leeway: .milliseconds(leewayMilliseconds)
        )
        source.setEventHandler(handler: handler)
        timer = source
        source.resume()
    }

    func cancel() {
        timer?.cancel()
        timer = nil
    }

    deinit {
        timer?.cancel()
    }
}

/// Manages the location row with true anonymization when hidden, an animated
/// reading-direction dust-to-letter reassembly effect when revealed, and its exact
/// reverse disintegration animation when re-anonymized (supporting both LTR and RTL scripts).
struct LocationReassemblyRow: View {
    private enum TransitionMode {
        case reassembling
        case disintegrating
    }

    private struct ActiveTransition {
        let mode: TransitionMode
        let startDate: Date
        let dustAnchorTime: TimeInterval
        let layout: LocationGlyphLayout
        let particleToTarget: [Int]
    }

    let locationName: String
    let isAnonymized: Bool
    let dustWidth: CGFloat
    let rowHeight: CGFloat
    let cadence: DustAnimationCadence
    let particleCount: Int
    let particleTint: WidgetRGBColor
    let textColor: Color
    let reduceMotion: Bool

    private static let transitionDuration: TimeInterval = 0.84
    private static let referenceOrigin = Date(timeIntervalSinceReferenceDate: 788_918_400)

    @Environment(\.layoutDirection) private var layoutDirection
    @State private var activeTransition: ActiveTransition?
    @State private var completionTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .leading) {
            if let transition = activeTransition {
                transitionCanvas(transition)
            } else if isAnonymized {
                // True anonymization: never insert the location string into the view hierarchy.
                AnimatedDustRedactionView(
                    particleCount: particleCount,
                    cadence: cadence,
                    speedMultiplier: DustParticleField.calmSpeedMultiplier,
                    particleTint: particleTint
                )
                .frame(width: dustWidth, height: rowHeight, alignment: .leading)
            } else {
                revealedTitleText
            }
        }
        .frame(height: rowHeight, alignment: .leading)
        .onChange(of: isAnonymized) { wasAnonymized, nowAnonymized in
            completionTask?.cancel()
            completionTask = nil

            guard wasAnonymized != nowAnonymized, !reduceMotion else {
                activeTransition = nil
                return
            }

            let now = Date()
            let mode: TransitionMode = nowAnonymized ? .disintegrating : .reassembling
            // For reassembly, anchor dust at `now` (seamless departure from live dust).
            // For disintegration, anchor dust at `now + duration` (seamless arrival into live dust).
            let anchorDate = mode == .reassembling
                ? now
                : now.addingTimeInterval(Self.transitionDuration)
            let anchorTime = anchorDate.timeIntervalSince(Self.referenceOrigin)

            let layout = LocationGlyphLayout.sample(
                text: locationName,
                fontSize: 15.0,
                weight: .semibold,
                maxWidth: dustWidth,
                rowHeight: rowHeight,
                targetCount: particleCount
            )
            let mapping = Self.spatialMapping(
                particleCount: particleCount,
                at: anchorTime,
                in: CGSize(width: dustWidth, height: rowHeight),
                layout: layout
            )

            activeTransition = ActiveTransition(
                mode: mode,
                startDate: now,
                dustAnchorTime: anchorTime,
                layout: layout,
                particleToTarget: mapping
            )

            let durationMs = Int((Self.transitionDuration + 0.04) * 1000)
            completionTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(durationMs))
                guard !Task.isCancelled else { return }
                // Immediately purge glyph layout on completion so anonymized state holds zero text.
                activeTransition = nil
            }
        }
        .onDisappear {
            completionTask?.cancel()
            completionTask = nil
            activeTransition = nil
        }
    }

    private var revealedTitleText: some View {
        Text(locationName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private static func spatialMapping(
        particleCount: Int,
        at anchorTime: TimeInterval,
        in boxSize: CGSize,
        layout: LocationGlyphLayout
    ) -> [Int] {
        let field = DustParticleField.cached(particleCount: particleCount)
        let samples = field.samples(
            at: anchorTime,
            in: boxSize,
            speedMultiplier: DustParticleField.calmSpeedMultiplier
        )
        let orderedParticleIndices = samples.indices.sorted { lhs, rhs in
            if layout.direction == .rightToLeft {
                return samples[lhs].x > samples[rhs].x
            }
            return samples[lhs].x < samples[rhs].x
        }
        var mapping = [Int](repeating: 0, count: field.particles.count)
        let targetCount = max(1, layout.targets.count)
        for (rank, particleIdx) in orderedParticleIndices.enumerated() {
            mapping[particleIdx] = min(targetCount - 1, rank)
        }
        return mapping
    }

    private func transitionCanvas(_ transition: ActiveTransition) -> some View {
        let field = DustParticleField.cached(particleCount: particleCount)
        let boxSize = CGSize(width: dustWidth, height: rowHeight)
        let isRTLText = transition.layout.direction == .rightToLeft
        // Counteract SwiftUI's automatic RTL mirroring so RTL text ALWAYS sweeps physically right-to-left
        // and LTR text ALWAYS sweeps physically left-to-right regardless of the macOS system locale.
        let useTrailingStart = isRTLText != (layoutDirection == .rightToLeft)

        return TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(transition.startDate))
            let rawProgress = min(1.0, elapsed / Self.transitionDuration)
            let revealProgress = transition.mode == .reassembling ? rawProgress : (1.0 - rawProgress)

            let front = min(1.18, max(-0.18, revealProgress * 1.24 - 0.12))
            let feather = 0.18
            let solidStop = min(1.0, max(0.0, front - feather))
            let fadeStop = min(1.0, max(solidStop + 0.001, front + feather * 0.5))

            ZStack(alignment: .leading) {
                revealedTitleText
                    .frame(width: transition.layout.textWidth, alignment: .leading)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0.0),
                                .init(color: .white, location: solidStop),
                                .init(color: .clear, location: fadeStop),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: useTrailingStart ? .trailing : .leading,
                            endPoint: useTrailingStart ? .leading : .trailing
                        )
                    }

                Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { canvasContext, size in
                    guard size.width > 0, size.height > 0 else { return }
                    let baseR = particleTint.red
                    let baseG = particleTint.green
                    let baseB = particleTint.blue
                    let targets = transition.layout.targets
                    guard !targets.isEmpty else { return }

                    for (idx, particle) in field.particles.enumerated() {
                        let anchorSample = field.sample(
                            particle,
                            at: transition.dustAnchorTime,
                            in: boxSize,
                            speedMultiplier: DustParticleField.calmSpeedMultiplier
                        )
                        let targetIndex = idx < transition.particleToTarget.count
                            ? transition.particleToTarget[idx]
                            : (idx % targets.count)
                        let target = targets[min(targets.count - 1, targetIndex)]

                        let step: (x: Double, y: Double, opacity: Double, diameter: Double)
                        switch transition.mode {
                        case .reassembling:
                            step = LocationGlyphLayout.reassembleStep(
                                from: anchorSample,
                                to: target,
                                progress: rawProgress,
                                particleIndex: particle.index
                            )
                        case .disintegrating:
                            step = LocationGlyphLayout.disintegrateStep(
                                from: target,
                                to: anchorSample,
                                progress: rawProgress,
                                particleIndex: particle.index
                            )
                        }
                        guard step.opacity > 0.01 else { continue }

                        let shade = anchorSample.white
                        let r = min(1.0, baseR * shade)
                        let g = min(1.0, baseG * shade)
                        let b = min(1.0, baseB * shade)

                        if step.diameter >= 1.80 && step.opacity >= 0.42 {
                            let haloDiameter = step.diameter * 1.30
                            let haloHalf = haloDiameter * 0.5
                            let haloRect = CGRect(
                                x: step.x - haloHalf,
                                y: step.y - haloHalf,
                                width: haloDiameter,
                                height: haloDiameter
                            )
                            canvasContext.fill(
                                Path(ellipseIn: haloRect),
                                with: .color(Color(red: r, green: g, blue: b, opacity: step.opacity * 0.11))
                            )
                        }

                        let half = step.diameter * 0.5
                        let rect = CGRect(
                            x: step.x - half,
                            y: step.y - half,
                            width: step.diameter,
                            height: step.diameter
                        )
                        canvasContext.fill(
                            Path(ellipseIn: rect),
                            with: .color(Color(red: r, green: g, blue: b, opacity: step.opacity))
                        )
                    }
                }
                .frame(width: dustWidth, height: rowHeight, alignment: .leading)
                .allowsHitTesting(false)
            }
        }
    }
}
