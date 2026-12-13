import AppKit
import SwiftUI

/// Interactive miniature display canvas embedded in Settings → Widget Rain so users can click,
/// drag, resize, or draw widget areas directly inside Settings, or jump to the full-screen
/// live desktop overlay / automatic macOS widget detection.
struct WidgetLayoutCanvasView: View {
    let areas: [WidgetRainArea]
    let selectedIndex: Int?
    let metrics: WidgetCanvasMetrics
    let onSelectArea: (Int) -> Void
    let onUpdateAreas: ([WidgetRainArea]) -> Void
    let onAddDrawnArea: (WidgetRainArea) -> Void

    private static let coordinateSpaceName = "settingsWidgetLayoutMiniCanvas"

    @State private var activeDragIndex: Int?
    @State private var activeDragHandle: WidgetDragHandle?
    @State private var dragInitialArea: WidgetRainArea?
    @State private var hasMovedDuringDrag = false
    @State private var drawStartLogical: CGPoint?
    @State private var draftDrawArea: WidgetRainArea?
    @State private var activeGuides: [WidgetAlignmentGuide] = []

    private var aspectRatio: CGFloat {
        let raw = metrics.logicalSize.width / max(1, metrics.logicalSize.height)
        return min(2.4, max(1.15, raw))
    }

    var body: some View {
        GeometryReader { proxy in
            let canvasSize = proxy.size
            let scaleX = canvasSize.width / max(1, metrics.logicalSize.width)
            let scaleY = canvasSize.height / max(1, metrics.logicalSize.height)
            let uniformScale = min(scaleX, scaleY)
            let snapThresholdLogical = 7 / max(0.05, uniformScale)

            ZStack(alignment: .topLeading) {
                // Miniature desktop backdrop
                desktopBackdrop(canvasSize: canvasSize, scaleY: scaleY)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.coordinateSpaceName))
                            .onChanged { value in
                                guard areas.count < WidgetRainArea.maximumCount else { return }
                                if drawStartLogical == nil {
                                    drawStartLogical = toLogical(value.startLocation, canvasSize: canvasSize)
                                }
                                guard let start = drawStartLogical else { return }
                                let current = toLogical(value.location, canvasSize: canvasSize)
                                let minDragLogical = 10 / max(0.05, uniformScale)
                                if let result = WidgetAreaEditorGeometry.drawnArea(
                                    from: start,
                                    to: current,
                                    otherAreas: areas,
                                    in: metrics,
                                    snapEnabled: true,
                                    snapThreshold: snapThresholdLogical,
                                    minimumDragDistance: minDragLogical
                                ) {
                                    draftDrawArea = result.area
                                    activeGuides = result.guides
                                } else {
                                    draftDrawArea = nil
                                    activeGuides = []
                                }
                            }
                            .onEnded { _ in
                                if let draft = draftDrawArea {
                                    onAddDrawnArea(draft)
                                }
                                drawStartLogical = nil
                                draftDrawArea = nil
                                activeGuides = []
                            }
                    )

