import AppKit
import SwiftUI
import XCTest
@testable import WeatherWallpaper

final class WidgetEditorTests: XCTestCase {
    private let desktopLevel = -2_147_483_623
    private let widgetLevel = -2_147_483_601

    // MARK: - DesktopWidgetDetector

    func testDetectsStandardMacOSDesktopWidgetsWithInsetAndReadingOrder() {
        let primary = DesktopDisplayMetrics(
            name: "Built-in Retina Display",
            quartzFrame: CGRect(x: 0, y: 0, width: 1800, height: 1169),
            isPrimary: true
        )
        let windows: [DesktopWindowRecord] = [
            // Row 2 medium widget (intentionally out of order in window list)
            DesktopWindowRecord(
                ownerBundleIdentifier: DesktopWidgetDetector.notificationCenterBundleID,
                layer: widgetLevel,
                alpha: 1.0,
                bounds: CGRect(x: 8, y: 227, width: 360, height: 180)
            ),
            // Row 1 right small widget
            DesktopWindowRecord(
                ownerBundleIdentifier: DesktopWidgetDetector.notificationCenterBundleID,
                layer: widgetLevel,
                alpha: 1.0,
                bounds: CGRect(x: 188, y: 47, width: 180, height: 180)
            ),
            // Row 1 left small widget
            DesktopWindowRecord(
                ownerBundleIdentifier: DesktopWidgetDetector.notificationCenterBundleID,
                layer: widgetLevel,
                alpha: 1.0,
                bounds: CGRect(x: 8, y: 47, width: 180, height: 180)
            ),
            // Ghost zero-alpha NotificationCenter window (must be ignored)
            DesktopWindowRecord(
                ownerBundleIdentifier: DesktopWidgetDetector.notificationCenterBundleID,
                layer: widgetLevel - 1,
                alpha: 0.0,
                bounds: CGRect(x: -44, y: 550, width: 284, height: 284)
            ),
            // Window Server top banner (must be ignored)
            DesktopWindowRecord(
                ownerBundleIdentifier: nil,
                layer: widgetLevel - 1,
                alpha: 1.0,
                bounds: CGRect(x: 0, y: 0, width: 1800, height: 99)
            ),
            // Finder desktop icon surface (must be ignored)
            DesktopWindowRecord(
                ownerBundleIdentifier: "com.apple.finder",
                layer: desktopLevel + 20,
                alpha: 1.0,
                bounds: CGRect(x: 0, y: 0, width: 1800, height: 1169)
            ),
            // Normal foreground NotificationCenter popover at layer >= 0 (must be ignored)
            DesktopWindowRecord(
                ownerBundleIdentifier: DesktopWidgetDetector.notificationCenterBundleID,
                layer: 0,
                alpha: 1.0,
                bounds: CGRect(x: 1400, y: 40, width: 360, height: 500)
            ),
            // Third-party desktop helper (must not false-positive)
            DesktopWindowRecord(
                ownerBundleIdentifier: "com.example.ThirdPartyHelper",
                layer: widgetLevel + 1,
                alpha: 1.0,
                bounds: CGRect(x: 308, y: -9, width: 476, height: 476)
            )
        ]

        let result = DesktopWidgetDetector.detect(
            windows: windows,
            displays: [primary],
            desktopWindowLevel: desktopLevel
        )

        XCTAssertEqual(result.sourceDisplayName, "Built-in Retina Display")
        XCTAssertFalse(result.usedFallbackDisplay)
        XCTAssertEqual(result.areas.count, 3)

        // Reading order: (16, 55, 164x164), (196, 55, 164x164), (16, 235, 344x164)
        let metrics = WidgetCanvasMetrics(logicalSize: primary.quartzFrame.size, menuBarHeight: 39)
        let r0 = WidgetAreaEditorGeometry.logicalRect(for: result.areas[0], in: metrics)
        let r1 = WidgetAreaEditorGeometry.logicalRect(for: result.areas[1], in: metrics)
        let r2 = WidgetAreaEditorGeometry.logicalRect(for: result.areas[2], in: metrics)

        XCTAssertEqual(r0.minX, 16, accuracy: 0.5)
        XCTAssertEqual(r0.minY, 55, accuracy: 0.5)
        XCTAssertEqual(r0.width, 164, accuracy: 0.5)
        XCTAssertEqual(r0.height, 164, accuracy: 0.5)

        XCTAssertEqual(r1.minX, 196, accuracy: 0.5)
        XCTAssertEqual(r1.minY, 55, accuracy: 0.5)
        XCTAssertEqual(r1.width, 164, accuracy: 0.5)
        XCTAssertEqual(r1.height, 164, accuracy: 0.5)

        XCTAssertEqual(r2.minX, 16, accuracy: 0.5)
        XCTAssertEqual(r2.minY, 235, accuracy: 0.5)
        XCTAssertEqual(r2.width, 344, accuracy: 0.5)
        XCTAssertEqual(r2.height, 164, accuracy: 0.5)

        for area in result.areas {
            XCTAssertTrue(area.enabled)
            XCTAssertEqual(area.cornerRadius, 24)
        }
    }

