import CoreGraphics
import Foundation

/// Standard macOS Sonoma+ desktop widget card sizes in logical screen points.
enum WidgetPresetSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large
    case extraLarge

    var id: Self { self }

    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .extraLarge: "Extra Large"
        }
    }

    /// Logical card dimensions in macOS points (inside the 180/360/720 pt desktop grid cells).
    var logicalSize: CGSize {
        switch self {
        case .small: CGSize(width: 164, height: 164)
        case .medium: CGSize(width: 344, height: 164)
        case .large: CGSize(width: 344, height: 344)
        case .extraLarge: CGSize(width: 704, height: 344)
        }
    }

    var dimensionLabel: String {
        "\(Int(logicalSize.width)) × \(Int(logicalSize.height))"
    }

    var systemImage: String {
        switch self {
        case .small: "square"
        case .medium: "rectangle"
        case .large: "square.grid.2x2"
        case .extraLarge: "rectangle.grid.2x2"
        }
    }
}

/// Interactive drag handles for manipulating a widget rain area.
enum WidgetDragHandle: Equatable, Hashable, CaseIterable, Sendable {
    case move
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
    case cornerRadius

    static let resizeHandles: [WidgetDragHandle] = [
        .topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left
    ]

    var adjustsLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var adjustsRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    var adjustsTop: Bool { self == .topLeft || self == .top || self == .topRight }
    var adjustsBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
}

/// A live magnetic alignment guide line shown while moving or resizing an area.
struct WidgetAlignmentGuide: Equatable, Sendable {
    enum Orientation: Equatable, Sendable {
        case vertical
        case horizontal
    }

    let orientation: Orientation
    /// X coordinate (for `.vertical`) or Y coordinate (for `.horizontal`) in logical display points.
    let position: CGFloat
    /// Span start and end along the orthogonal axis in logical display points.
    let start: CGFloat
    let end: CGFloat
}

/// Logical display geometry used for converting, clamping, placing, and snapping widget areas.
struct WidgetCanvasMetrics: Equatable, Sendable {
    let logicalSize: CGSize
    let menuBarHeight: CGFloat
    let bottomInset: CGFloat
    let edgeMargin: CGFloat
    let widgetGutter: CGFloat

    init(
        logicalSize: CGSize,
        menuBarHeight: CGFloat = 25,
        bottomInset: CGFloat = 0,
        edgeMargin: CGFloat = 16,
        widgetGutter: CGFloat = 16
    ) {
        self.logicalSize = CGSize(
            width: max(1, logicalSize.width.isFinite ? logicalSize.width : 1920),
            height: max(1, logicalSize.height.isFinite ? logicalSize.height : 1080)
        )
        self.menuBarHeight = max(0, menuBarHeight.isFinite ? menuBarHeight : 25)
        self.bottomInset = max(0, bottomInset.isFinite ? bottomInset : 0)
        self.edgeMargin = max(0, edgeMargin)
        self.widgetGutter = max(0, widgetGutter)
    }

    var minimumLogicalWidth: CGFloat { logicalSize.width * 0.02 }
    var minimumLogicalHeight: CGFloat { logicalSize.height * 0.02 }
    var topContentMargin: CGFloat { menuBarHeight + edgeMargin }
    var bottomContentMargin: CGFloat { max(edgeMargin, bottomInset + edgeMargin) }
}

struct WidgetGeometryEditResult: Equatable, Sendable {
    let area: WidgetRainArea
    let guides: [WidgetAlignmentGuide]
}

/// Pure, deterministic geometry engine shared by the full-screen desktop overlay and Settings mini-map.
enum WidgetAreaEditorGeometry {
    static let standardSnapDimensions: [CGFloat] = [164, 344, 704]
    static let minimumCreateDragDistance: CGFloat = 16
    static let defaultSnapThreshold: CGFloat = 8

    // MARK: - Coordinate Conversion

    static func logicalRect(for area: WidgetRainArea, in metrics: WidgetCanvasMetrics) -> CGRect {
        let s = area.sanitized
        return CGRect(
            x: CGFloat(s.x) * metrics.logicalSize.width,
            y: CGFloat(s.y) * metrics.logicalSize.height,
            width: CGFloat(s.width) * metrics.logicalSize.width,
            height: CGFloat(s.height) * metrics.logicalSize.height
        )
    }

