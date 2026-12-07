import AppKit
import SwiftUI
import WeatherCore

/// Manages the macOS menu bar status item, left-click / hover-triggered floating weather
/// capsule panel, and separate right-click context menu.
@MainActor
final class WeatherMenuBarController: NSObject, NSMenuDelegate {
    private static let hoverCloseGraceDelay: TimeInterval = 0.24

    private let model: AppModel
    private let openSettingsHandler: @MainActor () -> Void
    private let openMainWindowHandler: @MainActor () -> Void
    private let checkForUpdatesHandler: @MainActor () -> Void
    private let quitHandler: @MainActor () -> Void

    private var statusItem: NSStatusItem?
    private var buttonTrackingArea: NSTrackingArea?
    private var panel: WeatherWidgetPanel?
    private var containerView: WeatherPillContainerView?
    private var hostingView: NSHostingView<WeatherMenuView>?
    private var contextMenuPanel: WeatherWidgetPanel?
    private var contextMenuContainerView: WeatherPillContainerView?
    private var contextMenuHostingView: NSHostingView<WeatherContextMenuView>?
    private var activeContextMenu: NSMenu?

    private var interaction: HoverPopoverInteraction
    private var hoverOpenGeneration: UInt64 = 0
    private var hoverCloseGeneration: UInt64 = 0
    private var pendingOpenWork: DispatchWorkItem?
    private var pendingCloseWork: DispatchWorkItem?

    struct StatusButtonState: Equatable {
        let symbolName: String
        let tempText: String?
        let isStale: Bool
        let pendingUpdateVersion: String?
        let accessibilityLabel: String
        let toolTip: String?
    }

    private var menuBarUpdateScheduled = false
    private var lastStatusButtonState: StatusButtonState?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var workspaceObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isPanelOpen = false
    private var isContextMenuOpen = false
    private var transitionGeneration = 0
    private var contextMenuTransitionGeneration = 0
    private var dismissMonitorGeneration = 0
    private var lastOpeningEventTimestamp: TimeInterval?
    private var currentPillSize = NSSize(width: 320, height: 78)
    private var currentContextMenuSize = NSSize(width: 192, height: 112)

    /// Transparent breathing room around the capsule inside the borderless panel so
    /// native spring scale/overshoot animations never clip at the window bounds.
    private static let stageInsets = NSEdgeInsets(top: 10, left: 24, bottom: 24, right: 24)

    init(
        model: AppModel,
        openSettings: @escaping @MainActor () -> Void,
        openMainWindow: @escaping @MainActor () -> Void,
        checkForUpdates: (@MainActor () -> Void)? = nil,
        quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.model = model
        self.openSettingsHandler = openSettings
        self.openMainWindowHandler = openMainWindow
        self.checkForUpdatesHandler = checkForUpdates ?? { [weak model] in model?.checkForUpdates() }
        self.quitHandler = quit
        self.interaction = HoverPopoverInteraction(
            isEnabled: model.openOnHover,
            openDelay: model.hoverOpenDelay
        )
        super.init()
    }