    func testDetectorFallsBackToSecondaryDisplayAndCapsAtMaximumCount() {
        let primary = DesktopDisplayMetrics(
            name: "Built-in Retina Display",
            quartzFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            isPrimary: true
        )
        let secondary = DesktopDisplayMetrics(
            name: "Studio Display",
            quartzFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            isPrimary: false
        )

        var windows: [DesktopWindowRecord] = []
        // Place 30 distinct non-overlapping widgets on the secondary display.
        for row in 0..<5 {
            for col in 0..<6 {
                windows.append(
                    DesktopWindowRecord(
                        ownerBundleIdentifier: DesktopWidgetDetector.notificationCenterBundleID,
                        layer: widgetLevel,
                        alpha: 1.0,
                        bounds: CGRect(
                            x: 1512 + 8 + CGFloat(col * 180),
                            y: 33 + CGFloat(row * 180),
                            width: 180,
                            height: 180
                        )
                    )
                )
            }
        }
        // Add an exact duplicate of the first widget to verify deduplication.
        windows.append(windows[0])

        let result = DesktopWidgetDetector.detect(
            windows: windows,
            displays: [secondary, primary],
            desktopWindowLevel: desktopLevel
        )

        XCTAssertTrue(result.usedFallbackDisplay)
        XCTAssertEqual(result.sourceDisplayName, "Studio Display")
        XCTAssertEqual(result.areas.count, WidgetRainArea.maximumCount)
        XCTAssertEqual(result.areas[0].x, Float(16.0 / 2560.0), accuracy: 0.0005)
        XCTAssertEqual(result.areas[0].y, Float(41.0 / 1440.0), accuracy: 0.0005)
    }

    func testMergingDetectedWidgetsSkipsOverlapsAndRespectsMaximumCount() {
        let existing = WidgetRainArea(enabled: true, x: 0.01, y: 0.05, width: 0.10, height: 0.15, cornerRadius: 24)
        let nearDuplicate = WidgetRainArea(enabled: true, x: 0.012, y: 0.052, width: 0.10, height: 0.15, cornerRadius: 24)
        let distinct = WidgetRainArea(enabled: true, x: 0.50, y: 0.10, width: 0.10, height: 0.15, cornerRadius: 24)

        let merged = DesktopWidgetDetector.merging(detected: [nearDuplicate, distinct], into: [existing])
        XCTAssertEqual(merged.areas.count, 2)
        XCTAssertEqual(merged.addedCount, 1)
        XCTAssertEqual(merged.skippedDuplicateCount, 1)
        XCTAssertEqual(merged.truncatedCount, 0)
        XCTAssertEqual(merged.areas[1].x, distinct.x, accuracy: 0.0001)

        // Cap enforcement when already near limit
        let full = (0..<WidgetRainArea.maximumCount).map { i in
            WidgetRainArea(enabled: true, x: Float(i) * 0.03, y: 0.05, width: 0.025, height: 0.05, cornerRadius: 12)
        }
        let capped = DesktopWidgetDetector.merging(detected: [distinct], into: full)
        XCTAssertEqual(capped.areas.count, WidgetRainArea.maximumCount)
        XCTAssertEqual(capped.addedCount, 0)
        XCTAssertEqual(capped.truncatedCount, 1)
    }

