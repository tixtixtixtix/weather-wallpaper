import AppKit
import Observation
import SwiftUI

// MARK: - Overlay Window

private final class WidgetOverlayWindow: NSWindow {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onPerformKeyEquivalent: ((NSEvent) -> Bool)?
    var onCancelOperation: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Preserve full-screen bounds including the menu bar / notch strip so SwiftUI coordinates
    /// match Quartz global display points and DesktopController's wallpaper surface 1:1.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onPerformKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancelOperation?()
    }
}

// MARK: - Overlay Session State

@MainActor
@Observable
final class WidgetDesktopOverlaySession {
    enum InteractionKind: Equatable {
        case moving(Int)
        case resizing(Int, WidgetDragHandle)
        case adjustingCornerRadius(Int)
        case drawing
    }

    private(set) var areas: [WidgetRainArea]
    var selectedIndex: Int?
    private(set) var activeGuides: [WidgetAlignmentGuide] = []
    private(set) var draftDrawArea: WidgetRainArea?
    private(set) var activeInteraction: InteractionKind?
    var snapEnabled = true
    var isOptionBypassingSnap = false
    var hidingOtherApps = true
    private(set) var statusMessage: String?
    private(set) var undoStack = WidgetAreaUndoStack()
    var metrics: WidgetCanvasMetrics

    @ObservationIgnored var onPreviewChanged: (([WidgetRainArea]) -> Void)?
    @ObservationIgnored var onToggleHideOtherApps: ((Bool) -> Void)?
    @ObservationIgnored var onCommit: (([WidgetRainArea], Int?) -> Void)?
    @ObservationIgnored var onCancel: (() -> Void)?

    @ObservationIgnored private var dragInitialArea: WidgetRainArea?
    @ObservationIgnored private var dragSnapshotBeforeEdit: [WidgetRainArea]?
    @ObservationIgnored private var drawStartPoint: CGPoint?
    @ObservationIgnored private var statusDismissTask: Task<Void, Never>?

    var effectiveSnapEnabled: Bool { snapEnabled && !isOptionBypassingSnap }
    var canAddMore: Bool { areas.count < WidgetRainArea.maximumCount }
    var canUndo: Bool { undoStack.canUndo }
    var canRedo: Bool { undoStack.canRedo }

    init(
        areas: [WidgetRainArea],
        initialSelection: Int?,
        metrics: WidgetCanvasMetrics
    ) {
        let sanitized = Array(areas.prefix(WidgetRainArea.maximumCount)).map(\.sanitized)
        self.areas = sanitized
        if let initialSelection, sanitized.indices.contains(initialSelection) {
            self.selectedIndex = initialSelection
        } else {
            self.selectedIndex = sanitized.isEmpty ? nil : 0
        }
        self.metrics = metrics
    }

    deinit {
        statusDismissTask?.cancel()
    }

    // MARK: - Drag / Resize / Corner Radius

    func beginAreaDrag(index: Int, handle: WidgetDragHandle) {
        guard areas.indices.contains(index) else { return }
        selectedIndex = index
        dragInitialArea = areas[index]
        dragSnapshotBeforeEdit = areas
        switch handle {
        case .move:
            activeInteraction = .moving(index)
        case .cornerRadius:
            activeInteraction = .adjustingCornerRadius(index)
        default:
            activeInteraction = .resizing(index, handle)
        }
    }

    func updateAreaDrag(index: Int, handle: WidgetDragHandle, delta: CGSize) {
        guard areas.indices.contains(index), let initial = dragInitialArea else { return }
        let others = areas.enumerated().compactMap { $0.offset == index ? nil : $0.element }

        switch handle {
        case .move:
            let result = WidgetAreaEditorGeometry.move(
                initialArea: initial,
                delta: delta,
                otherAreas: others,
                in: metrics,
                snapEnabled: effectiveSnapEnabled
            )
            areas[index] = result.area
            activeGuides = result.guides
        case .cornerRadius:
            areas[index] = WidgetAreaEditorGeometry.adjustCornerRadius(
                initialArea: initial,
                delta: delta,
                in: metrics
            )
            activeGuides = []
        default:
            let result = WidgetAreaEditorGeometry.resize(
                initialArea: initial,
                handle: handle,
                delta: delta,
                otherAreas: others,
                in: metrics,
                snapEnabled: effectiveSnapEnabled
            )
            areas[index] = result.area
            activeGuides = result.guides
        }
        notifyPreviewChanged()
    }

    func endAreaDrag() {
        if let before = dragSnapshotBeforeEdit, before != areas {
            undoStack.record(previousState: before)
        }
        dragInitialArea = nil
        dragSnapshotBeforeEdit = nil
        activeGuides = []
        activeInteraction = nil
    }

    // MARK: - Draw New Area on Empty Desktop

    func beginDraw(at point: CGPoint) {
        guard canAddMore else {
            selectedIndex = nil
            showStatus("Maximum of \(WidgetRainArea.maximumCount) widget areas reached")
            return
        }
        drawStartPoint = point
        activeInteraction = .drawing
        draftDrawArea = nil
        activeGuides = []
    }