                // Empty hint
                if areas.isEmpty && draftDrawArea == nil {
                    VStack(spacing: 4) {
                        Image(systemName: "square.dashed")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                        Text("Drag to draw a widget area, or use Arrange on Desktop")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.74))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 16)
                    .frame(width: canvasSize.width, height: canvasSize.height)
                    .allowsHitTesting(false)
                }

                // Live magnetic alignment guides
                ForEach(Array(activeGuides.enumerated()), id: \.offset) { _, guide in
                    miniGuidePath(guide, scaleX: scaleX, scaleY: scaleY)
                        .allowsHitTesting(false)
                }

                // Existing widget rain areas
                let effectiveSelection = activeDragIndex ?? selectedIndex
                ForEach(Array(areas.enumerated()), id: \.offset) { index, area in
                    let isSelected = effectiveSelection == index
                    let rect = scaledRect(for: area, canvasSize: canvasSize)
                    let radius = min(
                        CGFloat(area.cornerRadius) * uniformScale,
                        min(rect.width, rect.height) * 0.5
                    )
                    miniAreaBox(
                        index: index,
                        area: area,
                        isSelected: isSelected,
                        rect: rect,
                        cornerRadius: radius,
                        canvasSize: canvasSize,
                        snapThresholdLogical: snapThresholdLogical
                    )
                    .zIndex(isSelected ? 5 : 1)
                }

                // Rubber-band draft while drawing
                if let draft = draftDrawArea {
                    let rect = scaledRect(for: draft, canvasSize: canvasSize)
                    let radius = min(
                        CGFloat(draft.cornerRadius) * uniformScale,
                        min(rect.width, rect.height) * 0.5
                    )
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color.cyan.opacity(0.24))
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(Color.cyan, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        )
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                        .zIndex(8)
                }
            }
            .coordinateSpace(name: Self.coordinateSpaceName)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 150, maxHeight: 220)
    }

    // MARK: - Subviews

    private func desktopBackdrop(canvasSize: CGSize, scaleY: CGFloat) -> some View {
        let barHeight = max(5, min(12, metrics.menuBarHeight * scaleY))
        return ZStack(alignment: .top) {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.15, blue: 0.27),
                    Color(red: 0.13, green: 0.24, blue: 0.39),
                    Color(red: 0.17, green: 0.31, blue: 0.46)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Simulated menu bar strip
            Rectangle()
                .fill(Color.black.opacity(0.28))
                .frame(height: barHeight)

            // Subtle simulated Dock pill near bottom center
            VStack {
                Spacer()
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.18))
                    .frame(width: canvasSize.width * 0.34, height: 6)
                    .padding(.bottom, 5)
            }
        }
    }

    private func miniAreaBox(
        index: Int,
        area: WidgetRainArea,
        isSelected: Bool,
        rect: CGRect,
        cornerRadius: CGFloat,
        canvasSize: CGSize,
        snapThresholdLogical: CGFloat
    ) -> some View {
        let accent: Color = area.enabled ? .cyan : .gray
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(accent.opacity(isSelected ? 0.28 : 0.15))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            accent.opacity(isSelected ? 1 : 0.65),
                            style: area.enabled
                                ? StrokeStyle(lineWidth: isSelected ? 1.8 : 1.1)
                                : StrokeStyle(lineWidth: 1.1, dash: [4, 3])
                        )
                )
                .overlay(alignment: .top) {
                    if area.enabled {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(isSelected ? 0.9 : 0.45))
                            .frame(width: max(4, rect.width - cornerRadius * 2), height: 1.8)
                            .padding(.top, 0.5)
                    }
                }
                .overlay {
                    if rect.width >= 20 && rect.height >= 16 {
                        Text("\(index + 1)")
                            .font(.system(size: min(11, max(8.5, rect.height * 0.32)), weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.6), radius: 2)
                    }
                }
                .frame(width: rect.width, height: rect.height)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
                        .onChanged { value in
                            if activeDragIndex != index || activeDragHandle != .move {
                                activeDragIndex = index
                                activeDragHandle = .move
                                dragInitialArea = area
                                hasMovedDuringDrag = false
                            }
                            let canvasDelta = CGSize(
                                width: value.location.x - value.startLocation.x,
                                height: value.location.y - value.startLocation.y
                            )
                            if !hasMovedDuringDrag && hypot(canvasDelta.width, canvasDelta.height) >= 2 {
                                hasMovedDuringDrag = true
                            }
                            guard hasMovedDuringDrag, let initial = dragInitialArea else { return }
                            let logicalDelta = toLogicalDelta(canvasDelta, canvasSize: canvasSize)
                            let others = areas.enumerated().compactMap { $0.offset == index ? nil : $0.element }
                            let result = WidgetAreaEditorGeometry.move(
                                initialArea: initial,
                                delta: logicalDelta,
                                otherAreas: others,
                                in: metrics,
                                snapEnabled: true,
                                snapThreshold: snapThresholdLogical
                            )
                            var updated = areas
                            guard updated.indices.contains(index) else { return }
                            updated[index] = result.area
                            activeGuides = result.guides
                            onUpdateAreas(updated)
                        }
                        .onEnded { _ in
                            let shouldSelect = selectedIndex != index
                            activeDragIndex = nil
                            activeDragHandle = nil
                            dragInitialArea = nil
                            hasMovedDuringDrag = false
                            activeGuides = []
                            if shouldSelect {
                                onSelectArea(index)
                            }
                        }
                )
                .position(x: rect.midX, y: rect.midY)

            if isSelected {
                ForEach([WidgetDragHandle.topLeft, .topRight, .bottomRight, .bottomLeft], id: \.self) { handle in
                    let pt = cornerPoint(handle, in: rect)
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().strokeBorder(Color.cyan, lineWidth: 1.5))
                        .frame(width: 8, height: 8)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
                                .onChanged { value in
                                    if activeDragIndex != index || activeDragHandle != handle {
                                        activeDragIndex = index
                                        activeDragHandle = handle
                                        dragInitialArea = area
                                    }
                                    guard let initial = dragInitialArea else { return }
                                    let canvasDelta = CGSize(
                                        width: value.location.x - value.startLocation.x,
                                        height: value.location.y - value.startLocation.y
                                    )
                                    let logicalDelta = toLogicalDelta(canvasDelta, canvasSize: canvasSize)
                                    let others = areas.enumerated().compactMap { $0.offset == index ? nil : $0.element }
                                    let result = WidgetAreaEditorGeometry.resize(
                                        initialArea: initial,
                                        handle: handle,
                                        delta: logicalDelta,
                                        otherAreas: others,
                                        in: metrics,
                                        snapEnabled: true,
                                        snapThreshold: snapThresholdLogical
                                    )
                                    var updated = areas
                                    guard updated.indices.contains(index) else { return }
                                    updated[index] = result.area
                                    activeGuides = result.guides
                                    onUpdateAreas(updated)
                                }
                                .onEnded { _ in
                                    activeDragIndex = nil
                                    activeDragHandle = nil
                                    dragInitialArea = nil
                                    activeGuides = []
                                }
                        )
                        .position(pt)
                }
            }
        }
    }

    private func miniGuidePath(_ guide: WidgetAlignmentGuide, scaleX: CGFloat, scaleY: CGFloat) -> some View {
        Path { path in
            switch guide.orientation {
            case .vertical:
                let x = guide.position * scaleX
                path.move(to: CGPoint(x: x, y: guide.start * scaleY))
                path.addLine(to: CGPoint(x: x, y: guide.end * scaleY))
            case .horizontal:
                let y = guide.position * scaleY
                path.move(to: CGPoint(x: guide.start * scaleX, y: y))
                path.addLine(to: CGPoint(x: guide.end * scaleX, y: y))
            }
        }
        .stroke(Color.yellow.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
    }

    // MARK: - Scaling Helpers

    private func scaledRect(for area: WidgetRainArea, canvasSize: CGSize) -> CGRect {
        let s = area.sanitized
        return CGRect(
            x: CGFloat(s.x) * canvasSize.width,
            y: CGFloat(s.y) * canvasSize.height,
            width: max(8, CGFloat(s.width) * canvasSize.width),
            height: max(8, CGFloat(s.height) * canvasSize.height)
        )
    }

    private func toLogical(_ point: CGPoint, canvasSize: CGSize) -> CGPoint {
        CGPoint(
            x: point.x / max(1, canvasSize.width) * metrics.logicalSize.width,
            y: point.y / max(1, canvasSize.height) * metrics.logicalSize.height
        )
    }

    private func toLogicalDelta(_ delta: CGSize, canvasSize: CGSize) -> CGSize {
        CGSize(
            width: delta.width / max(1, canvasSize.width) * metrics.logicalSize.width,
            height: delta.height / max(1, canvasSize.height) * metrics.logicalSize.height
        )
    }

    private func cornerPoint(_ handle: WidgetDragHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        default: CGPoint(x: rect.midX, y: rect.midY)
        }
    }
}