    func start() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.sendAction(on: [.leftMouseUp, .rightMouseDown])
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            button.addTrackingArea(area)
            buttonTrackingArea = area
        }
        statusItem = item
        updateStatusButton()
        observeModel()
    }

    func stop() {
        cancelPendingOpen()
        cancelPendingClose()
        closePanel(animated: false)
        closeContextMenu(animated: false)
        model.onMenuBarStateChanged = nil
        model.onHoverPreferenceChanged = nil
        menuBarUpdateScheduled = false
        lastStatusButtonState = nil
        if let button = statusItem?.button, let area = buttonTrackingArea {
            button.removeTrackingArea(area)
        }
        buttonTrackingArea = nil
        if let statusItem {
            statusItem.menu = nil
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        activeContextMenu = nil
        panel?.close()
        panel = nil
        containerView = nil
        hostingView = nil
        contextMenuPanel?.close()
        contextMenuPanel = nil
        contextMenuContainerView = nil
        contextMenuHostingView = nil
    }

    // MARK: - Click & Hover Routing

    enum StatusButtonClickKind: Equatable {
        case primary
        case secondary
        case ignore
    }

    /// Classifies status-button action events. With `sendAction(on: [.leftMouseUp, .rightMouseDown])`,
    /// AppKit can deliver a trailing `.rightMouseUp` action after `.rightMouseDown` when the handler
    /// does not block in a modal `NSMenu` loop; ignore `.rightMouseUp` so releasing the button never
    /// immediately dismisses the popup that `.rightMouseDown` just opened.
    static func classifyStatusButtonClick(
        type: NSEvent.EventType?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> StatusButtonClickKind {
        switch type {
        case .rightMouseUp:
            return .ignore
        case .rightMouseDown:
            return .secondary
        case .leftMouseDown, .leftMouseUp:
            return modifierFlags.contains(.control) ? .secondary : .primary
        default:
            return .primary
        }
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let kind = Self.classifyStatusButtonClick(
            type: event?.type,
            modifierFlags: event?.modifierFlags ?? []
        )

        switch kind {
        case .ignore:
            return
        case .secondary:
            cancelPendingOpen()
            cancelPendingClose()
            if isContextMenuOpen {
                if let timestamp = event?.timestamp, timestamp == lastOpeningEventTimestamp {
                    return
                }
                closeContextMenu(animated: true)
                closePanel(animated: true)
            } else {
                closePanel(animated: false)
                presentContextMenu()
            }
        case .primary:
            if isContextMenuOpen {
                closeContextMenu(animated: false)
            }
            execute(interaction.statusItemClicked())
        }
    }

    @objc(mouseEntered:)
    func mouseEntered(with event: NSEvent) {
        guard activeContextMenu == nil, !isContextMenuOpen else { return }
        execute(interaction.statusItemEntered())
    }

    @objc(mouseExited:)
    func mouseExited(with event: NSEvent) {
        execute(interaction.statusItemExited())
    }

    func togglePanel() {
        execute(interaction.statusItemClicked())
    }

    private func execute(_ actions: [HoverPopoverInteraction.Action]) {
        for action in actions {
            switch action {
            case .cancelOpen:
                cancelPendingOpen()
            case .cancelClose:
                cancelPendingClose()
            case .scheduleOpen:
                scheduleHoverOpen()
            case .scheduleClose:
                scheduleHoverClose()
            case .open:
                openPanel()
            case .close:
                closePanel(animated: true)
            }
        }
    }

    private func cancelPendingOpen() {
        hoverOpenGeneration &+= 1
        pendingOpenWork?.cancel()
        pendingOpenWork = nil
    }

    private func cancelPendingClose() {
        hoverCloseGeneration &+= 1
        pendingCloseWork?.cancel()
        pendingCloseWork = nil
    }

    private func scheduleHoverOpen() {
        cancelPendingOpen()
        let generation = hoverOpenGeneration
        let delay = interaction.openDelay
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hoverOpenGeneration == generation else { return }
                self.pendingOpenWork = nil
                self.execute(self.interaction.openTimerFired())
            }
        }
        pendingOpenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleHoverClose() {
        cancelPendingClose()
        let generation = hoverCloseGeneration
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hoverCloseGeneration == generation else { return }
                self.pendingCloseWork = nil
                self.execute(self.interaction.closeTimerFired())
            }
        }
        pendingCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverCloseGraceDelay, execute: work)
    }

    // MARK: - Right-Click Context Menu

    /// Builds the dedicated right-click menu with Open Settings, Remove/Resume Wallpaper, Check for Updates, and Quit App.
    func makeContextMenu(
        wallpaperActive: Bool? = nil,
        canResumeWallpaper: Bool? = nil
    ) -> NSMenu {
        let isWallpaperActive = wallpaperActive ?? model.wallpaperActive
        let canResume = canResumeWallpaper ?? (model.preferences.wallpaperSource != .live || model.canApplyLive)

        let menu = NSMenu()
        menu.autoenablesItems = false

        let settingsItem = NSMenuItem(
            title: "Open Settings",
            action: #selector(handleOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        let wallpaperItem: NSMenuItem
        if isWallpaperActive {
            wallpaperItem = NSMenuItem(
                title: "Remove Wallpaper",
                action: #selector(handleWallpaperToggle),
                keyEquivalent: ""
            )
            wallpaperItem.isEnabled = true
        } else {
            wallpaperItem = NSMenuItem(
                title: "Resume Wallpaper",
                action: #selector(handleWallpaperToggle),
                keyEquivalent: ""
            )
            wallpaperItem.isEnabled = canResume
        }
        wallpaperItem.target = self
        menu.addItem(wallpaperItem)

        let updatesTitle = model.pendingBackgroundUpdateVersion.map { "Install Update (v\($0))…" } ?? "Check for Updates…"
        let updatesItem = NSMenuItem(
            title: updatesTitle,
            action: #selector(handleCheckForUpdates),
            keyEquivalent: ""
        )
        updatesItem.isEnabled = !(model.updater.isUpdaterActive && !model.updater.canCheckForUpdates)
        updatesItem.target = self
        menu.addItem(updatesItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit App",
            action: #selector(handleQuitApp),
            keyEquivalent: ""
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private func ensureContextMenuPanel() -> WeatherWidgetPanel {
        if let contextMenuPanel { return contextMenuPanel }

        let rootView = WeatherContextMenuView(
            model: model,
            onOpenSettings: { [weak self] in self?.handleOpenSettings() },
            onToggleWallpaper: { [weak self] in
                self?.closeContextMenu(animated: true)
                self?.handleWallpaperToggle()
            },
            onCheckForUpdates: { [weak self] in self?.handleCheckForUpdates() },
            onQuitApp: { [weak self] in self?.handleQuitApp() }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [.intrinsicContentSize]

        let container = WeatherPillContainerView(
            hostedView: hosting,
            stageInsets: Self.stageInsets,
            cornerStyle: .roundedRect(16),
            onMouseEntered: nil,
            onMouseExited: nil
        )
        let newPanel = WeatherWidgetPanel(
            contentRect: NSRect(x: 0, y: 0, width: 268, height: 146),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.level = .popUpMenu
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        newPanel.hidesOnDeactivate = false
        newPanel.isMovable = false
        newPanel.isRestorable = false
        newPanel.isReleasedWhenClosed = false
        newPanel.allowsToolTipsWhenApplicationIsInactive = true
        newPanel.acceptsMouseMovedEvents = true
        newPanel.contentView = container
        newPanel.onSecondaryClick = { [weak self] in
            self?.closeContextMenu(animated: true)
        }

        contextMenuHostingView = hosting
        contextMenuContainerView = container
        contextMenuPanel = newPanel
        return newPanel
    }

    private func presentContextMenu() {
        guard !isContextMenuOpen, let button = statusItem?.button else { return }
        let menuPanel = ensureContextMenuPanel()
        positionContextMenuPanel(menuPanel, relativeTo: button)

        contextMenuTransitionGeneration += 1
        lastOpeningEventTimestamp = NSApp.currentEvent?.timestamp
        isContextMenuOpen = true
        syncButtonHighlight()
        syncDismissMonitors(deferInstall: true)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        menuPanel.alphaValue = 1
        menuPanel.orderFrontRegardless()
        contextMenuContainerView?.animateIn(reduceMotion: reduceMotion)
        DispatchQueue.main.async { [weak self] in
            self?.syncButtonHighlight()
        }
    }

    func closeContextMenu(animated: Bool) {
        guard isContextMenuOpen else { return }
        isContextMenuOpen = false
        contextMenuTransitionGeneration += 1
        let generation = contextMenuTransitionGeneration
        syncDismissMonitors()
        syncButtonHighlight()

        guard let contextMenuPanel else { return }
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldAnimate, let contextMenuContainerView {
            contextMenuContainerView.animateOut { [weak self, weak contextMenuPanel, weak contextMenuContainerView] in
                Task { @MainActor in
                    guard let self,
                          self.contextMenuTransitionGeneration == generation,
                          !self.isContextMenuOpen else { return }
                    contextMenuPanel?.orderOut(nil)
                    contextMenuContainerView?.resetPresentation()
                }
            }
        } else {
            contextMenuPanel.orderOut(nil)
            contextMenuContainerView?.resetPresentation()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if statusItem?.menu === menu {
            statusItem?.menu = nil
        }
        if activeContextMenu === menu {
            activeContextMenu = nil
        }
    }

    @objc private func handleOpenSettings() {
        closePanel(animated: false)
        closeContextMenu(animated: false)
        openSettingsHandler()
    }

    @objc private func handleWallpaperToggle() {
        if model.wallpaperActive {
            model.removeWallpaper()
        } else {
            model.resumeWallpaper()
        }
    }

    @objc private func handleCheckForUpdates() {
        closePanel(animated: false)
        closeContextMenu(animated: false)
        checkForUpdatesHandler()
    }

    @objc private func handleQuitApp() {
        closePanel(animated: false)
        closeContextMenu(animated: false)
        quitHandler()
    }

    // MARK: - Floating Weather Pill Panel

    private func ensurePanel() -> WeatherWidgetPanel {
        if let panel { return panel }

        let rootView = WeatherMenuView(
            model: model,
            onOpenMainWindow: { [weak self] in
                self?.closePanel(animated: false)
                self?.openMainWindowHandler()
            },
            onCheckForUpdates: { [weak self] in
                self?.handleCheckForUpdates()
            },
            usesStandaloneSurface: false
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [.intrinsicContentSize]

        let container = WeatherPillContainerView(
            hostedView: hosting,
            stageInsets: Self.stageInsets,
            cornerStyle: .capsule,
            onMouseEntered: { [weak self] in
                guard let self else { return }
                self.execute(self.interaction.popoverEntered())
            },
            onMouseExited: { [weak self] in
                guard let self else { return }
                self.execute(self.interaction.popoverExited())
            }
        )
        let newPanel = WeatherWidgetPanel(
            contentRect: NSRect(x: 0, y: 0, width: 368, height: 112),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        // Keep system window shadow disabled so WindowServer does not draw its 1px dark
        // perimeter outline around the native Liquid Glass capsule on light backgrounds.
        newPanel.hasShadow = false
        newPanel.level = .popUpMenu
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        newPanel.hidesOnDeactivate = false
        newPanel.isMovable = false
        newPanel.isRestorable = false
        newPanel.isReleasedWhenClosed = false
        newPanel.allowsToolTipsWhenApplicationIsInactive = true
        newPanel.acceptsMouseMovedEvents = true
        newPanel.contentView = container
        newPanel.onSecondaryClick = { [weak self] in
            self?.cancelPendingOpen()
            self?.cancelPendingClose()
            self?.closePanel(animated: false)
            self?.presentContextMenu()
        }

        hostingView = hosting
        containerView = container
        panel = newPanel
        return newPanel
    }

    private func openPanel() {
        guard !isPanelOpen, let button = statusItem?.button else { return }
        if isContextMenuOpen {
            closeContextMenu(animated: false)
        }
        let panel = ensurePanel()
        positionPanel(panel, relativeTo: button)

        transitionGeneration += 1
        lastOpeningEventTimestamp = NSApp.currentEvent?.timestamp
        isPanelOpen = true
        syncButtonHighlight()
        syncDismissMonitors(deferInstall: true)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        containerView?.animateIn(reduceMotion: reduceMotion)
    }

    func closePanel(animated: Bool) {
        cancelPendingOpen()
        cancelPendingClose()
        _ = interaction.popoverDidCloseExternally()
        guard isPanelOpen else { return }
        isPanelOpen = false
        transitionGeneration += 1
        let generation = transitionGeneration
        syncDismissMonitors()
        syncButtonHighlight()

        guard let panel else { return }
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldAnimate, let containerView {
            containerView.animateOut { [weak self, weak panel, weak containerView] in
                Task { @MainActor in
                    guard let self, self.transitionGeneration == generation, !self.isPanelOpen else { return }
                    panel?.orderOut(nil)
                    containerView?.resetPresentation()
                }
            }
        } else {
            panel.orderOut(nil)
            containerView?.resetPresentation()
        }
    }

    private func syncButtonHighlight() {
        statusItem?.button?.highlight(isPanelOpen || isContextMenuOpen)
    }

    private func positionPanel(_ panel: WeatherWidgetPanel, relativeTo button: NSStatusBarButton) {
        guard let hostingView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let pillSize = NSSize(
            width: max(180, ceil(fittingSize.width)),
            height: max(78, ceil(fittingSize.height))
        )
        currentPillSize = pillSize
        positionFloatingPanel(panel, contentSize: pillSize, relativeTo: button)
        containerView?.updateMaskAndCornerRadius()
    }

    private func positionContextMenuPanel(_ panel: WeatherWidgetPanel, relativeTo button: NSStatusBarButton) {
        guard let contextMenuHostingView else { return }
        contextMenuHostingView.layoutSubtreeIfNeeded()
        let fittingSize = contextMenuHostingView.fittingSize
        let menuSize = NSSize(
            width: max(164, ceil(fittingSize.width)),
            height: max(84, ceil(fittingSize.height))
        )
        currentContextMenuSize = menuSize
        positionFloatingPanel(panel, contentSize: menuSize, relativeTo: button)
        contextMenuContainerView?.updateMaskAndCornerRadius()
    }

    private func positionFloatingPanel(
        _ panel: WeatherWidgetPanel,
        contentSize: NSSize,
        relativeTo button: NSStatusBarButton
    ) {
        let anchorRect: NSRect
        if let buttonWindow = button.window {
            let rectInWindow = button.convert(button.bounds, to: nil)
            anchorRect = buttonWindow.convertToScreen(rectInWindow)
        } else {
            let screen = NSScreen.main ?? NSScreen.screens.first
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            anchorRect = NSRect(x: visible.maxX - 80, y: visible.maxY, width: 40, height: 24)
        }

        let targetScreen = NSScreen.screens.first { $0.frame.intersects(anchorRect) }
            ?? button.window?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let origin = Self.panelOrigin(
            anchorRect: anchorRect,
            panelSize: contentSize,
            screenVisibleFrame: visibleFrame
        )
        let windowFrame = NSRect(
            x: origin.x - Self.stageInsets.left,
            y: origin.y - Self.stageInsets.bottom,
            width: contentSize.width + Self.stageInsets.left + Self.stageInsets.right,
            height: contentSize.height + Self.stageInsets.top + Self.stageInsets.bottom
        )
        panel.setFrame(windowFrame, display: true)
    }

    /// Computes a screen-clamped origin for the floating pill directly beneath the status item.
    static func panelOrigin(
        anchorRect: NSRect,
        panelSize: NSSize,
        screenVisibleFrame: NSRect,
        verticalGap: CGFloat = 6,
        edgeMargin: CGFloat = 10
    ) -> NSPoint {
        let minX = screenVisibleFrame.minX + edgeMargin
        let maxX = screenVisibleFrame.maxX - edgeMargin - panelSize.width
        let idealX = anchorRect.midX - panelSize.width / 2
        let clampedX: CGFloat
        if maxX >= minX {
            clampedX = min(max(idealX, minX), maxX)
        } else {
            clampedX = screenVisibleFrame.midX - panelSize.width / 2
        }

        let idealY = anchorRect.minY - panelSize.height - verticalGap
        let minY = screenVisibleFrame.minY + edgeMargin
        let clampedY = max(idealY, minY)

        return NSPoint(x: clampedX.rounded(), y: clampedY.rounded())
    }

    // MARK: - Dismissal Monitors

    static func shouldDismissForClick(
        at screenPoint: NSPoint,
        statusButtonFrame: NSRect?,
        panelFrame: NSRect?
    ) -> Bool {
        if let statusButtonFrame, statusButtonFrame.insetBy(dx: -2, dy: -2).contains(screenPoint) {
            return false
        }
        if let panelFrame, panelFrame.contains(screenPoint) {
            return false
        }
        return true
    }

    private func currentStatusButtonScreenFrame() -> NSRect? {
        guard let button = statusItem?.button else { return nil }
        if let buttonWindow = button.window {
            return buttonWindow.frame
        }
        return nil
    }

    private func currentVisualPillScreenFrame() -> NSRect? {
        guard isPanelOpen, let panel else { return nil }
        return NSRect(
            x: panel.frame.minX + Self.stageInsets.left,
            y: panel.frame.minY + Self.stageInsets.bottom,
            width: currentPillSize.width,
            height: currentPillSize.height
        )
    }

    private func currentVisualContextMenuScreenFrame() -> NSRect? {
        guard isContextMenuOpen, let contextMenuPanel else { return nil }
        return NSRect(
            x: contextMenuPanel.frame.minX + Self.stageInsets.left,
            y: contextMenuPanel.frame.minY + Self.stageInsets.bottom,
            width: currentContextMenuSize.width,
            height: currentContextMenuSize.height
        )
    }

    private func syncDismissMonitors(deferInstall: Bool = false) {
        dismissMonitorGeneration &+= 1
        if isPanelOpen || isContextMenuOpen {
            guard localMonitor == nil && globalMonitor == nil else { return }
            if deferInstall {
                let generation = dismissMonitorGeneration
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.dismissMonitorGeneration == generation,
                          self.isPanelOpen || self.isContextMenuOpen,
                          self.localMonitor == nil && self.globalMonitor == nil else { return }
                    self.installDismissMonitors()
                }
            } else {
                installDismissMonitors()
            }
        } else {
            lastOpeningEventTimestamp = nil
            removeDismissMonitors()
        }
    }

    private func dismissOpenPopupsForClick(at location: NSPoint) {
        let statusFrame = currentStatusButtonScreenFrame()
        if isPanelOpen && Self.shouldDismissForClick(
            at: location,
            statusButtonFrame: statusFrame,
            panelFrame: currentVisualPillScreenFrame()
        ) {
            closePanel(animated: true)
        }
        if isContextMenuOpen && Self.shouldDismissForClick(
            at: location,
            statusButtonFrame: statusFrame,
            panelFrame: currentVisualContextMenuScreenFrame()
        ) {
            closeContextMenu(animated: true)
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let location = NSEvent.mouseLocation
            let timestamp = event.timestamp
            Task { @MainActor [weak self] in
                guard let self, self.isPanelOpen || self.isContextMenuOpen else { return }
                if let opening = self.lastOpeningEventTimestamp, timestamp == opening { return }
                self.dismissOpenPopupsForClick(at: location)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.isPanelOpen || self.isContextMenuOpen else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { // Escape
                    self.closePanel(animated: true)
                    self.closeContextMenu(animated: true)
                    return nil
                }
                return event
            }
            if let opening = self.lastOpeningEventTimestamp, event.timestamp == opening {
                return event
            }
            if event.window === self.statusItem?.button?.window {
                return event
            }
            self.dismissOpenPopupsForClick(at: NSEvent.mouseLocation)
            return event
        }

        let workspace = NSWorkspace.shared.notificationCenter
        let spaceToken = workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePanel(animated: false)
                self?.closeContextMenu(animated: false)
            }
        }
        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePanel(animated: false)
                self?.closeContextMenu(animated: false)
            }
        }
        workspaceObservers = [(workspace, spaceToken), (NotificationCenter.default, screenToken)]
    }

    private func removeDismissMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        for (center, token) in workspaceObservers {
            center.removeObserver(token)
        }
        workspaceObservers = []
    }

    // MARK: - Status Item Label & Reactive Sync

    private func observeModel() {
        model.onMenuBarStateChanged = { [weak self] in
            self?.scheduleMenuBarSync()
        }
        model.onHoverPreferenceChanged = { [weak self] enabled, delay in
            guard let self else { return }
            let enabledActions = self.interaction.setEnabled(enabled)
            self.execute(enabledActions)
            let delayActions = self.interaction.setOpenDelay(delay)
            self.execute(delayActions)
        }
    }

    private func scheduleMenuBarSync() {
        guard !menuBarUpdateScheduled else { return }
        menuBarUpdateScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.menuBarUpdateScheduled = false
            self.updateStatusButton()
            if self.isPanelOpen, let panel = self.panel, let button = self.statusItem?.button {
                self.positionPanel(panel, relativeTo: button)
            }
            if self.isContextMenuOpen, let menuPanel = self.contextMenuPanel, let button = self.statusItem?.button {
                self.positionContextMenuPanel(menuPanel, relativeTo: button)
            }
        }
    }

    static func buildStatusButtonState(
        snapshot: WeatherSnapshot?,
        cityName: String?,
        isStale: Bool,
        pendingUpdateVersion: String?
    ) -> StatusButtonState {
        let symbolName = snapshot?.symbolName ?? "cloud.sun"
        let tempText = snapshot.map { WeatherFormatting.narrowTemperature($0.temperatureCelsius) }
        var accessibilityLabel: String
        if let snapshot {
            let resolvedCity = cityName ?? "Weather"
            let stale = isStale ? ", cached" : ""
            accessibilityLabel = "\(resolvedCity): \(WeatherFormatting.temperature(snapshot.temperatureCelsius)), \(snapshot.conditionDescription)\(stale)"
        } else {
            accessibilityLabel = "Weather Wallpaper"
        }
        let toolTip: String?
        if let pendingUpdateVersion {
            accessibilityLabel += ", update v\(pendingUpdateVersion) available"
            toolTip = "Update available: Weather Wallpaper v\(pendingUpdateVersion)"
        } else {
            toolTip = nil
        }

        return StatusButtonState(
            symbolName: symbolName,
            tempText: tempText,
            isStale: isStale,
            pendingUpdateVersion: pendingUpdateVersion,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip
        )
    }

    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }

        let nextState = Self.buildStatusButtonState(
            snapshot: model.snapshot,
            cityName: model.city?.name,
            isStale: model.isStale,
            pendingUpdateVersion: model.pendingBackgroundUpdateVersion
        )
        guard nextState != lastStatusButtonState else { return }
        lastStatusButtonState = nextState

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let image = NSImage(systemSymbolName: nextState.symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)
        image?.isTemplate = true
        button.image = image

        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let title = NSMutableAttributedString()
        if let tempText = nextState.tempText {
            title.append(NSAttributedString(string: " \(tempText)", attributes: [.font: font]))
            if nextState.isStale,
               let clock = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)) {
                clock.isTemplate = true
                let attachment = NSTextAttachment()
                attachment.image = clock
                attachment.bounds = NSRect(x: 0, y: -1, width: clock.size.width, height: clock.size.height)
                title.append(NSAttributedString(string: " ", attributes: [.font: font]))
                title.append(NSAttributedString(attachment: attachment))
            }
        }
        if nextState.pendingUpdateVersion != nil,
           let updateBadge = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)) {
            updateBadge.isTemplate = true
            let attachment = NSTextAttachment()
            attachment.image = updateBadge
            attachment.bounds = NSRect(x: 0, y: -1, width: updateBadge.size.width, height: updateBadge.size.height)
            title.append(NSAttributedString(string: " ", attributes: [.font: font]))
            title.append(NSAttributedString(attachment: attachment))
        }
        button.attributedTitle = title
        button.toolTip = nextState.toolTip
        button.setAccessibilityLabel(nextState.accessibilityLabel)
    }
}