    func updateDraw(to point: CGPoint) {
        guard let start = drawStartPoint else { return }
        if let result = WidgetAreaEditorGeometry.drawnArea(
            from: start,
            to: point,
            otherAreas: areas,
            in: metrics,
            snapEnabled: effectiveSnapEnabled
        ) {
            draftDrawArea = result.area
            activeGuides = result.guides
            notifyPreviewChanged(includingDraft: result.area)
        } else {
            draftDrawArea = nil
            activeGuides = []
            notifyPreviewChanged()
        }
    }

    func endDraw() {
        defer {
            drawStartPoint = nil
            draftDrawArea = nil
            activeGuides = []
            activeInteraction = nil
        }
        guard let draft = draftDrawArea, canAddMore else {
            selectedIndex = nil
            notifyPreviewChanged()
            return
        }
        undoStack.record(previousState: areas)
        areas.append(draft)
        selectedIndex = areas.count - 1
        notifyPreviewChanged()
        showStatus("Added Widget \(areas.count)")
    }

    // MARK: - Actions

    func addPreset(_ preset: WidgetPresetSize) {
        guard canAddMore else {
            showStatus("Maximum of \(WidgetRainArea.maximumCount) widget areas reached")
            return
        }
        undoStack.record(previousState: areas)
        let area = WidgetAreaEditorGeometry.placePreset(preset, avoiding: areas, in: metrics)
        areas.append(area)
        selectedIndex = areas.count - 1
        notifyPreviewChanged()
        showStatus("Added \(preset.title) widget (\(preset.dimensionLabel))")
    }

    func detectWidgets(replaceExisting: Bool) {
        let result = DesktopWidgetDetector.detectLiveWidgets()
        guard !result.areas.isEmpty else {
            showStatus("No macOS desktop widgets found — drag anywhere to draw one")
            return
        }

        if areas.isEmpty || replaceExisting {
            undoStack.record(previousState: areas)
            areas = result.areas
            selectedIndex = areas.isEmpty ? nil : 0
            notifyPreviewChanged()
            let noun = result.areas.count == 1 ? "widget" : "widgets"
            if result.usedFallbackDisplay {
                showStatus("Detected \(result.areas.count) \(noun) from \(result.sourceDisplayName)")
            } else {
                showStatus("Detected \(result.areas.count) desktop \(noun)")
            }
            return
        }

        let merged = DesktopWidgetDetector.merging(detected: result.areas, into: areas)
        if merged.addedCount > 0 {
            let firstNewIndex = areas.count
            undoStack.record(previousState: areas)
            areas = merged.areas
            selectedIndex = areas.indices.contains(firstNewIndex) ? firstNewIndex : areas.indices.last
            notifyPreviewChanged()
            let noun = merged.addedCount == 1 ? "widget" : "widgets"
            showStatus("Added \(merged.addedCount) new desktop \(noun)")
        } else {
            showStatus("All \(result.areas.count) desktop widgets are already mapped")
        }
    }

    func toggleSelectedEnabled() {
        guard let index = selectedIndex, areas.indices.contains(index) else { return }
        undoStack.record(previousState: areas)
        areas[index].enabled.toggle()
        notifyPreviewChanged()
    }

    func duplicateSelected() {
        guard let index = selectedIndex, areas.indices.contains(index) else { return }
        guard canAddMore else {
            showStatus("Maximum of \(WidgetRainArea.maximumCount) widget areas reached")
            return
        }
        undoStack.record(previousState: areas)
        var copy = WidgetAreaEditorGeometry.nudge(areas[index], dx: 24, dy: 24, in: metrics)
        copy.enabled = true
        areas.append(copy)
        selectedIndex = areas.count - 1
        notifyPreviewChanged()
    }

    func deleteSelected() {
        guard let index = selectedIndex, areas.indices.contains(index) else { return }
        undoStack.record(previousState: areas)
        areas.remove(at: index)
        if areas.isEmpty {
            selectedIndex = nil
        } else {
            selectedIndex = min(index, areas.count - 1)
        }
        notifyPreviewChanged()
    }

    func nudgeSelected(dx: CGFloat, dy: CGFloat) {
        guard let index = selectedIndex, areas.indices.contains(index) else { return }
        let updated = WidgetAreaEditorGeometry.nudge(areas[index], dx: dx, dy: dy, in: metrics)
        guard updated != areas[index] else { return }
        undoStack.record(previousState: areas)
        areas[index] = updated
        notifyPreviewChanged()
    }

    func cycleSelection(forward: Bool) {
        guard !areas.isEmpty else {
            selectedIndex = nil
            return
        }
        guard let current = selectedIndex, areas.indices.contains(current) else {
            selectedIndex = forward ? 0 : areas.count - 1
            return
        }
        let next = forward ? (current + 1) % areas.count : (current - 1 + areas.count) % areas.count
        selectedIndex = next
    }