    // MARK: - WidgetAreaEditorGeometry

    func testMoveSnapsToNeighborEdgesMarginsAndGutterAndBypassesWhenSnapDisabled() {
        let metrics = WidgetCanvasMetrics(logicalSize: CGSize(width: 1800, height: 1169), menuBarHeight: 39, bottomInset: 60)
        let anchor = WidgetAreaEditorGeometry.area(
            fromLogicalRect: CGRect(x: 16, y: 55, width: 164, height: 164),
            preserving: WidgetRainArea(enabled: true, cornerRadius: 24),
            in: metrics
        )
        let movable = WidgetAreaEditorGeometry.area(
            fromLogicalRect: CGRect(x: 300, y: 300, width: 164, height: 164),
            preserving: WidgetRainArea(enabled: true, cornerRadius: 24),
            in: metrics
        )

        // Drag movable near anchor's right edge + 16 pt gutter (16 + 164 + 16 = 196) and top edge (55)
        let snapped = WidgetAreaEditorGeometry.move(
            initialArea: movable,
            delta: CGSize(width: 193 - 300, height: 58 - 300),
            otherAreas: [anchor],
            in: metrics,
            snapEnabled: true
        )
        let snappedRect = WidgetAreaEditorGeometry.logicalRect(for: snapped.area, in: metrics)
        XCTAssertEqual(snappedRect.minX, 196, accuracy: 0.5)
        XCTAssertEqual(snappedRect.minY, 55, accuracy: 0.5)
        XCTAssertEqual(snapped.guides.count, 2)

        // Same drag with snap disabled must stay exact at (193, 58) with no guides.
        let free = WidgetAreaEditorGeometry.move(
            initialArea: movable,
            delta: CGSize(width: 193 - 300, height: 58 - 300),
            otherAreas: [anchor],
            in: metrics,
            snapEnabled: false
        )
        let freeRect = WidgetAreaEditorGeometry.logicalRect(for: free.area, in: metrics)
        XCTAssertEqual(freeRect.minX, 193, accuracy: 0.5)
        XCTAssertEqual(freeRect.minY, 58, accuracy: 0.5)
        XCTAssertTrue(free.guides.isEmpty)
    }

    func testResizeHandlesClampMinimumSizeAndSnapToStandardWidgetDimensions() {
        let metrics = WidgetCanvasMetrics(logicalSize: CGSize(width: 1800, height: 1169), menuBarHeight: 39)
        let start = WidgetAreaEditorGeometry.area(
            fromLogicalRect: CGRect(x: 200, y: 200, width: 164, height: 164),
            preserving: WidgetRainArea(enabled: true, cornerRadius: 24),
            in: metrics
        )

        // Drag right edge close to standard Medium width (344 pt -> delta ~ +176)
        let snappedWidth = WidgetAreaEditorGeometry.resize(
            initialArea: start,
            handle: .right,
            delta: CGSize(width: 176, height: 0),
            otherAreas: [],
            in: metrics,
            snapEnabled: true
        )
        let snappedRect = WidgetAreaEditorGeometry.logicalRect(for: snappedWidth.area, in: metrics)
        XCTAssertEqual(snappedRect.width, 344, accuracy: 0.5)
        XCTAssertEqual(snappedRect.minX, 200, accuracy: 0.5)

        // Drag top-left far past bottom-right must clamp cleanly to minimum normalized dimension (2%).
        let clamped = WidgetAreaEditorGeometry.resize(
            initialArea: start,
            handle: .topLeft,
            delta: CGSize(width: 500, height: 500),
            otherAreas: [],
            in: metrics,
            snapEnabled: false
        )
        XCTAssertEqual(clamped.area.width, 0.02, accuracy: 0.001)
        XCTAssertEqual(clamped.area.height, 0.02, accuracy: 0.001)
    }

