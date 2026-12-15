import AppKit
import CoreGraphics
import Foundation

/// Result of magnetically snapping a dragged desktop widget frame against screen edges,
/// native macOS desktop widgets, and the 180 pt desktop widget grid.
struct WidgetSnapResult: Equatable, Sendable {
    let origin: CGPoint
    let didSnapX: Bool
    let didSnapY: Bool

    var didSnap: Bool { didSnapX || didSnapY }

    func rect(for size: CGSize) -> CGRect {
        CGRect(origin: origin, size: size)
    }
}

/// Pure, deterministic magnetic snapping engine modeled after macOS Sonoma+ desktop widgets.
/// Operates in AppKit global screen coordinates (bottom-left origin on the primary screen).
enum DesktopWidgetSnapping {
    /// Standard macOS Sonoma+ desktop widget edge margin and inter-widget gutter (164 + 16 = 180 pt cell).
    static let edgeMargin: CGFloat = 16
    static let widgetGutter: CGFloat = 16
    static let gridPitch: CGFloat = 180
    static let defaultSnapThreshold: CGFloat = 14

    /// Computes a clamped and magnetically snapped widget origin for `proposedOrigin` within `screenVisibleFrame`.
    static func snap(
        proposedOrigin: CGPoint,
        widgetSize: CGSize,
        screenVisibleFrame: CGRect,
        neighborFrames: [CGRect] = [],
        snapEnabled: Bool = true,
        threshold: CGFloat = defaultSnapThreshold
    ) -> WidgetSnapResult {
        let clamped = clamp(proposedOrigin, size: widgetSize, within: screenVisibleFrame)
        guard snapEnabled, threshold > 0 else {
            return WidgetSnapResult(origin: clamped, didSnapX: false, didSnapY: false)
        }

        let minX = screenVisibleFrame.minX
        let maxX = max(minX, screenVisibleFrame.maxX - widgetSize.width)
        let minY = screenVisibleFrame.minY
        let maxY = max(minY, screenVisibleFrame.maxY - widgetSize.height)

        var xCandidates: [(value: CGFloat, priority: Int)] = []
        var yCandidates: [(value: CGFloat, priority: Int)] = []

        // Priority 0: Align directly with or sit 16 pt beside neighboring macOS desktop widgets.
        for neighbor in neighborFrames {
            guard neighbor.intersects(screenVisibleFrame) else { continue }
            xCandidates.append((neighbor.minX, 0))
            xCandidates.append((neighbor.maxX - widgetSize.width, 0))
            xCandidates.append((neighbor.maxX + widgetGutter, 0))
            xCandidates.append((neighbor.minX - widgetGutter - widgetSize.width, 0))

            yCandidates.append((neighbor.maxY - widgetSize.height, 0))
            yCandidates.append((neighbor.minY, 0))
            yCandidates.append((neighbor.minY - widgetGutter - widgetSize.height, 0))
            yCandidates.append((neighbor.maxY + widgetGutter, 0))
        }

        // Priority 1: Screen visibleFrame margins (16 pt inset) and exact centers.
        let leftEdge = minX + edgeMargin
        let rightEdge = maxX - edgeMargin
        let topEdge = maxY - edgeMargin
        let bottomEdge = minY + edgeMargin
        let centerX = screenVisibleFrame.midX - widgetSize.width * 0.5
        let centerY = screenVisibleFrame.midY - widgetSize.height * 0.5

        xCandidates.append((leftEdge, 1))
        xCandidates.append((rightEdge, 1))
        xCandidates.append((centerX, 1))

        yCandidates.append((topEdge, 1))
        yCandidates.append((bottomEdge, 1))
        yCandidates.append((centerY, 1))

        // Priority 2: Standard 180 pt desktop widget cell columns/rows anchored from both left and right edges.
        let usableWidth = max(0, screenVisibleFrame.width - edgeMargin * 2)
        let usableHeight = max(0, screenVisibleFrame.height - edgeMargin * 2)
        let maxCols = min(20, max(1, Int(floor(usableWidth / gridPitch))))
        let maxRows = min(12, max(1, Int(floor(usableHeight / gridPitch))))

        for col in 0...maxCols {
            let fromLeft = leftEdge + CGFloat(col) * gridPitch
            if fromLeft >= minX && fromLeft <= maxX {
                xCandidates.append((fromLeft, 2))
            }
            let fromRight = rightEdge - CGFloat(col) * gridPitch
            if fromRight >= minX && fromRight <= maxX {
                xCandidates.append((fromRight, 2))
            }
        }
        for row in 0...maxRows {
            let fromTop = topEdge - CGFloat(row) * gridPitch
            if fromTop >= minY && fromTop <= maxY {
                yCandidates.append((fromTop, 2))
            }
        }

        let snappedX = bestSnap(for: clamped.x, candidates: xCandidates, minBound: minX, maxBound: maxX, threshold: threshold)
        let snappedY = bestSnap(for: clamped.y, candidates: yCandidates, minBound: minY, maxBound: maxY, threshold: threshold)

        let finalOrigin = CGPoint(
            x: (snappedX?.rounded() ?? clamped.x.rounded()),
            y: (snappedY?.rounded() ?? clamped.y.rounded())
        )
        return WidgetSnapResult(
            origin: finalOrigin,
            didSnapX: snappedX != nil,
            didSnapY: snappedY != nil
        )
    }