    func undo() {
        guard let restored = undoStack.undo(currentState: areas) else { return }
        areas = restored
        if let selected = selectedIndex, !areas.indices.contains(selected) {
            selectedIndex = areas.isEmpty ? nil : areas.count - 1
        }
        notifyPreviewChanged()
    }

    func redo() {
        guard let restored = undoStack.redo(currentState: areas) else { return }
        areas = restored
        if let selected = selectedIndex, !areas.indices.contains(selected) {
            selectedIndex = areas.isEmpty ? nil : areas.count - 1
        }
        notifyPreviewChanged()
    }

    func setHidingOtherApps(_ hide: Bool) {
        guard hidingOtherApps != hide else { return }
        hidingOtherApps = hide
        onToggleHideOtherApps?(hide)
    }

    func commit() {
        onCommit?(areas, selectedIndex)
    }

    func cancel() {
        onCancel?()
    }

    func showStatus(_ message: String) {
        statusMessage = message
        statusDismissTask?.cancel()
        statusDismissTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3.2)) } catch { return }
            self?.statusMessage = nil
        }
    }

    private func notifyPreviewChanged(includingDraft draft: WidgetRainArea? = nil) {
        if let draft, areas.count < WidgetRainArea.maximumCount {
            onPreviewChanged?(areas + [draft])
        } else {
            onPreviewChanged?(areas)
        }
    }
}

// MARK: - Overlay Window Controller

@MainActor
final class WidgetDesktopOverlayController {
    static let shared = WidgetDesktopOverlayController()

    private(set) var isPresented = false
    private var overlayWindow: WidgetOverlayWindow?
    private var session: WidgetDesktopOverlaySession?
    private weak var activeModel: AppModel?
    private var hiddenAppWindows: [NSWindow] = []
    private var hiddenOtherApps: [NSRunningApplication] = []
    private var eventMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var onFinishSelection: ((Int?) -> Void)?

    private init() {}

    func present(
        model: AppModel,
        initialSelection: Int?,
        onFinishSelection: @escaping (Int?) -> Void
    ) {
        if isPresented {
            overlayWindow?.makeKeyAndOrderFront(nil)
            return
        }

        guard let screen = NSScreen.screens.first else { return }

        isPresented = true
        activeModel = model
        self.onFinishSelection = onFinishSelection

        model.onStopWidgetOverlay = { [weak self] in
            self?.dismiss(commit: false, restoreWindows: false)
        }

        let metrics = Self.metrics(for: screen)
        let session = WidgetDesktopOverlaySession(
            areas: model.widgetRainAreas,
            initialSelection: initialSelection,
            metrics: metrics
        )
        session.onPreviewChanged = { [weak model] previewAreas in
            model?.updateWidgetOverlayPreview(previewAreas)
        }
        session.onToggleHideOtherApps = { [weak self] hide in
            self?.applyOtherAppsVisibility(hidden: hide)
        }
        session.onCommit = { [weak self] _, _ in
            self?.dismiss(commit: true, restoreWindows: true)
        }
        session.onCancel = { [weak self] in
            self?.dismiss(commit: false, restoreWindows: true)
        }
        self.session = session

        model.beginWidgetOverlayPreview(session.areas)

        let window = WidgetOverlayWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false,
            screen: screen
        )
        window.title = "Arrange Widget Rain Areas"
        window.setFrame(screen.frame, display: false)
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.isRestorable = false
        window.animationBehavior = .none
        window.onKeyDown = { [weak self, weak session] event in
            guard let self, let session else { return false }
            return self.handleKeyDown(event, session: session)
        }
        window.onPerformKeyEquivalent = { [weak self, weak session] event in
            guard let self, let session else { return false }
            return self.handleKeyEquivalent(event, session: session)
        }
        window.onCancelOperation = { [weak session] in
            session?.cancel()
        }

        let hostView = NSHostingView(rootView: WidgetDesktopOverlayView(session: session))
        hostView.frame = NSRect(origin: .zero, size: screen.frame.size)
        hostView.autoresizingMask = [.width, .height]
        window.contentView = hostView
        overlayWindow = window

        installFlagsMonitor()
        installScreenObserver()