    func testCornerRadiusDragClampsWithinBoundsAndRubberBandDrawRequiresMinimumDrag() {
        let metrics = WidgetCanvasMetrics(logicalSize: CGSize(width: 1800, height: 1169), menuBarHeight: 39)
        let area = WidgetAreaEditorGeometry.area(
            fromLogicalRect: CGRect(x: 100, y: 100, width: 120, height: 120),
            preserving: WidgetRainArea(enabled: true, cornerRadius: 20),
            in: metrics
        )

        // Max radius for 120x120 is 60 pt
        let rounder = WidgetAreaEditorGeometry.adjustCornerRadius(
            initialArea: area,
            delta: CGSize(width: 90, height: 90),
            in: metrics
        )
        XCTAssertEqual(rounder.cornerRadius, 60)

        let square = WidgetAreaEditorGeometry.adjustCornerRadius(
            initialArea: area,
            delta: CGSize(width: -50, height: -50),
            in: metrics
        )
        XCTAssertEqual(square.cornerRadius, 0)

        // Tiny click must not create a stray widget area
        let tiny = WidgetAreaEditorGeometry.drawnArea(
            from: CGPoint(x: 400, y: 400),
            to: CGPoint(x: 404, y: 404),
            otherAreas: [],
            in: metrics,
            snapEnabled: true
        )
        XCTAssertNil(tiny)

        // Reverse drag (bottom-right to top-left) creates a properly standardized enabled area
        let drawn = WidgetAreaEditorGeometry.drawnArea(
            from: CGPoint(x: 560, y: 460),
            to: CGPoint(x: 400, y: 300),
            otherAreas: [],
            in: metrics,
            snapEnabled: false
        )
        XCTAssertNotNil(drawn)
        let drawnRect = WidgetAreaEditorGeometry.logicalRect(for: drawn!.area, in: metrics)
        XCTAssertTrue(drawn!.area.enabled)
        XCTAssertEqual(drawnRect.minX, 400, accuracy: 0.5)
        XCTAssertEqual(drawnRect.minY, 300, accuracy: 0.5)
        XCTAssertEqual(drawnRect.width, 160, accuracy: 0.5)
        XCTAssertEqual(drawnRect.height, 160, accuracy: 0.5)
    }

    func testPlacePresetFindsOpenGridSlotsAndUndoStackTracksHistory() {
        let metrics = WidgetCanvasMetrics(logicalSize: CGSize(width: 1800, height: 1169), menuBarHeight: 39, bottomInset: 70)
        var areas: [WidgetRainArea] = []
        let first = WidgetAreaEditorGeometry.placePreset(.small, avoiding: areas, in: metrics)
        areas.append(first)
        let second = WidgetAreaEditorGeometry.placePreset(.small, avoiding: areas, in: metrics)
        areas.append(second)

        let r0 = WidgetAreaEditorGeometry.logicalRect(for: first, in: metrics)
        let r1 = WidgetAreaEditorGeometry.logicalRect(for: second, in: metrics)
        XCTAssertEqual(r0.minX, 16, accuracy: 0.5)
        XCTAssertEqual(r0.minY, 55, accuracy: 0.5)
        XCTAssertEqual(r1.minX, 196, accuracy: 0.5)
        XCTAssertEqual(r1.minY, 55, accuracy: 0.5)

        // Undo / Redo stack
        var stack = WidgetAreaUndoStack()
        XCTAssertFalse(stack.canUndo)
        XCTAssertFalse(stack.canRedo)

        stack.record(previousState: [])
        stack.record(previousState: [first])
        XCTAssertTrue(stack.canUndo)
        XCTAssertEqual(stack.undo(currentState: [first, second]), [first])
        XCTAssertTrue(stack.canRedo)
        XCTAssertEqual(stack.undo(currentState: [first]), [])
        XCTAssertFalse(stack.canUndo)
        XCTAssertEqual(stack.redo(currentState: []), [first])
        XCTAssertEqual(stack.redo(currentState: [first]), [first, second])
        XCTAssertFalse(stack.canRedo)
    }

    // MARK: - AppModel Overlay Preview & Headless View Hosting