// MARK: - Borderless Floating Panel & Adaptive Glass/Vibrancy Container

private final class WeatherWidgetPanel: NSPanel {
    var onSecondaryClick: (() -> Void)?

    // Keep key/main disabled so clicking neutral areas inside the pill never
    // activates the panel or shifts Liquid Glass between inactive/active themes.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func rightMouseDown(with event: NSEvent) {
        guard contentView?.hitTest(event.locationInWindow) != nil else { return }
        onSecondaryClick?()
    }
}

/// Native Liquid Glass right-click popup menu hosted inside the same spring-animated floating panel
/// as the left-click weather capsule.
struct WeatherContextMenuView: View {
    let model: AppModel
    var onOpenSettings: () -> Void
    var onToggleWallpaper: () -> Void
    var onCheckForUpdates: () -> Void = {}
    var onQuitApp: () -> Void

    private var canResumeWallpaper: Bool {
        model.preferences.wallpaperSource != .live || model.canApplyLive
    }

    private var updatesTitle: String {
        model.pendingBackgroundUpdateVersion.map { "Install Update (v\($0))…" } ?? "Check for Updates…"
    }

    private var canCheckForUpdates: Bool {
        !(model.updater.isUpdaterActive && !model.updater.canCheckForUpdates)
    }

    var body: some View {
        VStack(spacing: 2) {
            WeatherContextMenuRow(
                title: "Open Settings",
                isEnabled: true,
                action: onOpenSettings
            )

            WeatherContextMenuRow(
                title: model.wallpaperActive ? "Remove Wallpaper" : "Resume Wallpaper",
                isEnabled: model.wallpaperActive || canResumeWallpaper,
                action: onToggleWallpaper
            )

            WeatherContextMenuRow(
                title: updatesTitle,
                isEnabled: canCheckForUpdates,
                action: onCheckForUpdates
            )

            Divider()
                .padding(.horizontal, 8)
                .padding(.vertical, 3)

            WeatherContextMenuRow(
                title: "Quit App",
                isEnabled: true,
                action: onQuitApp
            )
        }
        .padding(6)
        .frame(minWidth: 164)
        .fixedSize()
    }
}