        window.makeKeyAndOrderFront(nil)
        hideOwnAppWindows()
        applyOtherAppsVisibility(hidden: true)

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)

        if session.areas.isEmpty {
            session.showStatus("Drag anywhere to draw a widget area, or click Detect Widgets")
        }
    }

    func dismiss(commit: Bool, restoreWindows: Bool = true) {
        guard isPresented else { return }
        isPresented = false

        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }

        let committedAreas = session?.areas ?? []
        let finalSelection = commit ? session?.selectedIndex : nil
        let finishHandler = onFinishSelection
        onFinishSelection = nil

        if let window = overlayWindow {
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
        overlayWindow = nil
        session = nil
        NSCursor.arrow.set()

        if let model = activeModel {
            model.onStopWidgetOverlay = nil
            if commit {
                model.commitWidgetOverlayPreview(committedAreas)
            } else {
                model.cancelWidgetOverlayPreview()
            }
        }
        activeModel = nil

        restoreOtherApps()

        if restoreWindows {
            restoreOwnAppWindows()
            NSApp.activate(ignoringOtherApps: true)
            SettingsWindowCoordinator.shared.bringToFrontIfVisible()
            DispatchQueue.main.async {
                SettingsWindowCoordinator.shared.bringToFrontIfVisible()
            }
            finishHandler?(finalSelection)
        } else {
            hiddenAppWindows.removeAll()
        }
    }

    // MARK: - Window & App Visibility Management

    private func hideOwnAppWindows() {
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        hiddenAppWindows = NSApp.windows.filter { window in
            window.isVisible
                && window !== overlayWindow
                && window.level.rawValue > desktopLevel + 2
                && (window.canBecomeMain || SettingsWindowCoordinator.shared.isSettingsWindow(window))
        }
        for window in hiddenAppWindows {
            window.orderOut(nil)
        }
    }

    private func restoreOwnAppWindows() {
        let toRestore = hiddenAppWindows
        hiddenAppWindows.removeAll()
        for window in toRestore {
            window.orderFront(nil)
        }
    }

    private func applyOtherAppsVisibility(hidden: Bool) {
        if hidden {
            guard hiddenOtherApps.isEmpty else { return }
            let myPID = ProcessInfo.processInfo.processIdentifier
            let desktopPIDs = DesktopWidgetDetector.desktopLevelOwnerPIDs()
            let candidates = NSWorkspace.shared.runningApplications.filter { app in
                app.activationPolicy == .regular
                    && app.processIdentifier != myPID
                    && !app.isHidden
                    && !app.isTerminated
                    && !desktopPIDs.contains(app.processIdentifier)
            }
            var newlyHidden: [NSRunningApplication] = []
            for app in candidates {
                if app.hide() {
                    newlyHidden.append(app)
                }
            }
            hiddenOtherApps = newlyHidden
            NSApp.activate(ignoringOtherApps: true)
            overlayWindow?.makeKeyAndOrderFront(nil)
        } else {
            restoreOtherApps()
            NSApp.activate(ignoringOtherApps: true)
            overlayWindow?.makeKeyAndOrderFront(nil)
        }
    }

    private func restoreOtherApps() {
        let toUnhide = hiddenOtherApps
        hiddenOtherApps.removeAll()
        for app in toUnhide where !app.isTerminated {
            _ = app.unhide()
        }
    }

    // MARK: - Event & Screen Monitors

    private func installFlagsMonitor() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
            guard let self, let window = self.overlayWindow, window.isKeyWindow, let session = self.session else {
                return event
            }
            let optionDown = event.modifierFlags.contains(.option)
            if session.isOptionBypassingSnap != optionDown {
                session.isOptionBypassingSnap = optionDown
            }
            return event
        }
    }

    private func handleKeyEquivalent(_ event: NSEvent, session: WidgetDesktopOverlaySession) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 53 && flags.isEmpty {
            session.cancel()
            return true
        }
        if flags.contains(.command) {
            if chars == "z" {
                if flags.contains(.shift) { session.redo() } else { session.undo() }
                return true
            }
            if chars == "d" {
                session.duplicateSelected()
                return true
            }
        }
        return false
    }

    private func handleKeyDown(_ event: NSEvent, session: WidgetDesktopOverlaySession) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if handleKeyEquivalent(event, session: session) {
            return true
        }
        // Return / Keypad Enter -> Done
        if event.keyCode == 36 || event.keyCode == 76 {
            session.commit()
            return true
        }
        // Delete / Forward Delete -> Remove selected area
        if event.keyCode == 51 || event.keyCode == 117 {
            if session.selectedIndex != nil {
                session.deleteSelected()
                return true
            }
            return false
        }
        // Tab / Shift-Tab -> Cycle selected area
        if event.keyCode == 48 {
            session.cycleSelection(forward: !flags.contains(.shift))
            return true
        }
        // Arrow keys -> Nudge selected area (1 pt, or 10 pt with Shift)
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: // Left
            session.nudgeSelected(dx: -step, dy: 0); return true
        case 124: // Right
            session.nudgeSelected(dx: step, dy: 0); return true
        case 125: // Down
            session.nudgeSelected(dx: 0, dy: step); return true
        case 126: // Up
            session.nudgeSelected(dx: 0, dy: -step); return true
        default:
            return false
        }
    }

    private func installScreenObserver() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let window = self.overlayWindow, let screen = NSScreen.screens.first else { return }
                window.setFrame(screen.frame, display: true)
                self.session?.metrics = Self.metrics(for: screen)
            }
        }
    }

    private static func metrics(for screen: NSScreen) -> WidgetCanvasMetrics {
        WidgetCanvasMetrics(
            logicalSize: screen.frame.size,
            menuBarHeight: max(0, screen.frame.maxY - screen.visibleFrame.maxY),
            bottomInset: max(0, screen.visibleFrame.minY - screen.frame.minY)
        )
    }
}