    static func area(
        fromLogicalRect rect: CGRect,
        preserving template: WidgetRainArea,
        in metrics: WidgetCanvasMetrics
    ) -> WidgetRainArea {
        let clamped = clampRect(rect, in: metrics)
        var next = template
        next.x = Float(clamped.minX / metrics.logicalSize.width)
        next.y = Float(clamped.minY / metrics.logicalSize.height)
        next.width = Float(clamped.width / metrics.logicalSize.width)
        next.height = Float(clamped.height / metrics.logicalSize.height)
        return next.sanitized
    }

    static func clampRect(_ rect: CGRect, in metrics: WidgetCanvasMetrics) -> CGRect {
        let std = rect.standardized
        let minW = metrics.minimumLogicalWidth
        let minH = metrics.minimumLogicalHeight
        let maxW = metrics.logicalSize.width
        let maxH = metrics.logicalSize.height
        let width = min(maxW, max(minW, std.width.isFinite ? std.width : minW))
        let height = min(maxH, max(minH, std.height.isFinite ? std.height : minH))
        let x = min(maxW - width, max(0, std.minX.isFinite ? std.minX : 0))
        let y = min(maxH - height, max(0, std.minY.isFinite ? std.minY : 0))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func effectiveMaxCornerRadius(forLogicalRect rect: CGRect) -> CGFloat {
        min(100, max(0, min(rect.width, rect.height) * 0.5))
    }

    /// Position of the inner corner-radius handle in logical display points.
    static func cornerRadiusHandlePoint(for area: WidgetRainArea, in metrics: WidgetCanvasMetrics) -> CGPoint {
        let rect = logicalRect(for: area, in: metrics)
        let maxR = effectiveMaxCornerRadius(forLogicalRect: rect)
        let currentR = min(maxR, CGFloat(area.sanitized.cornerRadius))
        let offset = min(max(16, currentR), max(16, min(rect.width, rect.height) * 0.42))
        return CGPoint(x: rect.minX + offset, y: rect.minY + offset)
    }

    // MARK: - Move

    static func move(
        initialArea: WidgetRainArea,
        delta: CGSize,
        otherAreas: [WidgetRainArea],
        in metrics: WidgetCanvasMetrics,
        snapEnabled: Bool,
        snapThreshold: CGFloat = defaultSnapThreshold
    ) -> WidgetGeometryEditResult {
        let baseRect = logicalRect(for: initialArea, in: metrics)
        var moved = CGRect(
            x: baseRect.minX + delta.width,
            y: baseRect.minY + delta.height,
            width: baseRect.width,
            height: baseRect.height
        )
        moved.origin.x = min(metrics.logicalSize.width - moved.width, max(0, moved.origin.x))
        moved.origin.y = min(metrics.logicalSize.height - moved.height, max(0, moved.origin.y))

        guard snapEnabled else {
            return WidgetGeometryEditResult(
                area: area(fromLogicalRect: moved, preserving: initialArea, in: metrics),
                guides: []
            )
        }

        let otherRects = otherAreas.map { logicalRect(for: $0, in: metrics) }
        var guides: [WidgetAlignmentGuide] = []

        if let snapX = bestHorizontalMoveSnap(for: moved, others: otherRects, metrics: metrics, threshold: snapThreshold) {
            moved.origin.x = min(metrics.logicalSize.width - moved.width, max(0, moved.origin.x + snapX.offset))
            guides.append(snapX.guide)
        }
        if let snapY = bestVerticalMoveSnap(for: moved, others: otherRects, metrics: metrics, threshold: snapThreshold) {
            moved.origin.y = min(metrics.logicalSize.height - moved.height, max(0, moved.origin.y + snapY.offset))
            guides.append(snapY.guide)
        }

        return WidgetGeometryEditResult(
            area: area(fromLogicalRect: moved, preserving: initialArea, in: metrics),
            guides: guides
        )
    }

    // MARK: - Resize

    static func resize(
        initialArea: WidgetRainArea,
        handle: WidgetDragHandle,
        delta: CGSize,
        otherAreas: [WidgetRainArea],
        in metrics: WidgetCanvasMetrics,
        snapEnabled: Bool,
        snapThreshold: CGFloat = defaultSnapThreshold
    ) -> WidgetGeometryEditResult {
        guard WidgetDragHandle.resizeHandles.contains(handle) else {
            return move(
                initialArea: initialArea,
                delta: delta,
                otherAreas: otherAreas,
                in: metrics,
                snapEnabled: snapEnabled,
                snapThreshold: snapThreshold
            )
        }

        let start = logicalRect(for: initialArea, in: metrics)
        let minW = metrics.minimumLogicalWidth
        let minH = metrics.minimumLogicalHeight
        let maxW = metrics.logicalSize.width
        let maxH = metrics.logicalSize.height

        var left = start.minX
        var right = start.maxX
        var top = start.minY
        var bottom = start.maxY

        if handle.adjustsLeft {
            left = min(right - minW, max(0, start.minX + delta.width))
        }
        if handle.adjustsRight {
            right = max(left + minW, min(maxW, start.maxX + delta.width))
        }
        if handle.adjustsTop {
            top = min(bottom - minH, max(0, start.minY + delta.height))
        }
        if handle.adjustsBottom {
            bottom = max(top + minH, min(maxH, start.maxY + delta.height))
        }

        var guides: [WidgetAlignmentGuide] = []
        if snapEnabled {
            let otherRects = otherAreas.map { logicalRect(for: $0, in: metrics) }
            let currentRect = CGRect(x: left, y: top, width: right - left, height: bottom - top)

            if handle.adjustsLeft {
                if let snapped = bestVerticalEdgeSnap(
                    edge: left,
                    anchoredOpposite: right,
                    isLeadingEdge: true,
                    spanStart: top,
                    spanEnd: bottom,
                    others: otherRects,
                    metrics: metrics,
                    threshold: snapThreshold
                ) {
                    let candidate = min(right - minW, max(0, snapped.value))
                    if abs(candidate - snapped.value) < 0.5 {
                        left = candidate
                        if let guide = snapped.guide { guides.append(guide) }
                    }
                }
            } else if handle.adjustsRight {
                if let snapped = bestVerticalEdgeSnap(
                    edge: right,
                    anchoredOpposite: left,
                    isLeadingEdge: false,
                    spanStart: top,
                    spanEnd: bottom,
                    others: otherRects,
                    metrics: metrics,
                    threshold: snapThreshold
                ) {
                    let candidate = max(left + minW, min(maxW, snapped.value))
                    if abs(candidate - snapped.value) < 0.5 {
                        right = candidate
                        if let guide = snapped.guide { guides.append(guide) }
                    }
                }
            }

            if handle.adjustsTop {
                if let snapped = bestHorizontalEdgeSnap(
                    edge: top,
                    anchoredOpposite: bottom,
                    isLeadingEdge: true,
                    spanStart: currentRect.minX,
                    spanEnd: currentRect.maxX,
                    others: otherRects,
                    metrics: metrics,
                    threshold: snapThreshold
                ) {
                    let candidate = min(bottom - minH, max(0, snapped.value))
                    if abs(candidate - snapped.value) < 0.5 {
                        top = candidate
                        if let guide = snapped.guide { guides.append(guide) }
                    }
                }
            } else if handle.adjustsBottom {
                if let snapped = bestHorizontalEdgeSnap(
                    edge: bottom,
                    anchoredOpposite: top,
                    isLeadingEdge: false,
                    spanStart: currentRect.minX,
                    spanEnd: currentRect.maxX,
                    others: otherRects,
                    metrics: metrics,
                    threshold: snapThreshold
                ) {
                    let candidate = max(top + minH, min(maxH, snapped.value))
                    if abs(candidate - snapped.value) < 0.5 {
                        bottom = candidate
                        if let guide = snapped.guide { guides.append(guide) }
                    }
                }
            }
        }

        let resized = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        return WidgetGeometryEditResult(
            area: area(fromLogicalRect: resized, preserving: initialArea, in: metrics),
            guides: guides
        )
    }

    // MARK: - Corner Radius Drag

    static func adjustCornerRadius(
        initialArea: WidgetRainArea,
        delta: CGSize,
        in metrics: WidgetCanvasMetrics
    ) -> WidgetRainArea {
        let rect = logicalRect(for: initialArea, in: metrics)
        let maxR = effectiveMaxCornerRadius(forLogicalRect: rect)
        let projectedDelta = (delta.width + delta.height) * 0.5
        let nextRadius = min(maxR, max(0, CGFloat(initialArea.sanitized.cornerRadius) + projectedDelta))
        var next = initialArea.sanitized
        next.cornerRadius = Float(nextRadius.rounded())
        return next.sanitized
    }

    // MARK: - Rubber-Band Draw New Area

    /// Builds a draft area from a pointer drag on empty space, or returns nil if the drag is too tiny.
    static func drawnArea(
        from start: CGPoint,
        to current: CGPoint,
        otherAreas: [WidgetRainArea],
        in metrics: WidgetCanvasMetrics,
        snapEnabled: Bool,
        snapThreshold: CGFloat = defaultSnapThreshold,
        minimumDragDistance: CGFloat = minimumCreateDragDistance
    ) -> WidgetGeometryEditResult? {
        let clampedStart = CGPoint(
            x: min(metrics.logicalSize.width, max(0, start.x)),
            y: min(metrics.logicalSize.height, max(0, start.y))
        )
        let clampedCurrent = CGPoint(
            x: min(metrics.logicalSize.width, max(0, current.x)),
            y: min(metrics.logicalSize.height, max(0, current.y))
        )
        let distance = hypot(clampedCurrent.x - clampedStart.x, clampedCurrent.y - clampedStart.y)
        guard distance >= minimumDragDistance else { return nil }

        var minX = min(clampedStart.x, clampedCurrent.x)
        var maxX = max(clampedStart.x, clampedCurrent.x)
        var minY = min(clampedStart.y, clampedCurrent.y)
        var maxY = max(clampedStart.y, clampedCurrent.y)
        var guides: [WidgetAlignmentGuide] = []

        if snapEnabled {
            let otherRects = otherAreas.map { logicalRect(for: $0, in: metrics) }
            let movingRight = clampedCurrent.x >= clampedStart.x
            if let snapX = bestVerticalEdgeSnap(
                edge: movingRight ? maxX : minX,
                anchoredOpposite: movingRight ? minX : maxX,
                isLeadingEdge: !movingRight,
                spanStart: minY,
                spanEnd: maxY,
                others: otherRects,
                metrics: metrics,
                threshold: snapThreshold
            ) {
                if movingRight { maxX = min(metrics.logicalSize.width, max(minX + metrics.minimumLogicalWidth, snapX.value)) }
                else { minX = max(0, min(maxX - metrics.minimumLogicalWidth, snapX.value)) }
                if let guide = snapX.guide { guides.append(guide) }
            }

            let movingDown = clampedCurrent.y >= clampedStart.y
            if let snapY = bestHorizontalEdgeSnap(
                edge: movingDown ? maxY : minY,
                anchoredOpposite: movingDown ? minY : maxY,
                isLeadingEdge: !movingDown,
                spanStart: minX,
                spanEnd: maxX,
                others: otherRects,
                metrics: metrics,
                threshold: snapThreshold
            ) {
                if movingDown { maxY = min(metrics.logicalSize.height, max(minY + metrics.minimumLogicalHeight, snapY.value)) }
                else { minY = max(0, min(maxY - metrics.minimumLogicalHeight, snapY.value)) }
                if let guide = snapY.guide { guides.append(guide) }
            }
        }

        let rect = CGRect(
            x: minX,
            y: minY,
            width: max(metrics.minimumLogicalWidth, maxX - minX),
            height: max(metrics.minimumLogicalHeight, maxY - minY)
        )
        let radius = min(24, effectiveMaxCornerRadius(forLogicalRect: rect))
        let template = WidgetRainArea(enabled: true, cornerRadius: Float(radius.rounded()))
        return WidgetGeometryEditResult(
            area: area(fromLogicalRect: rect, preserving: template, in: metrics),
            guides: guides
        )
    }

    // MARK: - Smart Preset Placement & Keyboard Nudge

    /// Places a new macOS widget preset at the first open slot on the standard desktop widget grid.
    static func placePreset(
        _ preset: WidgetPresetSize,
        avoiding existing: [WidgetRainArea],
        in metrics: WidgetCanvasMetrics
    ) -> WidgetRainArea {
        let size = CGSize(
            width: min(metrics.logicalSize.width - metrics.edgeMargin * 2, preset.logicalSize.width),
            height: min(metrics.logicalSize.height - metrics.topContentMargin - metrics.edgeMargin, preset.logicalSize.height)
        )
        let existingRects = existing.map { logicalRect(for: $0, in: metrics) }
        let step: CGFloat = 180 // Standard 164 pt card + 16 pt gutter
        let originX = metrics.edgeMargin
        let originY = metrics.topContentMargin
        let maxX = max(originX, metrics.logicalSize.width - metrics.edgeMargin - size.width)
        let maxY = max(originY, metrics.logicalSize.height - metrics.bottomContentMargin - size.height)

        var y = originY
        while y <= maxY + 1 {
            var x = originX
            while x <= maxX + 1 {
                let candidate = CGRect(x: x, y: y, width: size.width, height: size.height)
                let overlaps = existingRects.contains { rect in
                    let intersection = rect.intersection(candidate)
                    guard !intersection.isNull, !intersection.isEmpty else { return false }
                    return (intersection.width * intersection.height) > (candidate.width * candidate.height * 0.15)
                }
                if !overlaps {
                    let template = WidgetRainArea(enabled: true, cornerRadius: 24)
                    return area(fromLogicalRect: candidate, preserving: template, in: metrics)
                }
                x += step
            }
            y += step
        }

        // Fallback: gently staggered offset from top-left if the entire grid is populated.
        let stagger = CGFloat(existing.count % 8) * 24
        let fallback = CGRect(
            x: min(maxX, originX + stagger),
            y: min(maxY, originY + stagger),
            width: size.width,
            height: size.height
        )
        let template = WidgetRainArea(enabled: true, cornerRadius: 24)
        return area(fromLogicalRect: fallback, preserving: template, in: metrics)
    }

    static func nudge(
        _ area: WidgetRainArea,
        dx: CGFloat,
        dy: CGFloat,
        in metrics: WidgetCanvasMetrics
    ) -> WidgetRainArea {
        let rect = logicalRect(for: area, in: metrics)
        let shifted = CGRect(
            x: min(metrics.logicalSize.width - rect.width, max(0, rect.minX + dx)),
            y: min(metrics.logicalSize.height - rect.height, max(0, rect.minY + dy)),
            width: rect.width,
            height: rect.height
        )
        return self.area(fromLogicalRect: shifted, preserving: area, in: metrics)
    }

    // MARK: - Magnetic Snapping Internals

    private struct MoveSnap {
        let distance: CGFloat
        let offset: CGFloat
        let guide: WidgetAlignmentGuide
    }

    private struct EdgeSnap {
        let distance: CGFloat
        let value: CGFloat
        let guide: WidgetAlignmentGuide?
    }

    private static func bestHorizontalMoveSnap(
        for rect: CGRect,
        others: [CGRect],
        metrics: WidgetCanvasMetrics,
        threshold: CGFloat
    ) -> MoveSnap? {
        var best: MoveSnap?
        func consider(target: CGFloat, current: CGFloat, startY: CGFloat, endY: CGFloat) {
            let offset = target - current
            let dist = abs(offset)
            guard dist <= threshold else { return }
            if best == nil || dist < best!.distance {
                best = MoveSnap(
                    distance: dist,
                    offset: offset,
                    guide: WidgetAlignmentGuide(
                        orientation: .vertical,
                        position: target,
                        start: min(rect.minY, startY),
                        end: max(rect.maxY, endY)
                    )
                )
            }
        }

        // Screen margins and horizontal center
        consider(target: metrics.edgeMargin, current: rect.minX, startY: 0, endY: metrics.logicalSize.height)
        consider(target: metrics.logicalSize.width - metrics.edgeMargin, current: rect.maxX, startY: 0, endY: metrics.logicalSize.height)
        consider(target: metrics.logicalSize.width * 0.5, current: rect.midX, startY: 0, endY: metrics.logicalSize.height)

        let gutter = metrics.widgetGutter
        for other in others {
            consider(target: other.minX, current: rect.minX, startY: other.minY, endY: other.maxY)
            consider(target: other.maxX, current: rect.maxX, startY: other.minY, endY: other.maxY)
            consider(target: other.midX, current: rect.midX, startY: other.minY, endY: other.maxY)
            consider(target: other.maxX + gutter, current: rect.minX, startY: other.minY, endY: other.maxY)
            consider(target: other.minX - gutter, current: rect.maxX, startY: other.minY, endY: other.maxY)
        }
        return best
    }

    private static func bestVerticalMoveSnap(
        for rect: CGRect,
        others: [CGRect],
        metrics: WidgetCanvasMetrics,
        threshold: CGFloat
    ) -> MoveSnap? {
        var best: MoveSnap?
        func consider(target: CGFloat, current: CGFloat, startX: CGFloat, endX: CGFloat) {
            let offset = target - current
            let dist = abs(offset)
            guard dist <= threshold else { return }
            if best == nil || dist < best!.distance {
                best = MoveSnap(
                    distance: dist,
                    offset: offset,
                    guide: WidgetAlignmentGuide(
                        orientation: .horizontal,
                        position: target,
                        start: min(rect.minX, startX),
                        end: max(rect.maxX, endX)
                    )
                )
            }
        }

        // Top menu-bar margin, bottom margin, and vertical center
        consider(target: metrics.topContentMargin, current: rect.minY, startX: 0, endX: metrics.logicalSize.width)
        consider(target: metrics.logicalSize.height - metrics.bottomContentMargin, current: rect.maxY, startX: 0, endX: metrics.logicalSize.width)
        consider(target: metrics.logicalSize.height * 0.5, current: rect.midY, startX: 0, endX: metrics.logicalSize.width)

        let gutter = metrics.widgetGutter
        for other in others {
            consider(target: other.minY, current: rect.minY, startX: other.minX, endX: other.maxX)
            consider(target: other.maxY, current: rect.maxY, startX: other.minX, endX: other.maxX)
            consider(target: other.midY, current: rect.midY, startX: other.minX, endX: other.maxX)
            consider(target: other.maxY + gutter, current: rect.minY, startX: other.minX, endX: other.maxX)
            consider(target: other.minY - gutter, current: rect.maxY, startX: other.minX, endX: other.maxX)
        }
        return best
    }

    private static func bestVerticalEdgeSnap(
        edge: CGFloat,
        anchoredOpposite: CGFloat,
        isLeadingEdge: Bool,
        spanStart: CGFloat,
        spanEnd: CGFloat,
        others: [CGRect],
        metrics: WidgetCanvasMetrics,
        threshold: CGFloat
    ) -> EdgeSnap? {
        var best: EdgeSnap?
        func consider(target: CGFloat, guideStart: CGFloat?, guideEnd: CGFloat?) {
            let dist = abs(target - edge)
            guard dist <= threshold else { return }
            if best == nil || dist < best!.distance {
                let guide: WidgetAlignmentGuide? = if let guideStart, let guideEnd {
                    WidgetAlignmentGuide(
                        orientation: .vertical,
                        position: target,
                        start: min(spanStart, guideStart),
                        end: max(spanEnd, guideEnd)
                    )
                } else {
                    nil
                }
                best = EdgeSnap(distance: dist, value: target, guide: guide)
            }
        }

        consider(target: metrics.edgeMargin, guideStart: 0, guideEnd: metrics.logicalSize.height)
        consider(target: metrics.logicalSize.width - metrics.edgeMargin, guideStart: 0, guideEnd: metrics.logicalSize.height)

        let gutter = metrics.widgetGutter
        for other in others {
            consider(target: other.minX, guideStart: other.minY, guideEnd: other.maxY)
            consider(target: other.maxX, guideStart: other.minY, guideEnd: other.maxY)
            if isLeadingEdge {
                consider(target: other.maxX + gutter, guideStart: other.minY, guideEnd: other.maxY)
            } else {
                consider(target: other.minX - gutter, guideStart: other.minY, guideEnd: other.maxY)
            }
        }

        // Standard macOS widget widths (164, 344, 704 pt)
        for presetWidth in standardSnapDimensions {
            let target = isLeadingEdge ? (anchoredOpposite - presetWidth) : (anchoredOpposite + presetWidth)
            consider(target: target, guideStart: nil, guideEnd: nil)
        }
        return best
    }

    private static func bestHorizontalEdgeSnap(
        edge: CGFloat,
        anchoredOpposite: CGFloat,
        isLeadingEdge: Bool,
        spanStart: CGFloat,
        spanEnd: CGFloat,
        others: [CGRect],
        metrics: WidgetCanvasMetrics,
        threshold: CGFloat
    ) -> EdgeSnap? {
        var best: EdgeSnap?
        func consider(target: CGFloat, guideStart: CGFloat?, guideEnd: CGFloat?) {
            let dist = abs(target - edge)
            guard dist <= threshold else { return }
            if best == nil || dist < best!.distance {
                let guide: WidgetAlignmentGuide? = if let guideStart, let guideEnd {
                    WidgetAlignmentGuide(
                        orientation: .horizontal,
                        position: target,
                        start: min(spanStart, guideStart),
                        end: max(spanEnd, guideEnd)
                    )
                } else {
                    nil
                }
                best = EdgeSnap(distance: dist, value: target, guide: guide)
            }
        }

        consider(target: metrics.topContentMargin, guideStart: 0, guideEnd: metrics.logicalSize.width)
        consider(target: metrics.logicalSize.height - metrics.bottomContentMargin, guideStart: 0, guideEnd: metrics.logicalSize.width)

        let gutter = metrics.widgetGutter
        for other in others {
            consider(target: other.minY, guideStart: other.minX, guideEnd: other.maxX)
            consider(target: other.maxY, guideStart: other.minX, guideEnd: other.maxX)
            if isLeadingEdge {
                consider(target: other.maxY + gutter, guideStart: other.minX, guideEnd: other.maxX)
            } else {
                consider(target: other.minY - gutter, guideStart: other.minX, guideEnd: other.maxX)
            }
        }

        // Standard macOS widget heights (164, 344 pt)
        for presetHeight in standardSnapDimensions where presetHeight <= 360 {
            let target = isLeadingEdge ? (anchoredOpposite - presetHeight) : (anchoredOpposite + presetHeight)
            consider(target: target, guideStart: nil, guideEnd: nil)
        }
        return best
    }
}

/// Bounded undo/redo history for interactive widget layout sessions.
struct WidgetAreaUndoStack: Equatable, Sendable {
    private(set) var undoHistory: [[WidgetRainArea]] = []
    private(set) var redoHistory: [[WidgetRainArea]] = []
    let maxDepth: Int

    init(maxDepth: Int = 50) {
        self.maxDepth = max(1, maxDepth)
    }

    var canUndo: Bool { !undoHistory.isEmpty }
    var canRedo: Bool { !redoHistory.isEmpty }

    mutating func record(previousState: [WidgetRainArea]) {
        if undoHistory.last == previousState { return }
        undoHistory.append(previousState)
        if undoHistory.count > maxDepth {
            undoHistory.removeFirst(undoHistory.count - maxDepth)
        }
        redoHistory.removeAll()
    }

    mutating func undo(currentState: [WidgetRainArea]) -> [WidgetRainArea]? {
        guard let previous = undoHistory.popLast() else { return nil }
        redoHistory.append(currentState)
        return previous
    }

    mutating func redo(currentState: [WidgetRainArea]) -> [WidgetRainArea]? {
        guard let next = redoHistory.popLast() else { return nil }
        undoHistory.append(currentState)
        return next
    }
}