private struct WeatherContextMenuRow: View {
    let title: String
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Text(title)
                    .font(.system(size: 13, weight: .regular))
                    .lineLimit(1)
                Spacer(minLength: 10)
            }
            .foregroundStyle(isEnabled ? .primary : .tertiary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isHovered && isEnabled ? Color.primary.opacity(0.11) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// Hosts a SwiftUI menu-bar popup inside a native behind-window translucent surface
/// (pure Liquid Glass on macOS 26+, masked NSVisualEffectView on macOS 14-15),
/// inset inside a transparent stage so spring bounce animations never clip and no window outline appears.
@MainActor
private final class WeatherPillContainerView: NSView {
    enum CornerStyle: Equatable {
        case capsule
        case roundedRect(CGFloat)
    }

    private let hostedView: NSView
    private let pillWrapperView = NSView()
    private let stageInsets: NSEdgeInsets
    private let cornerStyle: CornerStyle
    private let onMouseEntered: (@MainActor () -> Void)?
    private let onMouseExited: (@MainActor () -> Void)?
    private var hoverTrackingArea: NSTrackingArea?
    private var lastMaskSize: NSSize = .zero
    private var legacyVisualEffectView: NSVisualEffectView?
    private var glassViewStorage: AnyObject?

    init(
        hostedView: NSView,
        stageInsets: NSEdgeInsets,
        cornerStyle: CornerStyle = .capsule,
        onMouseEntered: (@MainActor () -> Void)?,
        onMouseExited: (@MainActor () -> Void)?
    ) {
        self.hostedView = hostedView
        self.stageInsets = stageInsets
        self.cornerStyle = cornerStyle
        self.onMouseEntered = onMouseEntered
        self.onMouseExited = onMouseExited
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        pillWrapperView.wantsLayer = true
        pillWrapperView.layer?.backgroundColor = NSColor.clear.cgColor
        pillWrapperView.layer?.masksToBounds = false
        pillWrapperView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pillWrapperView)
        NSLayoutConstraint.activate([
            pillWrapperView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: stageInsets.left),
            pillWrapperView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -stageInsets.right),
            pillWrapperView.topAnchor.constraint(equalTo: topAnchor, constant: stageInsets.top),
            pillWrapperView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -stageInsets.bottom)
        ])

        if onMouseEntered != nil || onMouseExited != nil {
            let tracking = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            pillWrapperView.addTrackingArea(tracking)
            hoverTrackingArea = tracking
        }

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.tintColor = nil
            glass.contentView = hostedView
            glass.translatesAutoresizingMaskIntoConstraints = false
            pillWrapperView.addSubview(glass)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: pillWrapperView.leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: pillWrapperView.trailingAnchor),
                glass.topAnchor.constraint(equalTo: pillWrapperView.topAnchor),
                glass.bottomAnchor.constraint(equalTo: pillWrapperView.bottomAnchor)
            ])
            glassViewStorage = glass
        } else {
            let effect = NSVisualEffectView()
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.material = cornerStyle == .capsule ? .hudWindow : .menu
            effect.translatesAutoresizingMaskIntoConstraints = false
            pillWrapperView.addSubview(effect)
            NSLayoutConstraint.activate([
                effect.leadingAnchor.constraint(equalTo: pillWrapperView.leadingAnchor),
                effect.trailingAnchor.constraint(equalTo: pillWrapperView.trailingAnchor),
                effect.topAnchor.constraint(equalTo: pillWrapperView.topAnchor),
                effect.bottomAnchor.constraint(equalTo: pillWrapperView.bottomAnchor)
            ])

            hostedView.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(hostedView)
            NSLayoutConstraint.activate([
                hostedView.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                hostedView.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                hostedView.topAnchor.constraint(equalTo: effect.topAnchor),
                hostedView.bottomAnchor.constraint(equalTo: effect.bottomAnchor)
            ])
            legacyVisualEffectView = effect
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        onMouseEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard pillWrapperView.frame.contains(point) else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        updateMaskAndCornerRadius()
    }

    func updateMaskAndCornerRadius() {
        let size = pillWrapperView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let radius: CGFloat
        switch cornerStyle {
        case .capsule:
            radius = size.height / 2
        case let .roundedRect(fixedRadius):
            radius = min(fixedRadius, min(size.width, size.height) / 2)
        }
        if #available(macOS 26.0, *), let glass = glassViewStorage as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else if let effect = legacyVisualEffectView, lastMaskSize != size {
            lastMaskSize = size
            effect.maskImage = Self.roundedMaskImage(size: size, cornerRadius: radius)
        }
    }

    func animateIn(reduceMotion: Bool) {
        layoutSubtreeIfNeeded()
        updateMaskAndCornerRadius()
        guard let layer = pillWrapperView.layer else { return }
        layer.removeAllAnimations()
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        guard !reduceMotion else { return }

        let startTransform = topCenterTransform(scale: 0.90, translateY: 10)
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: startTransform)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1.0
        spring.stiffness = 520
        spring.damping = 28
        spring.initialVelocity = 1.5
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "pillSpringIn")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = 0.13
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "pillFadeIn")
    }

    func animateOut(completion: @escaping @Sendable () -> Void) {
        guard let layer = pillWrapperView.layer else {
            completion()
            return
        }
        let currentTransform = layer.presentation()?.transform ?? layer.transform
        let currentOpacity = layer.presentation()?.opacity ?? layer.opacity
        let endTransform = topCenterTransform(scale: 0.94, translateY: 6)

        layer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)

        layer.transform = endTransform
        layer.opacity = 0

        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.fromValue = NSValue(caTransform3D: currentTransform)
        transformAnim.toValue = NSValue(caTransform3D: endTransform)
        transformAnim.duration = 0.12
        transformAnim.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.add(transformAnim, forKey: "pillOutTransform")

        let fadeAnim = CABasicAnimation(keyPath: "opacity")
        fadeAnim.fromValue = currentOpacity
        fadeAnim.toValue = 0.0
        fadeAnim.duration = 0.11
        fadeAnim.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.add(fadeAnim, forKey: "pillOutFade")

        CATransaction.commit()
    }

    func resetPresentation() {
        guard let layer = pillWrapperView.layer else { return }
        layer.removeAllAnimations()
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
    }

    private func topCenterTransform(scale: CGFloat, translateY: CGFloat) -> CATransform3D {
        let cx = pillWrapperView.bounds.width / 2
        let cy = pillWrapperView.bounds.height
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, cx, cy + translateY, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -cx, -cy, 0)
        return transform
    }

    private static func roundedMaskImage(size: NSSize, cornerRadius: CGFloat) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            let radius = min(cornerRadius, min(rect.width, rect.height) / 2)
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