// MARK: - Full-Screen Interactive Overlay View

struct WidgetDesktopOverlayView: View {
    @Bindable var session: WidgetDesktopOverlaySession
    @State private var hoveredHUDTooltip: String?

    private static let coordinateSpaceName = "widgetDesktopOverlayCanvas"

    var body: some View {
        let size = session.metrics.logicalSize
        ZStack(alignment: .topLeading) {
            // Subtle interactive backdrop that catches empty-space clicks & rubber-band draws.
            Color.black.opacity(0.05)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
                        .onChanged { value in
                            if session.activeInteraction != .drawing {
                                session.beginDraw(at: value.startLocation)
                            }
                            session.updateDraw(to: value.location)
                        }
                        .onEnded { _ in
                            session.endDraw()
                        }
                )
                .onHover { hovering in
                    if hovering { NSCursor.crosshair.set() }
                }

            // Live magnetic alignment guides
            ForEach(Array(session.activeGuides.enumerated()), id: \.offset) { _, guide in
                alignmentGuideLine(guide)
                    .allowsHitTesting(false)
            }

            // Existing widget rain areas
            ForEach(Array(session.areas.enumerated()), id: \.offset) { index, area in
                let isSelected = session.selectedIndex == index
                OverlayWidgetAreaBox(
                    index: index,
                    area: area,
                    isSelected: isSelected,
                    metrics: session.metrics,
                    coordinateSpaceName: Self.coordinateSpaceName,
                    isInteracting: isInteracting(with: index),
                    onSelect: { session.selectedIndex = index },
                    onBeginDrag: { handle in session.beginAreaDrag(index: index, handle: handle) },
                    onUpdateDrag: { handle, delta in session.updateAreaDrag(index: index, handle: handle, delta: delta) },
                    onEndDrag: { session.endAreaDrag() }
                )
                .zIndex(isSelected ? 10 : 1)
            }

            // Rubber-band draft area while drawing
            if let draft = session.draftDrawArea {
                let rect = WidgetAreaEditorGeometry.logicalRect(for: draft, in: session.metrics)
                let radius = min(CGFloat(draft.cornerRadius), WidgetAreaEditorGeometry.effectiveMaxCornerRadius(forLogicalRect: rect))
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color.cyan.opacity(0.16))
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(Color.cyan, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        )
                    DimensionBadge(rect: rect, cornerRadius: draft.cornerRadius)
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
                .zIndex(15)
            }

            // Quick-action bar anchored near the selected area (hidden during active drag/resize)
            if let selectedIndex = session.selectedIndex,
               session.areas.indices.contains(selectedIndex),
               session.activeInteraction == nil {
                SelectedQuickActionBar(
                    area: session.areas[selectedIndex],
                    metrics: session.metrics,
                    screenSize: size,
                    canDuplicate: session.canAddMore,
                    onToggleEnabled: session.toggleSelectedEnabled,
                    onDuplicate: session.duplicateSelected,
                    onDelete: session.deleteSelected
                )
                .zIndex(20)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: Self.coordinateSpaceName)
        .overlay(alignment: .bottom) {
            let bannerText = hoveredHUDTooltip ?? session.statusMessage
            VStack(spacing: 10) {
                if let bannerText {
                    Text(bannerText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .modifier(OverlayGlassPillModifier())
                        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }

                OverlayHUDToolbar(session: session, hoveredTooltip: $hoveredHUDTooltip)
            }
            .padding(.bottom, max(20, session.metrics.bottomContentMargin + 12))
            .animation(.easeOut(duration: 0.14), value: bannerText)
        }
        .ignoresSafeArea()
    }