    @MainActor
    func testAppModelOverlayPreviewUpdatesPolicyWithoutMutatingSavedAreasUntilCommit() {
        let model = AppModel()
        let original = model.widgetRainAreas
        defer { model.setWidgetRainAreas(original) }

        let initial = [WidgetRainArea(enabled: true, x: 0.05, y: 0.10, width: 0.10, height: 0.15, cornerRadius: 24)]
        model.setWidgetRainAreas(initial)
        model.showsWidgetGuide = true

        let draft = [WidgetRainArea(enabled: true, x: 0.40, y: 0.25, width: 0.20, height: 0.15, cornerRadius: 30)]
        model.beginWidgetOverlayPreview(draft)
        XCTAssertTrue(model.isEditingWidgetOverlay)
        XCTAssertEqual(model.widgetRainAreas, initial, "Committed areas must not change during live overlay preview")
        XCTAssertEqual(model.desktopEnvironment.policy.widgetRainAreas, draft)
        XCTAssertFalse(model.desktopEnvironment.policy.showsWidgetGuide, "Metal guide outline hides while interactive overlay is active")

        // Cancel restores prior areas and guide state
        model.cancelWidgetOverlayPreview()
        XCTAssertFalse(model.isEditingWidgetOverlay)
        XCTAssertEqual(model.widgetRainAreas, initial)
        XCTAssertEqual(model.desktopEnvironment.policy.widgetRainAreas, initial)
        XCTAssertTrue(model.desktopEnvironment.policy.showsWidgetGuide)

        // Commit persists the new layout
        model.beginWidgetOverlayPreview(initial)
        model.updateWidgetOverlayPreview(draft)
        model.commitWidgetOverlayPreview(draft)
        XCTAssertFalse(model.isEditingWidgetOverlay)
        XCTAssertEqual(model.widgetRainAreas, draft)
        XCTAssertEqual(model.desktopEnvironment.policy.widgetRainAreas, draft)
    }

    @MainActor
    func testWidgetOverlaySessionAndViewsHostCleanlyWithoutSideEffects() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let metrics = WidgetCanvasMetrics(logicalSize: CGSize(width: 1440, height: 900), menuBarHeight: 25, bottomInset: 60)
        let session = WidgetDesktopOverlaySession(areas: [], initialSelection: nil, metrics: metrics)

        var previewSnapshots: [[WidgetRainArea]] = []
        session.onPreviewChanged = { previewSnapshots.append($0) }

        session.addPreset(.small)
        XCTAssertEqual(session.areas.count, 1)
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertTrue(session.canUndo)

        session.duplicateSelected()
        XCTAssertEqual(session.areas.count, 2)
        XCTAssertEqual(session.selectedIndex, 1)

        session.nudgeSelected(dx: 10, dy: -5)
        session.toggleSelectedEnabled()
        XCTAssertFalse(session.areas[1].enabled)

        session.undo()
        XCTAssertTrue(session.areas[1].enabled)

        session.deleteSelected()
        XCTAssertEqual(session.areas.count, 1)
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertFalse(previewSnapshots.isEmpty)

        // Host full-screen overlay SwiftUI view headlessly
        let overlayHost = NSHostingView(rootView: WidgetDesktopOverlayView(session: session))
        overlayHost.frame = NSRect(origin: .zero, size: metrics.logicalSize)
        overlayHost.layoutSubtreeIfNeeded()
        XCTAssertEqual(overlayHost.frame.size, metrics.logicalSize)