/// Shared Settings action bar below the visual layout canvas.
struct WidgetLayoutQuickActionsBar: View {
    let areaCount: Int
    let canAdd: Bool
    let statusMessage: String?
    let onArrangeOnDesktop: () -> Void
    let onDetectWidgets: (_ replaceExisting: Bool) -> Void
    let onAddPreset: (WidgetPresetSize) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    arrangeButton
                    detectControl(title: "Detect Widgets")
                    Spacer(minLength: 4)
                    addPresetMenu
                }

                HStack(spacing: 8) {
                    arrangeButton
                    detectControl(title: "Detect")
                    Spacer(minLength: 4)
                    addPresetMenu
                }

                VStack(alignment: .leading, spacing: 8) {
                    arrangeButton
                    HStack(spacing: 8) {
                        detectControl(title: "Detect Widgets")
                        addPresetMenu
                    }
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: statusMessage)
    }

    private var arrangeButton: some View {
        Button(action: onArrangeOnDesktop) {
            Label("Arrange on Desktop", systemImage: "macwindow")
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .pillButton()
        .fixedSize()
        .help("Open a live interactive overlay directly over your desktop to drag, resize, and draw widget areas.")
    }

    @ViewBuilder
    private func detectControl(title: String) -> some View {
        if areaCount == 0 {
            Button {
                onDetectWidgets(true)
            } label: {
                Label(title, systemImage: "viewfinder")
                    .lineLimit(1)
            }
            .pillButton()
            .fixedSize()
            .help("Automatically detect native macOS desktop widgets without Screen Recording permission.")
        } else {
            Menu {
                Button {
                    onDetectWidgets(false)
                } label: {
                    Label("Add Missing Widgets", systemImage: "plus.square")
                }
                Button {
                    onDetectWidgets(true)
                } label: {
                    Label("Replace All with Detected", systemImage: "viewfinder")
                }
            } label: {
                Label(title, systemImage: "viewfinder")
                    .lineLimit(1)
            }
            .menuStyle(.borderedButton)
            .pillButton()
            .fixedSize()
            .help("Automatically detect native macOS desktop widgets without Screen Recording permission.")
        }
    }

    private var addPresetMenu: some View {
        Menu {
            ForEach(WidgetPresetSize.allCases) { preset in
                Button {
                    onAddPreset(preset)
                } label: {
                    Label("\(preset.title) (\(preset.dimensionLabel))", systemImage: preset.systemImage)
                }
            }
        } label: {
            Label("Add", systemImage: "plus")
                .lineLimit(1)
        }
        .menuStyle(.borderedButton)
        .pillButton()
        .fixedSize()
        .disabled(!canAdd)
        .help("Add a standard macOS widget size preset (up to \(WidgetRainArea.maximumCount) areas).")
    }
}