    private func isInteracting(with index: Int) -> Bool {
        switch session.activeInteraction {
        case .moving(index), .resizing(index, _), .adjustingCornerRadius(index):
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private func alignmentGuideLine(_ guide: WidgetAlignmentGuide) -> some View {
        Path { path in
            switch guide.orientation {
            case .vertical:
                path.move(to: CGPoint(x: guide.position, y: guide.start))
                path.addLine(to: CGPoint(x: guide.position, y: guide.end))
            case .horizontal:
                path.move(to: CGPoint(x: guide.start, y: guide.position))
                path.addLine(to: CGPoint(x: guide.end, y: guide.position))
            }
        }
        .stroke(Color.yellow.opacity(0.92), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        .shadow(color: .black.opacity(0.45), radius: 1)
    }
}

// MARK: - Selected Area Quick Action Bar

private struct SelectedQuickActionBar: View {
    let area: WidgetRainArea
    let metrics: WidgetCanvasMetrics
    let screenSize: CGSize
    let canDuplicate: Bool
    let onToggleEnabled: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @State private var hoveredTooltip: String?

    var body: some View {
        let rect = WidgetAreaEditorGeometry.logicalRect(for: area, in: metrics)
        let preferBelow = (rect.maxY + 46) < (screenSize.height - metrics.bottomContentMargin - 76)
        let barY = preferBelow
            ? min(screenSize.height - 40, rect.maxY + 24)
            : max(metrics.topContentMargin + 20, rect.minY - 24)
        let barX = min(screenSize.width - 96, max(96, rect.midX))
        let tooltipY = preferBelow
            ? min(screenSize.height - 18, barY + 34)
            : max(metrics.topContentMargin + 16, barY - 34)
        let tooltipX = min(screenSize.width - 130, max(130, barX))

        ZStack(alignment: .topLeading) {
            HStack(spacing: 4) {
                QuickActionIconButton(
                    systemImage: area.enabled ? "drop.fill" : "drop",
                    tint: area.enabled ? .cyan : .secondary,
                    weight: .semibold,
                    tooltip: area.enabled ? "Rain Bounce: On (click to disable)" : "Rain Bounce: Off (click to enable)",
                    isDisabled: false,
                    hoveredTooltip: $hoveredTooltip,
                    action: onToggleEnabled
                )

                Divider().frame(height: 14)

                QuickActionIconButton(
                    systemImage: "plus.square.on.square",
                    tint: .primary,
                    weight: .medium,
                    tooltip: "Duplicate (⌘D)",
                    isDisabled: !canDuplicate,
                    hoveredTooltip: $hoveredTooltip,
                    action: onDuplicate
                )

                QuickActionIconButton(
                    systemImage: "trash",
                    tint: .red,
                    weight: .medium,
                    tooltip: "Remove (⌫)",
                    isDisabled: false,
                    hoveredTooltip: $hoveredTooltip,
                    action: onDelete
                )
            }
            .padding(6)
            .modifier(OverlayGlassPillModifier())
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            .onHover { hovering in
                if hovering {
                    NSCursor.arrow.set()
                } else {
                    hoveredTooltip = nil
                }
            }
            .position(x: barX, y: barY)

            if let tooltip = hoveredTooltip {
                Text(tooltip)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .modifier(OverlayGlassPillModifier())
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                    .allowsHitTesting(false)
                    .position(x: tooltipX, y: tooltipY)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hoveredTooltip)
    }
}

private struct QuickActionIconButton: View {
    let systemImage: String
    let tint: Color
    let weight: Font.Weight
    let tooltip: String
    let isDisabled: Bool
    @Binding var hoveredTooltip: String?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: weight))
                .foregroundStyle(isDisabled ? tint.opacity(0.35) : tint)
                .frame(width: 26, height: 24)
                .background(
                    Circle().fill(isHovered && !isDisabled ? Color.primary.opacity(0.14) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                NSCursor.arrow.set()
                hoveredTooltip = tooltip
            } else if hoveredTooltip == tooltip {
                hoveredTooltip = nil
            }
        }
        .onChange(of: tooltip) { _, newTooltip in
            if isHovered {
                hoveredTooltip = newTooltip
            }
        }
    }
}

// MARK: - Interactive Widget Box & Handles

private struct OverlayWidgetAreaBox: View {
    let index: Int
    let area: WidgetRainArea
    let isSelected: Bool
    let metrics: WidgetCanvasMetrics
    let coordinateSpaceName: String
    let isInteracting: Bool
    let onSelect: () -> Void
    let onBeginDrag: (WidgetDragHandle) -> Void
    let onUpdateDrag: (WidgetDragHandle, CGSize) -> Void
    let onEndDrag: () -> Void

    @State private var activeMoveDrag = false
    @State private var hasMovedDuringDrag = false
    @State private var activeHandle: WidgetDragHandle?

    var body: some View {
        let rect = WidgetAreaEditorGeometry.logicalRect(for: area, in: metrics)
        let maxR = WidgetAreaEditorGeometry.effectiveMaxCornerRadius(forLogicalRect: rect)
        let cornerRadius = min(maxR, CGFloat(area.cornerRadius))
        let accent: Color = area.enabled ? .cyan : .gray

        ZStack(alignment: .topLeading) {
            // Area body (draggable to move)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(accent.opacity(isSelected ? 0.16 : 0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            accent.opacity(isSelected ? 0.98 : 0.65),
                            style: area.enabled
                                ? StrokeStyle(lineWidth: isSelected ? 2.25 : 1.5)
                                : StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                        )
                )
                .overlay(alignment: .top) {
                    // Subtle top-edge highlight showing the rain-bounce lip.
                    if area.enabled {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(isSelected ? 0.92 : 0.55))
                            .frame(width: max(8, rect.width - cornerRadius * 2), height: 2.5)
                            .shadow(color: Color.cyan.opacity(0.8), radius: 4)
                            .padding(.top, 0.5)
                            .allowsHitTesting(false)
                    }
                }
                .overlay {
                    VStack(spacing: 4) {
                        Text("Widget \(index + 1)")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55), in: Capsule(style: .continuous))