    static func clamp(_ origin: CGPoint, size: CGSize, within frame: CGRect) -> CGPoint {
        let maxX = max(frame.minX, frame.maxX - size.width)
        let maxY = max(frame.minY, frame.maxY - size.height)
        let x = min(max(origin.x, frame.minX), maxX)
        let y = min(max(origin.y, frame.minY), maxY)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Queries currently visible native macOS desktop widgets (`com.apple.notificationcenterui`)
    /// and converts their Quartz rects into AppKit screen coordinates for magnetic snapping.
    @MainActor
    static func liveNeighborWidgetAppKitFrames() -> [CGRect] {
        guard let primary = NSScreen.screens.first else { return [] }
        let primaryHeight = primary.frame.height
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []

        var bundleCache: [pid_t: String?] = [:]
        var frames: [CGRect] = []

        for entry in rawList {
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  layer > desktopLevel && layer < 0,
                  let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                  alpha > 0.01,
                  let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid > 0,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let bundleID: String?
            if let cached = bundleCache[pid] {
                bundleID = cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                bundleCache[pid] = resolved
                bundleID = resolved
            }
            guard bundleID == DesktopWidgetDetector.notificationCenterBundleID else { continue }

            let std = quartzBounds.standardized
            guard std.width >= DesktopWidgetDetector.minimumWindowDimension,
                  std.height >= DesktopWidgetDetector.minimumWindowDimension else { continue }

            // Strip NotificationCenter's standard 8 pt hover/shadow margin to get the visible widget card rect.
            let cardQuartz = std.width > 32 && std.height > 32
                ? std.insetBy(dx: DesktopWidgetDetector.standardCardInsetPoints, dy: DesktopWidgetDetector.standardCardInsetPoints)
                : std
            let appKitY = primaryHeight - cardQuartz.maxY
            frames.append(CGRect(x: cardQuartz.minX, y: appKitY, width: cardQuartz.width, height: cardQuartz.height))
        }
        return frames
    }

    /// Converts an AppKit screen-space widget card frame into a normalized `WidgetRainArea`
    /// on the matching screen (matching `DesktopController`'s top-left normalized GPU coordinates).
    static func widgetRainArea(
        forAppKitFrame cardFrame: CGRect,
        screenFrame: CGRect,
        cornerRadius: CGFloat
    ) -> WidgetRainArea? {
        guard screenFrame.width > 1, screenFrame.height > 1 else { return nil }
        let clamped = cardFrame.intersection(screenFrame)
        guard !clamped.isNull, clamped.width >= 20, clamped.height >= 20 else { return nil }
        let normX = (clamped.minX - screenFrame.minX) / screenFrame.width
        // GPU shader coordinates use top-left origin (`y = 0` at top of display).
        let normY = (screenFrame.maxY - clamped.maxY) / screenFrame.height
        let normW = clamped.width / screenFrame.width
        let normH = clamped.height / screenFrame.height
        return WidgetRainArea(
            enabled: true,
            x: Float(normX),
            y: Float(normY),
            width: Float(normW),
            height: Float(normH),
            cornerRadius: Float(cornerRadius)
        ).sanitized
    }

    private static func bestSnap(
        for value: CGFloat,
        candidates: [(value: CGFloat, priority: Int)],
        minBound: CGFloat,
        maxBound: CGFloat,
        threshold: CGFloat
    ) -> CGFloat? {
        var bestValue: CGFloat?
        var bestScore: CGFloat = .infinity
        var bestPriority = Int.max

        for candidate in candidates {
            guard candidate.value >= minBound - 0.5 && candidate.value <= maxBound + 0.5 else { continue }
            let distance = abs(candidate.value - value)
            guard distance <= threshold else { continue }
            // Prefer closer targets, breaking close ties in favor of higher priority (neighbor > edge > grid).
            let weightedScore = distance + CGFloat(candidate.priority) * 2.5
            if weightedScore < bestScore || (abs(weightedScore - bestScore) < 0.01 && candidate.priority < bestPriority) {
                bestScore = weightedScore
                bestPriority = candidate.priority
                bestValue = min(max(candidate.value, minBound), maxBound)
            }
        }
        return bestValue
    }
}
