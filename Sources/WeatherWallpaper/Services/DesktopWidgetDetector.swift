import AppKit
import CoreGraphics
import Foundation

/// Immutable snapshot of a CoreGraphics window entry used for pure, testable widget detection.
struct DesktopWindowRecord: Equatable, Sendable {
    let ownerBundleIdentifier: String?
    let layer: Int
    let alpha: Double
    let bounds: CGRect // Quartz global coordinates (top-left origin, logical points)
}

/// Logical Quartz metrics for one connected display.
struct DesktopDisplayMetrics: Equatable, Sendable {
    let name: String
    let quartzFrame: CGRect
    let isPrimary: Bool
}

struct DesktopWidgetDetectionResult: Equatable, Sendable {
    let areas: [WidgetRainArea]
    let sourceDisplayName: String
    let usedFallbackDisplay: Bool
}

struct DesktopWidgetMergeResult: Equatable, Sendable {
    let areas: [WidgetRainArea]
    let addedCount: Int
    let skippedDuplicateCount: Int
    let truncatedCount: Int
}

/// Detects native macOS desktop widgets (`com.apple.notificationcenterui`) using public CoreGraphics
/// window metadata without requiring Screen Recording permission or capturing pixels.
enum DesktopWidgetDetector {
    static let notificationCenterBundleID = "com.apple.notificationcenterui"
    /// Standard macOS Sonoma+ NotificationCenter desktop widget windows include an 8 pt hover/shadow
    /// margin around the visible widget card (180→164, 360→344, 720→704 pt).
    static let standardCardInsetPoints: CGFloat = 8
    static let defaultCornerRadiusPoints: Float = 24
    static let minimumWindowDimension: CGFloat = 60
    static let maximumScreenCoverageRatio: CGFloat = 0.92
    static let minimumOnScreenOverlapRatio: CGFloat = 0.50
    static let duplicateOverlapThreshold: CGFloat = 0.50

    /// Queries the live window server on the main actor and returns detected desktop widgets.
    @MainActor
    static func detectLiveWidgets() -> DesktopWidgetDetectionResult {
        let displays = currentDisplays()
        let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []

        var bundleCache: [pid_t: String?] = [:]
        let records: [DesktopWindowRecord] = rawList.compactMap { entry in
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                return nil
            }
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let bundleID: String?
            if let cached = bundleCache[pid] {
                bundleID = cached
            } else {
                let resolved = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier : nil
                bundleCache[pid] = resolved
                bundleID = resolved
            }
            return DesktopWindowRecord(
                ownerBundleIdentifier: bundleID,
                layer: layer,
                alpha: alpha,
                bounds: bounds
            )
        }