                        if isInteracting {
                            DimensionBadge(rect: rect, cornerRadius: area.cornerRadius)
                        }
                    }
                    .allowsHitTesting(false)
                }
                .frame(width: rect.width, height: rect.height)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .onHover { hovering in
                    if hovering {
                        (activeMoveDrag ? NSCursor.closedHand : NSCursor.openHand).set()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                        .onChanged { value in
                            if !activeMoveDrag {
                                activeMoveDrag = true
                                hasMovedDuringDrag = false
                                NSCursor.closedHand.set()
                                onBeginDrag(.move)
                            }
                            let delta = CGSize(
                                width: value.location.x - value.startLocation.x,
                                height: value.location.y - value.startLocation.y
                            )
                            if !hasMovedDuringDrag && hypot(delta.width, delta.height) >= 2 {
                                hasMovedDuringDrag = true
                            }
                            if hasMovedDuringDrag {
                                onUpdateDrag(.move, delta)
                            }
                        }
                        .onEnded { _ in
                            activeMoveDrag = false
                            hasMovedDuringDrag = false
                            NSCursor.openHand.set()
                            onEndDrag()
                        }
                )
                .position(x: rect.midX, y: rect.midY)

            if isSelected {
                // 8 resize handles (4 corners + 4 mid-edges)
                ForEach(WidgetDragHandle.resizeHandles, id: \.self) { handle in
                    resizeHandleView(handle, in: rect)
                }

                // Interactive corner-radius handle inset inside top-left corner
                if min(rect.width, rect.height) >= 56 {
                    let pt = WidgetAreaEditorGeometry.cornerRadiusHandlePoint(for: area, in: metrics)
                    cornerRadiusHandleView(at: pt)
                }
            }
        }
    }

    private func resizeHandleView(_ handle: WidgetDragHandle, in rect: CGRect) -> some View {
        let point = handlePosition(handle, in: rect)
        let isCorner = handle == .topLeft || handle == .topRight || handle == .bottomLeft || handle == .bottomRight
        return ZStack {
            if isCorner {
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.cyan, lineWidth: 2))
                    .frame(width: 11, height: 11)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            } else {
                let isHorizontalEdge = handle == .top || handle == .bottom
                Capsule(style: .continuous)
                    .fill(Color.white)
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.cyan, lineWidth: 1.5))
                    .frame(width: isHorizontalEdge ? 22 : 7, height: isHorizontalEdge ? 7 : 22)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            }
        }
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                Self.cursor(for: handle).set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                .onChanged { value in
                    if activeHandle != handle {
                        activeHandle = handle
                        onBeginDrag(handle)
                    }
                    let delta = CGSize(
                        width: value.location.x - value.startLocation.x,
                        height: value.location.y - value.startLocation.y
                    )
                    onUpdateDrag(handle, delta)
                }
                .onEnded { _ in
                    activeHandle = nil
                    onEndDrag()
                }
        )
        .position(point)
    }

    private func cornerRadiusHandleView(at point: CGPoint) -> some View {
        Circle()
            .fill(Color.orange)
            .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
            .frame(width: 11, height: 11)
            .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
            .frame(width: 24, height: 24)
            .contentShape(Circle())
            .help("Drag to adjust corner radius (\(Int(area.cornerRadius.rounded())) pt)")
            .onHover { hovering in
                if hovering { NSCursor.pointingHand.set() }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                    .onChanged { value in
                        if activeHandle != .cornerRadius {
                            activeHandle = .cornerRadius
                            onBeginDrag(.cornerRadius)
                        }
                        let delta = CGSize(
                            width: value.location.x - value.startLocation.x,
                            height: value.location.y - value.startLocation.y
                        )
                        onUpdateDrag(.cornerRadius, delta)
                    }
                    .onEnded { _ in
                        activeHandle = nil
                        onEndDrag()
                    }
            )
            .position(point)
    }

    private func handlePosition(_ handle: WidgetDragHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        case .move, .cornerRadius: CGPoint(x: rect.midX, y: rect.midY)
        }
    }

    private static func cursor(for handle: WidgetDragHandle) -> NSCursor {
        switch handle {
        case .left, .right:
            return .resizeLeftRight
        case .top, .bottom:
            return .resizeUpDown
        case .topLeft:
            if #available(macOS 15.0, *) { return .frameResize(position: .topLeft, directions: .all) }
            return .crosshair
        case .topRight:
            if #available(macOS 15.0, *) { return .frameResize(position: .topRight, directions: .all) }
            return .crosshair
        case .bottomLeft:
            if #available(macOS 15.0, *) { return .frameResize(position: .bottomLeft, directions: .all) }
            return .crosshair
        case .bottomRight:
            if #available(macOS 15.0, *) { return .frameResize(position: .bottomRight, directions: .all) }
            return .crosshair
        case .move:
            return .openHand
        case .cornerRadius:
            return .pointingHand
        }
    }
}

private struct DimensionBadge: View {
    let rect: CGRect
    let cornerRadius: Float

    var body: some View {
        Text("\(Int(rect.width.rounded())) × \(Int(rect.height.rounded())) · r\(Int(cornerRadius.rounded()))")
            .font(.system(size: 11.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.62), in: Capsule(style: .continuous))
    }
}