        // Host Settings mini-canvas headlessly
        let miniHost = NSHostingView(
            rootView: WidgetLayoutCanvasView(
                areas: session.areas,
                selectedIndex: session.selectedIndex,
                metrics: metrics,
                onSelectArea: { _ in },
                onUpdateAreas: { _ in },
                onAddDrawnArea: { _ in }
            )
            .frame(width: 440)
        )
        miniHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(miniHost.fittingSize.height, 140)
    }

    @MainActor
    func testOverlaySessionDrawMoveResizeCornerRadiusAndLiveDetectorSanity() {
        let metrics = WidgetCanvasMetrics(logicalSize: CGSize(width: 1800, height: 1169), menuBarHeight: 39)
        let session = WidgetDesktopOverlaySession(areas: [], initialSelection: nil, metrics: metrics)

        // Draw new area on empty desktop
        session.beginDraw(at: CGPoint(x: 200, y: 200))
        session.updateDraw(to: CGPoint(x: 380, y: 380))
        XCTAssertNotNil(session.draftDrawArea)
        session.endDraw()
        XCTAssertEqual(session.areas.count, 1)
        XCTAssertEqual(session.selectedIndex, 0)
        XCTAssertTrue(session.canUndo)

        // Move drag updates position and records undo on end
        let beforeMove = session.areas[0]
        session.beginAreaDrag(index: 0, handle: .move)
        session.updateAreaDrag(index: 0, handle: .move, delta: CGSize(width: 120, height: 80))
        session.endAreaDrag()
        XCTAssertNotEqual(session.areas[0].x, beforeMove.x)

        // Corner radius drag updates radius cleanly
        let beforeRadius = session.areas[0].cornerRadius
        session.beginAreaDrag(index: 0, handle: .cornerRadius)
        session.updateAreaDrag(index: 0, handle: .cornerRadius, delta: CGSize(width: 20, height: 20))
        session.endAreaDrag()
        XCTAssertGreaterThan(session.areas[0].cornerRadius, beforeRadius)

        // Option key dynamically bypasses snap
        XCTAssertTrue(session.effectiveSnapEnabled)
        session.isOptionBypassingSnap = true
        XCTAssertFalse(session.effectiveSnapEnabled)
        session.isOptionBypassingSnap = false
        XCTAssertTrue(session.effectiveSnapEnabled)

        // Selection cycling across multiple areas
        session.addPreset(.medium)
        XCTAssertEqual(session.selectedIndex, 1)
        session.cycleSelection(forward: true)
        XCTAssertEqual(session.selectedIndex, 0)
        session.cycleSelection(forward: false)
        XCTAssertEqual(session.selectedIndex, 1)

        // Live detector executes safely without crashing and returns only valid sanitized areas
        let liveResult = DesktopWidgetDetector.detectLiveWidgets()
        XCTAssertLessThanOrEqual(liveResult.areas.count, WidgetRainArea.maximumCount)
        for area in liveResult.areas {
            XCTAssertEqual(area, area.sanitized)
            XCTAssertTrue(area.enabled)
        }
    }

    @MainActor
    func testShrinkingWidgetAreasInHostedPreferencesAndOverlayDoesNotCrash() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = AppModel()
        let original = model.widgetRainAreas
        defer { model.setWidgetRainAreas(original) }

        let fourAreas = (0..<4).map { i in
            WidgetRainArea(enabled: true, x: Float(i) * 0.12 + 0.02, y: 0.1, width: 0.1, height: 0.15, cornerRadius: 24)
        }
        model.setWidgetRainAreas(fourAreas)

        let host = NSHostingView(rootView: PreferencesView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 580),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        // Shrink 4 -> 3 -> 1 -> 0 -> 2 -> 0 while flushing layout passes (reproduces ForEachChild shrink crash).
        for count in [3, 1, 0, 2, 0] {
            model.setWidgetRainAreas(Array(fourAreas.prefix(count)))
            host.layoutSubtreeIfNeeded()
        }

        window.contentView = nil
        window.close()
        SettingsWindowCoordinator.shared.resetForTesting()

        // Same shrink test on WidgetDesktopOverlayView
        let metrics = WidgetCanvasMetrics(logicalSize: CGSize(width: 1440, height: 900), menuBarHeight: 25)
        let session = WidgetDesktopOverlaySession(areas: fourAreas, initialSelection: 3, metrics: metrics)
        let overlayHost = NSHostingView(rootView: WidgetDesktopOverlayView(session: session))
        overlayHost.frame = NSRect(origin: .zero, size: metrics.logicalSize)
        overlayHost.layoutSubtreeIfNeeded()
        while !session.areas.isEmpty {
            session.deleteSelected()
            overlayHost.layoutSubtreeIfNeeded()
        }
        XCTAssertTrue(session.areas.isEmpty)
        XCTAssertNil(session.selectedIndex)
    }
}