        return detect(
            windows: records,
            displays: displays,
            desktopWindowLevel: Int(CGWindowLevelForKey(.desktopWindow))
        )
    }

    /// Returns PIDs of processes that currently own visible desktop-level windows (`layer < 0`),
    /// so hiding regular apps for the overlay keeps third-party desktop widgets visible.
    @MainActor
    static func desktopLevelOwnerPIDs() -> Set<pid_t> {
        let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        var pids: Set<pid_t> = []
        for entry in rawList {
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  layer >= desktopLevel, layer < 0,
                  let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                  alpha > 0.01,
                  let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid > 0 else {
                continue
            }
            pids.insert(pid)
        }
        return pids
    }

    /// Converts current `NSScreen.screens` into Quartz global top-left-origin display descriptors.
    @MainActor
    static func currentDisplays() -> [DesktopDisplayMetrics] {
        let screens = NSScreen.screens
        guard let primary = screens.first else {
            return [
                DesktopDisplayMetrics(
                    name: "Primary display",
                    quartzFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                    isPrimary: true
                )
            ]
        }
        let primaryHeight = primary.frame.height
        return screens.enumerated().map { index, screen in
            // AppKit screen coordinates use bottom-left origin on the primary screen;
            // Quartz global display coordinates use top-left origin on the primary screen.
            let quartzOriginY = primaryHeight - screen.frame.maxY
            let quartzFrame = CGRect(
                x: screen.frame.minX,
                y: quartzOriginY,
                width: screen.frame.width,
                height: screen.frame.height
            )
            return DesktopDisplayMetrics(
                name: screen.localizedName,
                quartzFrame: quartzFrame,
                isPrimary: index == 0
            )
        }
    }

    /// Pure detection pipeline suitable for both live execution and unit tests.
    static func detect(
        windows: [DesktopWindowRecord],
        displays: [DesktopDisplayMetrics],
        desktopWindowLevel: Int = Int(CGWindowLevelForKey(.desktopWindow))
    ) -> DesktopWidgetDetectionResult {
        guard !displays.isEmpty else {
            return DesktopWidgetDetectionResult(
                areas: [],
                sourceDisplayName: "Primary display",
                usedFallbackDisplay: false
            )
        }

        let orderedDisplays = displays.sorted { lhs, rhs in
            if lhs.isPrimary != rhs.isPrimary { return lhs.isPrimary }
            return false
        }

        let primaryDisplay = orderedDisplays[0]
        let primaryAreas = detect(
            windows: windows,
            on: primaryDisplay,
            desktopWindowLevel: desktopWindowLevel
        )
        if !primaryAreas.isEmpty {
            return DesktopWidgetDetectionResult(
                areas: primaryAreas,
                sourceDisplayName: primaryDisplay.name,
                usedFallbackDisplay: false
            )
        }

        for display in orderedDisplays.dropFirst() {
            let areas = detect(
                windows: windows,
                on: display,
                desktopWindowLevel: desktopWindowLevel
            )
            if !areas.isEmpty {
                return DesktopWidgetDetectionResult(
                    areas: areas,
                    sourceDisplayName: display.name,
                    usedFallbackDisplay: true
                )
            }
        }

        return DesktopWidgetDetectionResult(
            areas: [],
            sourceDisplayName: primaryDisplay.name,
            usedFallbackDisplay: false
        )
    }

    private static func detect(
        windows: [DesktopWindowRecord],
        on display: DesktopDisplayMetrics,
        desktopWindowLevel: Int
    ) -> [WidgetRainArea] {
        let displayRect = display.quartzFrame
        guard displayRect.width > 1, displayRect.height > 1 else { return [] }

        var candidateRects: [CGRect] = []
        for window in windows {
            guard window.ownerBundleIdentifier == notificationCenterBundleID else { continue }
            guard window.alpha > 0.01 else { continue }
            guard window.layer > desktopWindowLevel && window.layer < 0 else { continue }

            let bounds = window.bounds.standardized
            guard bounds.width.isFinite, bounds.height.isFinite,
                  bounds.minX.isFinite, bounds.minY.isFinite else { continue }
            guard bounds.width >= minimumWindowDimension,
                  bounds.height >= minimumWindowDimension else { continue }
            guard bounds.width < displayRect.width * maximumScreenCoverageRatio,
                  bounds.height < displayRect.height * maximumScreenCoverageRatio else { continue }

            let visiblePart = bounds.intersection(displayRect)
            guard !visiblePart.isNull, !visiblePart.isEmpty else { continue }
            let windowArea = bounds.width * bounds.height
            let visibleArea = visiblePart.width * visiblePart.height
            guard windowArea > 0, (visibleArea / windowArea) >= minimumOnScreenOverlapRatio else { continue }

            // Inset NotificationCenter widget windows by the standard 8 pt shadow/hover padding so
            // raindrops splash cleanly on the visible rounded widget card edge.
            let cardRect: CGRect
            if bounds.width > standardCardInsetPoints * 4 && bounds.height > standardCardInsetPoints * 4 {
                cardRect = bounds.insetBy(dx: standardCardInsetPoints, dy: standardCardInsetPoints)
            } else {
                cardRect = bounds
            }

            let clamped = cardRect.intersection(displayRect)
            guard !clamped.isNull, clamped.width >= 20, clamped.height >= 20 else { continue }

            let localRect = CGRect(
                x: clamped.minX - displayRect.minX,
                y: clamped.minY - displayRect.minY,
                width: clamped.width,
                height: clamped.height
            )
            candidateRects.append(localRect)
        }

        // Deduplicate near-identical rects before sorting and normalizing.
        var uniqueRects: [CGRect] = []
        for rect in candidateRects {
            if uniqueRects.contains(where: { intersectionOverUnion($0, rect) >= duplicateOverlapThreshold }) {
                continue
            }
            uniqueRects.append(rect)
        }

        // Sort neatly in reading order: top-to-bottom rows (grouped within 40 pt vertical tolerance),
        // then left-to-right within each row.
        uniqueRects.sort { lhs, rhs in
            if abs(lhs.minY - rhs.minY) > 40 {
                return lhs.minY < rhs.minY
            }
            if abs(lhs.minX - rhs.minX) > 1 {
                return lhs.minX < rhs.minX
            }
            return lhs.minY < rhs.minY
        }

        return uniqueRects.prefix(WidgetRainArea.maximumCount).map { rect in
            let maxRadius = Float(min(rect.width, rect.height) * 0.5)
            return WidgetRainArea(
                enabled: true,
                x: Float(rect.minX / displayRect.width),
                y: Float(rect.minY / displayRect.height),
                width: Float(rect.width / displayRect.width),
                height: Float(rect.height / displayRect.height),
                cornerRadius: min(defaultCornerRadiusPoints, maxRadius)
            ).sanitized
        }
    }

    /// Appends detected areas that do not substantially overlap any existing area.
    static func merging(
        detected: [WidgetRainArea],
        into existing: [WidgetRainArea],
        overlapThreshold: CGFloat = duplicateOverlapThreshold
    ) -> DesktopWidgetMergeResult {
        var combined = Array(existing.prefix(WidgetRainArea.maximumCount)).map(\.sanitized)
        var added = 0
        var skipped = 0
        var truncated = 0

        for candidate in detected.map(\.sanitized) {
            let candidateRect = normalizedRect(for: candidate)
            let overlapsExisting = combined.contains { current in
                intersectionOverUnion(normalizedRect(for: current), candidateRect) >= overlapThreshold
            }
            if overlapsExisting {
                skipped += 1
                continue
            }
            if combined.count >= WidgetRainArea.maximumCount {
                truncated += 1
                continue
            }
            combined.append(candidate)
            added += 1
        }

        return DesktopWidgetMergeResult(
            areas: combined,
            addedCount: added,
            skippedDuplicateCount: skipped,
            truncatedCount: truncated
        )
    }

    static func normalizedRect(for area: WidgetRainArea) -> CGRect {
        let s = area.sanitized
        return CGRect(x: CGFloat(s.x), y: CGFloat(s.y), width: CGFloat(s.width), height: CGFloat(s.height))
    }

    static func intersectionOverUnion(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
        guard unionArea > 0 else { return 0 }
        return interArea / unionArea
    }
}