// MARK: - Floating Liquid Glass HUD Toolbar

private struct OverlayHUDToolbar: View {
    @Bindable var session: WidgetDesktopOverlaySession
    @Binding var hoveredTooltip: String?

    var body: some View {
        HStack(spacing: 8) {
            // Detect Widgets (instant click when empty; clear choice menu when areas exist)
            if session.areas.isEmpty {
                Button {
                    session.detectWidgets(replaceExisting: true)
                } label: {
                    Label("Detect Widgets", systemImage: "viewfinder")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .help("Automatically detect native macOS desktop widgets")
            } else {
                Menu {
                    Button {
                        session.detectWidgets(replaceExisting: false)
                    } label: {
                        Label("Add Missing Widgets", systemImage: "plus.square")
                    }
                    Button {
                        session.detectWidgets(replaceExisting: true)
                    } label: {
                        Label("Replace All with Detected", systemImage: "viewfinder")
                    }
                } label: {
                    Label("Detect", systemImage: "viewfinder")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Color.primary.opacity(0.09), in: Capsule(style: .continuous))
                .help("Detect native macOS desktop widgets")
            }

            // Add Preset Menu
            Menu {
                ForEach(WidgetPresetSize.allCases) { preset in
                    Button {
                        session.addPreset(preset)
                    } label: {
                        Label("\(preset.title) (\(preset.dimensionLabel))", systemImage: preset.systemImage)
                    }
                }
            } label: {
                Label("Add", systemImage: "plus")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Color.primary.opacity(0.09), in: Capsule(style: .continuous))
            .disabled(!session.canAddMore)
            .help("Add a standard macOS widget size preset (or drag anywhere on the desktop to draw)")

            Divider().frame(height: 16)

            // Undo / Redo
            HUDIconButton(
                systemImage: "arrow.uturn.backward",
                tooltip: "Undo (⌘Z)",
                isActive: false,
                isDisabled: !session.canUndo,
                hoveredTooltip: $hoveredTooltip,
                action: session.undo
            )

            HUDIconButton(
                systemImage: "arrow.uturn.forward",
                tooltip: "Redo (⇧⌘Z)",
                isActive: false,
                isDisabled: !session.canRedo,
                hoveredTooltip: $hoveredTooltip,
                action: session.redo
            )

            Divider().frame(height: 16)

            // Magnetic Snap Toggle
            HUDIconButton(
                systemImage: "grid",
                tooltip: session.effectiveSnapEnabled
                    ? "Snap to Grid & Widgets: On (hold ⌥ to bypass)"
                    : "Snap to Grid & Widgets: Off",
                isActive: session.effectiveSnapEnabled,
                isDisabled: false,
                hoveredTooltip: $hoveredTooltip
            ) {
                session.snapEnabled.toggle()
            }

            // Hide / Show Other Apps Toggle
            HUDIconButton(
                systemImage: "macwindow",
                tooltip: session.hidingOtherApps
                    ? "Other App Windows Hidden (click to show)"
                    : "Hide Other App Windows",
                isActive: session.hidingOtherApps,
                isDisabled: false,
                hoveredTooltip: $hoveredTooltip
            ) {
                session.setHidingOtherApps(!session.hidingOtherApps)
            }

            Text("\(session.areas.count)/\(WidgetRainArea.maximumCount)")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            Divider().frame(height: 16)

            Button("Cancel", action: session.cancel)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .help("Discard changes (Esc)")

            Button("Done", action: session.commit)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .help("Save widget areas (Return)")
        }
        .padding(8)
        .modifier(OverlayGlassPillModifier())
        .shadow(color: .black.opacity(0.28), radius: 16, y: 6)
        .onHover { hovering in
            if hovering {
                NSCursor.arrow.set()
            } else {
                hoveredTooltip = nil
            }
        }
    }
}

private struct HUDIconButton: View {
    let systemImage: String
    let tooltip: String
    let isActive: Bool
    let isDisabled: Bool
    @Binding var hoveredTooltip: String?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: 26, height: 26)
                .background(Circle().fill(backgroundColor))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                NSCursor.arrow.set()
                hoveredTooltip = tooltip
            } else if hoveredTooltip == tooltip {
                hoveredTooltip = nil
            }
        }
        .onChange(of: tooltip) { _, newTooltip in
            if isHovered {
                hoveredTooltip = newTooltip
            }
        }
    }

    private var foregroundColor: Color {
        if isDisabled {
            return Color.primary.opacity(0.32)
        }
        if isActive {
            return .white
        }
        return Color.primary.opacity(isHovered ? 1.0 : 0.85)
    }

    private var backgroundColor: Color {
        if isActive {
            return isHovered ? Color.accentColor.opacity(0.88) : Color.accentColor
        }
        if isDisabled {
            return Color.clear
        }
        return Color.primary.opacity(isHovered ? 0.18 : 0.09)
    }
}

private struct OverlayGlassPillModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule(style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                )
        }
    }
}
