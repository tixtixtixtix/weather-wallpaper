import AppKit
import SwiftUI
import WeatherCore

/// Manages the macOS menu bar status item, left-click / hover-triggered floating weather
/// quick-peek panel (Capsule or Control Center-style Popover), and native right-click `NSMenu`.
@MainActor
final class WeatherMenuBarController: NSObject, NSMenuDelegate {
    private static let hoverCloseGraceDelay: TimeInterval = 0.24

    private let model: AppModel
    private let openSettingsHandler: @MainActor () -> Void
    private let openMainWindowHandler: @MainActor () -> Void
    private let checkForUpdatesHandler: @MainActor () -> Void
    private let quitHandler: @MainActor () -> Void

    private var statusItem: NSStatusItem?
    private var statusContentView: StatusBarCrossfadeView?
    private var buttonTrackingArea: NSTrackingArea?
    private var collapsedStatusWidth: CGFloat = 28
    private var panel: WeatherMenuBarPanel?
    private var containerView: WeatherPillContainerView?
    private var hostingView: NSHostingView<WeatherMenuView>?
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
        let isExpanded: Bool
        let accessibilityLabel: String
        let toolTip: String?
    }

    private var menuBarUpdateScheduled = false
    private var lastStatusButtonState: StatusButtonState?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var workspaceObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isPanelOpen = false
    private var transitionGeneration = 0
    private var dismissMonitorGeneration = 0
    private var lastOpeningEventTimestamp: TimeInterval?
    private var currentPanelSize = NSSize(width: 320, height: WeatherMenuView.capsuleHeight)

    /// Transparent breathing room around the glass surface inside the borderless panel so
    /// top-center grow animations never clip at the window bounds.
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
            button.imagePosition = .imageOnly
            button.image = nil
            button.title = ""
            button.sendAction(on: [.leftMouseUp, .rightMouseDown])
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))

            // Use autoresizing instead of Auto Layout constraints on NSStatusBarButton so we never
            // compete with AppKit's low-priority status-bar height constraint.
            let content = StatusBarCrossfadeView(frame: button.bounds)
            content.autoresizingMask = [.width, .height]
            button.addSubview(content)
            statusContentView = content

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
        updateStatusButton(animated: false)
        observeModel()
    }

    func stop() {
        cancelPendingOpen()
        cancelPendingClose()
        closePanel(animated: false)
        model.onMenuBarStateChanged = nil
        model.onHoverPreferenceChanged = nil
        menuBarUpdateScheduled = false
        lastStatusButtonState = nil
        if let button = statusItem?.button, let area = buttonTrackingArea {
            button.removeTrackingArea(area)
        }
        buttonTrackingArea = nil
        statusContentView?.removeFromSuperview()
        statusContentView = nil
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
    }

    // MARK: - Click & Hover Routing

    enum StatusButtonClickKind: Equatable {
        case primary
        case secondary
        case ignore
    }

    /// Classifies status-button action events. With `sendAction(on: [.leftMouseUp, .rightMouseDown])`,
    /// ignore any trailing `.rightMouseUp` action after `.rightMouseDown` so releasing the button
    /// never retriggers or dismisses a popup.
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
            presentNativeContextMenu()
        case .primary:
            execute(interaction.statusItemClicked())
        }
    }

    @objc(mouseEntered:)
    func mouseEntered(with event: NSEvent) {
        guard activeContextMenu == nil else { return }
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

    // MARK: - Native Right-Click NSMenu

    /// Builds the native macOS right-click menu matching Apple HIG titles and standard shortcuts.
    func makeContextMenu(
        wallpaperActive: Bool? = nil,
        canResumeWallpaper: Bool? = nil,
        desktopWidgetEnabled: Bool? = nil
    ) -> NSMenu {
        let isWallpaperActive = wallpaperActive ?? model.wallpaperActive
        let canResume = canResumeWallpaper ?? (model.preferences.wallpaperSource != .live || model.canApplyLive)
        let isDesktopWidgetEnabled = desktopWidgetEnabled ?? model.desktopWidgetEnabled

        let menu = NSMenu()
        menu.autoenablesItems = false

        let openItem = NSMenuItem(
            title: "Open Weather Wallpaper",
            action: #selector(handleOpenMainWindow),
            keyEquivalent: "0"
        )
        openItem.keyEquivalentModifierMask = [.command]
        openItem.target = self
        menu.addItem(openItem)

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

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

        let widgetItem = NSMenuItem(
            title: isDesktopWidgetEnabled ? "Hide Desktop Widget" : "Show Desktop Widget",
            action: #selector(handleDesktopWidgetToggle),
            keyEquivalent: ""
        )
        widgetItem.target = self
        menu.addItem(widgetItem)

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
            title: "Quit Weather Wallpaper",
            action: #selector(handleQuitApp),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private func presentNativeContextMenu() {
        guard activeContextMenu == nil, let statusItem, let button = statusItem.button else { return }
        closePanel(animated: false)

        let menu = makeContextMenu()
        menu.delegate = self
        activeContextMenu = menu
        statusItem.menu = menu
        button.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        if statusItem?.menu === menu {
            statusItem?.menu = nil
        }
        if activeContextMenu === menu {
            activeContextMenu = nil
        }
    }

    @objc private func handleOpenMainWindow() {
        closePanel(animated: false)
        openMainWindowHandler()
    }

    @objc private func handleOpenSettings() {
        closePanel(animated: false)
        openSettingsHandler()
    }

    @objc private func handleWallpaperToggle() {
        if model.wallpaperActive {
            model.removeWallpaper()
        } else {
            model.resumeWallpaper()
        }
    }

    @objc private func handleDesktopWidgetToggle() {
        model.setDesktopWidgetEnabled(!model.desktopWidgetEnabled)
    }

    @objc private func handleCheckForUpdates() {
        closePanel(animated: false)
        checkForUpdatesHandler()
    }

    @objc private func handleQuitApp() {
        closePanel(animated: false)
        quitHandler()
    }

    // MARK: - Floating Weather Quick-Peek Panel

    private var activeCornerStyle: WeatherPillContainerView.CornerStyle {
        switch model.menuBarStyle {
        case .capsule: .capsule
        case .popover: .roundedRect(WeatherMenuView.popoverCornerRadius)
        }
    }

    private func ensurePanel() -> WeatherMenuBarPanel {
        if let panel { return panel }

        let rootView = WeatherMenuView(
            model: model,
            onOpenMainWindow: { [weak self] in
                self?.handleOpenMainWindow()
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
            cornerStyle: activeCornerStyle,
            onMouseEntered: { [weak self] in
                guard let self else { return }
                self.execute(self.interaction.popoverEntered())
            },
            onMouseExited: { [weak self] in
                guard let self else { return }
                self.execute(self.interaction.popoverExited())
            }
        )
        let newPanel = WeatherMenuBarPanel(
            contentRect: NSRect(x: 0, y: 0, width: 368, height: 108),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        // Keep system window shadow disabled so WindowServer does not draw its 1px dark
        // perimeter outline around the native Liquid Glass surface on light backgrounds.
        newPanel.hasShadow = false
        newPanel.becomesKeyOnlyIfNeeded = false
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
            self?.presentNativeContextMenu()
        }

        hostingView = hosting
        containerView = container
        panel = newPanel
        return newPanel
    }

    private func openPanel() {
        guard !isPanelOpen, let button = statusItem?.button else { return }
        let panel = ensurePanel()
        positionPanel(panel, relativeTo: button)

        transitionGeneration += 1
        let generation = transitionGeneration
        lastOpeningEventTimestamp = NSApp.currentEvent?.timestamp
        isPanelOpen = true
        updateStatusButton(animated: true)
        syncDismissMonitors(deferInstall: true)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        containerView?.prepareForAnimateIn(reduceMotion: reduceMotion)
        panel.alphaValue = reduceMotion ? 1 : 0
        // Becoming key on a `.nonactivatingPanel` keeps NSGlassEffectView in active
        // refractive mode (avoiding inactive subdued blur/outlines) without stealing app focus.
        panel.makeKeyAndOrderFront(nil)

        if reduceMotion {
            containerView?.animateIn(reduceMotion: true)
        } else {
            // Defer starting the WindowServer alpha fade and CALayer grow by one runloop tick
            // after ordering in at alpha 0 so macOS never coalesces the initial hidden frame away.
            DispatchQueue.main.async { [weak self, weak panel] in
                guard let self, let panel, self.transitionGeneration == generation, self.isPanelOpen else { return }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.44
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    panel.animator().alphaValue = 1
                }
                self.containerView?.animateIn(reduceMotion: false)
            }
        }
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
        updateStatusButton(animated: animated)

        guard let panel else { return }
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldAnimate, let containerView {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0
            }
            containerView.animateOut { [weak self, weak panel, weak containerView] in
                Task { @MainActor in
                    guard let self, self.transitionGeneration == generation, !self.isPanelOpen else { return }
                    panel?.orderOut(nil)
                    panel?.alphaValue = 1
                    containerView?.resetPresentation()
                }
            }
        } else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            containerView?.resetPresentation()
        }
    }

    private func positionPanel(_ panel: WeatherMenuBarPanel, relativeTo button: NSStatusBarButton) {
        guard let hostingView else { return }
        containerView?.cornerStyle = activeCornerStyle
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let contentSize: NSSize
        switch model.menuBarStyle {
        case .capsule:
            contentSize = NSSize(
                width: max(180, ceil(fittingSize.width)),
                height: max(WeatherMenuView.capsuleHeight, ceil(fittingSize.height))
            )
        case .popover:
            contentSize = NSSize(
                width: max(WeatherMenuView.popoverWidth, ceil(fittingSize.width)),
                height: max(140, ceil(fittingSize.height))
            )
        }
        currentPanelSize = contentSize
        positionFloatingPanel(panel, contentSize: contentSize, relativeTo: button)
        containerView?.updateMaskAndCornerRadius()
    }

    private func positionFloatingPanel(
        _ panel: WeatherMenuBarPanel,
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

    /// Computes a screen-clamped origin for the floating surface directly beneath the status item.
    static func panelOrigin(
        anchorRect: NSRect,
        panelSize: NSSize,
        screenVisibleFrame: NSRect,
        verticalGap: CGFloat = 25,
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
        guard let button = statusItem?.button, let buttonWindow = button.window else { return nil }
        return buttonWindow.frame
    }

    private func currentVisualPanelScreenFrame() -> NSRect? {
        guard isPanelOpen, let panel else { return nil }
        return NSRect(
            x: panel.frame.minX + Self.stageInsets.left,
            y: panel.frame.minY + Self.stageInsets.bottom,
            width: currentPanelSize.width,
            height: currentPanelSize.height
        )
    }

    private func syncDismissMonitors(deferInstall: Bool = false) {
        dismissMonitorGeneration &+= 1
        if isPanelOpen {
            guard localMonitor == nil && globalMonitor == nil else { return }
            if deferInstall {
                let generation = dismissMonitorGeneration
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.dismissMonitorGeneration == generation,
                          self.isPanelOpen,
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

    private func dismissOpenPanelForClick(at location: NSPoint) {
        guard isPanelOpen, Self.shouldDismissForClick(
            at: location,
            statusButtonFrame: currentStatusButtonScreenFrame(),
            panelFrame: currentVisualPanelScreenFrame()
        ) else { return }
        closePanel(animated: true)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let location = NSEvent.mouseLocation
            let timestamp = event.timestamp
            Task { @MainActor [weak self] in
                guard let self, self.isPanelOpen else { return }
                if let opening = self.lastOpeningEventTimestamp, timestamp == opening { return }
                self.dismissOpenPanelForClick(at: location)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.isPanelOpen else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { // Escape
                    self.closePanel(animated: true)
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
            self.dismissOpenPanelForClick(at: NSEvent.mouseLocation)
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
            }
        }
        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePanel(animated: false)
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
            self.updateStatusButton(animated: false)
            if self.isPanelOpen, let panel = self.panel, let button = self.statusItem?.button {
                self.positionPanel(panel, relativeTo: button)
            }
        }
    }

    static func buildStatusButtonState(
        snapshot: WeatherSnapshot?,
        cityName: String?,
        isStale: Bool,
        pendingUpdateVersion: String?,
        isExpanded: Bool = false
    ) -> StatusButtonState {
        if isExpanded {
            return StatusButtonState(
                symbolName: "chevron.up",
                tempText: nil,
                isStale: false,
                pendingUpdateVersion: nil,
                isExpanded: true,
                accessibilityLabel: "Hide Weather Preview",
                toolTip: "Hide Weather"
            )
        }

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
            isExpanded: false,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip
        )
    }

    /// Computes the adaptive menu bar item width for the current weather condition, temperature,
    /// and status badges. While expanded to the upward chevron, the status item locks to this width.
    static func statusItemWidth(
        symbolName: String,
        tempText: String?,
        isStale: Bool,
        hasPendingUpdate: Bool
    ) -> CGFloat {
        StatusBarCrossfadeView.measuredWidth(
            symbolName: symbolName,
            tempText: tempText,
            isStale: isStale,
            hasPendingUpdate: hasPendingUpdate
        )
    }

    private func updateStatusButton(animated: Bool) {
        guard let statusItem, let button = statusItem.button, let statusContentView else { return }

        let weatherState = Self.buildStatusButtonState(
            snapshot: model.snapshot,
            cityName: model.city?.name,
            isStale: model.isStale,
            pendingUpdateVersion: model.pendingBackgroundUpdateVersion,
            isExpanded: false
        )
        let nextState = Self.buildStatusButtonState(
            snapshot: model.snapshot,
            cityName: model.city?.name,
            isStale: model.isStale,
            pendingUpdateVersion: model.pendingBackgroundUpdateVersion,
            isExpanded: isPanelOpen
        )

        // Always keep the underlying weather views up to date so crossfading back shows current data.
        let targetWidth = statusContentView.updateWeather(
            symbolName: weatherState.symbolName,
            tempText: weatherState.tempText,
            isStale: weatherState.isStale,
            hasPendingUpdate: weatherState.pendingUpdateVersion != nil
        )

        // Adapt width to the current weather condition when collapsed, and lock that exact width
        // while expanded to the chevron so neighboring menu bar icons stay steady.
        if !nextState.isExpanded {
            collapsedStatusWidth = targetWidth
            if statusItem.length != targetWidth {
                statusItem.length = targetWidth
            }
        } else if statusItem.length != collapsedStatusWidth {
            statusItem.length = collapsedStatusWidth
        }

        let didChangeState = nextState != lastStatusButtonState
        lastStatusButtonState = nextState
        guard didChangeState else { return }

        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        statusContentView.setExpanded(nextState.isExpanded, animated: shouldAnimate)
        button.toolTip = nextState.toolTip
        button.setAccessibilityLabel(nextState.accessibilityLabel)
    }
}

// MARK: - Smooth Same-Width Status Bar Crossfade View

@MainActor
final class StatusBarCrossfadeView: NSView {
    private static let weatherSymbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
    private static let staleSymbolConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
    private static let updateSymbolConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
    private static let chevronSymbolConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
    private static let tempFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    private static let itemSpacing: CGFloat = 4
    private static let horizontalPadding: CGFloat = 16
    private static let minimumWidth: CGFloat = 28

    private struct WeatherKey: Equatable {
        let symbolName: String
        let tempText: String?
        let isStale: Bool
        let hasPendingUpdate: Bool
    }

    private enum WeatherPart {
        case symbol(NSImage, NSSize)
        case text(NSAttributedString, NSSize)

        var size: NSSize {
            switch self {
            case let .symbol(_, size), let .text(_, size):
                return size
            }
        }
    }

    // Render weather iconography + temperature into a single composite template NSImage rather than
    // hosting an NSTextField subview inside NSStatusBarButton. On multi-display macOS, NSStatusItem
    // snapshots the button for menu bar replicants by toggling appearance; an embedded layer-backed
    // NSTextField dirties itself again inside updateLayer during CA::Transaction::commit(), triggering
    // NSStatusItem._windowNeedsReplicantUpdate: in an endless high-CPU redraw loop.
    private let weatherImageView = NSImageView()
    private let chevronView = NSImageView()
    private var lastWeatherKey: WeatherKey?
    private var cachedWidth: CGFloat = StatusBarCrossfadeView.minimumWidth

    var weatherAlpha: CGFloat { weatherImageView.alphaValue }
    var chevronAlpha: CGFloat { chevronView.alphaValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        weatherImageView.imageScaling = .scaleNone
        weatherImageView.wantsLayer = true
        weatherImageView.alphaValue = 1

        let chevronImage = Self.templateSymbol(
            "chevron.up",
            configuration: Self.chevronSymbolConfig
        )
        chevronView.image = chevronImage
        chevronView.imageScaling = .scaleNone
        chevronView.wantsLayer = true
        chevronView.alphaValue = 0

        addSubview(weatherImageView)
        addSubview(chevronView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // Pass all clicks, right-clicks, and hover tracking straight through to NSStatusBarButton.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()

        if let weatherSize = weatherImageView.image?.size {
            let targetFrame = NSRect(
                x: ((bounds.width - weatherSize.width) / 2).rounded(),
                y: ((bounds.height - weatherSize.height) / 2).rounded(),
                width: weatherSize.width,
                height: weatherSize.height
            )
            if weatherImageView.frame != targetFrame {
                weatherImageView.frame = targetFrame
            }
        }

        if let chevronSize = chevronView.image?.size {
            let targetFrame = NSRect(
                x: ((bounds.width - chevronSize.width) / 2).rounded(),
                y: ((bounds.height - chevronSize.height) / 2).rounded(),
                width: chevronSize.width,
                height: chevronSize.height
            )
            if chevronView.frame != targetFrame {
                chevronView.frame = targetFrame
            }
        }
    }

    static func measuredWidth(
        symbolName: String,
        tempText: String?,
        isStale: Bool,
        hasPendingUpdate: Bool
    ) -> CGFloat {
        let (_, _, width) = buildWeatherParts(
            symbolName: symbolName,
            tempText: tempText,
            isStale: isStale,
            hasPendingUpdate: hasPendingUpdate
        )
        return width
    }

    @discardableResult
    func updateWeather(
        symbolName: String,
        tempText: String?,
        isStale: Bool,
        hasPendingUpdate: Bool
    ) -> CGFloat {
        let key = WeatherKey(
            symbolName: symbolName,
            tempText: tempText,
            isStale: isStale,
            hasPendingUpdate: hasPendingUpdate
        )
        if key == lastWeatherKey {
            return cachedWidth
        }
        lastWeatherKey = key

        let (parts, contentSize, width) = Self.buildWeatherParts(
            symbolName: symbolName,
            tempText: tempText,
            isStale: isStale,
            hasPendingUpdate: hasPendingUpdate
        )
        let image = Self.renderCompositeTemplateImage(parts: parts, contentSize: contentSize)
        weatherImageView.image = image
        weatherImageView.isHidden = image == nil
        cachedWidth = width
        needsLayout = true
        return width
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        let weatherAlpha: CGFloat = expanded ? 0 : 1
        let chevronAlpha: CGFloat = expanded ? 1 : 0
        guard weatherImageView.alphaValue != weatherAlpha || chevronView.alphaValue != chevronAlpha else {
            return
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.31
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                weatherImageView.animator().alphaValue = weatherAlpha
                chevronView.animator().alphaValue = chevronAlpha
            }
        } else {
            weatherImageView.alphaValue = weatherAlpha
            chevronView.alphaValue = chevronAlpha
        }
    }

    private static func buildWeatherParts(
        symbolName: String,
        tempText: String?,
        isStale: Bool,
        hasPendingUpdate: Bool
    ) -> (parts: [WeatherPart], contentSize: NSSize, totalWidth: CGFloat) {
        var parts: [WeatherPart] = []
        if let image = monochromeSymbol(symbolName, configuration: weatherSymbolConfig) {
            parts.append(.symbol(image, image.size))
        }
        if let tempText {
            let attributed = NSAttributedString(
                string: tempText,
                attributes: [
                    .font: tempFont,
                    .foregroundColor: NSColor.black
                ]
            )
            let rawSize = attributed.size()
            let textSize = NSSize(width: ceil(rawSize.width), height: ceil(rawSize.height))
            parts.append(.text(attributed, textSize))
            if isStale, let staleImage = monochromeSymbol("clock", configuration: staleSymbolConfig) {
                parts.append(.symbol(staleImage, staleImage.size))
            }
        }
        if hasPendingUpdate, let updateImage = monochromeSymbol("arrow.down.circle.fill", configuration: updateSymbolConfig) {
            parts.append(.symbol(updateImage, updateImage.size))
        }

        let sizes = parts.map(\.size)
        let width = contentWidth(for: sizes)
        let height = sizes.map(\.height).max() ?? 0
        return (parts, NSSize(width: width, height: height), totalWidth(forContentWidth: width))
    }

    private static func renderCompositeTemplateImage(parts: [WeatherPart], contentSize: NSSize) -> NSImage? {
        guard !parts.isEmpty, contentSize.width > 0, contentSize.height > 0 else { return nil }
        let canvasSize = NSSize(width: ceil(contentSize.width), height: ceil(contentSize.height))
        let image = NSImage(size: canvasSize, flipped: false) { _ in
            let drawContent = {
                var x: CGFloat = 0
                for part in parts {
                    switch part {
                    case let .symbol(symbol, size):
                        let rect = NSRect(
                            x: x,
                            y: ((canvasSize.height - size.height) / 2).rounded(),
                            width: size.width,
                            height: size.height
                        )
                        symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
                        x += size.width + itemSpacing
                    case let .text(attributed, size):
                        let origin = NSPoint(
                            x: x,
                            y: ((canvasSize.height - size.height) / 2).rounded()
                        )
                        attributed.draw(at: origin)
                        x += size.width + itemSpacing
                    }
                }
            }
            if let aqua = NSAppearance(named: .aqua) {
                aqua.performAsCurrentDrawingAppearance(drawContent)
            } else {
                drawContent()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func totalWidth(forContentWidth width: CGFloat) -> CGFloat {
        max(ceil(width) + horizontalPadding, minimumWidth)
    }

    private static func contentWidth(for sizes: [NSSize]) -> CGFloat {
        guard !sizes.isEmpty else { return 0 }
        let total = sizes.reduce(CGFloat(0)) { $0 + $1.width }
        return total + CGFloat(sizes.count - 1) * itemSpacing
    }

    private static func monochromeSymbol(_ name: String, configuration: NSImage.SymbolConfiguration) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = false
        return image
    }

    private static func templateSymbol(_ name: String, configuration: NSImage.SymbolConfiguration) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = true
        return image
    }
}

// MARK: - Borderless Floating Panel & Native Liquid Glass Container

private final class WeatherMenuBarPanel: NSPanel {
    var onSecondaryClick: (() -> Void)?

    // Allow the `.nonactivatingPanel` to become key so NSGlassEffectView renders in its
    // active, crisp Liquid Glass state rather than macOS's dull/subdued inactive fallback,
    // without stealing activation or changing the active app's menu bar.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func rightMouseDown(with event: NSEvent) {
        guard contentView?.hitTest(event.locationInWindow) != nil else { return }
        onSecondaryClick?()
    }
}

/// Hosts the SwiftUI weather quick peek inside a single native behind-window translucent surface
/// (active regular Liquid Glass on macOS 26+, masked NSVisualEffectView on macOS 14-15),
/// inset inside a transparent stage so grow animations never clip and no window outline appears.
@MainActor
private final class WeatherPillContainerView: NSView {
    enum CornerStyle: Equatable {
        case capsule
        case roundedRect(CGFloat)
    }

    private let pillWrapperView = NSView()
    var cornerStyle: CornerStyle {
        didSet {
            guard cornerStyle != oldValue else { return }
            lastMaskSize = .zero
            updateMaskAndCornerRadius()
        }
    }
    private let onMouseEntered: (@MainActor () -> Void)?
    private let onMouseExited: (@MainActor () -> Void)?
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
        }

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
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
            effect.material = .popover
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

    func prepareForAnimateIn(reduceMotion: Bool) {
        layoutSubtreeIfNeeded()
        updateMaskAndCornerRadius()
        guard let layer = pillWrapperView.layer else { return }
        layer.removeAllAnimations()
        layer.opacity = 1
        layer.transform = reduceMotion ? CATransform3DIdentity : topCenterTransform(scale: 0.90)
    }

    func animateIn(reduceMotion: Bool) {
        layoutSubtreeIfNeeded()
        updateMaskAndCornerRadius()
        guard let layer = pillWrapperView.layer else { return }
        layer.removeAllAnimations()
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        guard !reduceMotion else { return }

        let startTransform = topCenterTransform(scale: 0.90)
        let grow = CABasicAnimation(keyPath: "transform")
        grow.fromValue = NSValue(caTransform3D: startTransform)
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        grow.duration = 0.41
        grow.fillMode = .backwards
        grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        layer.add(grow, forKey: "pillGrowIn")
    }

    func animateOut(completion: @escaping @Sendable () -> Void) {
        guard let layer = pillWrapperView.layer else {
            completion()
            return
        }
        let currentTransform = layer.presentation()?.transform ?? layer.transform
        let endTransform = topCenterTransform(scale: 0.90)

        layer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)

        layer.transform = endTransform

        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.fromValue = NSValue(caTransform3D: currentTransform)
        transformAnim.toValue = NSValue(caTransform3D: endTransform)
        transformAnim.duration = 0.22
        transformAnim.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.add(transformAnim, forKey: "pillOutTransform")

        CATransaction.commit()
    }

    func resetPresentation() {
        guard let layer = pillWrapperView.layer else { return }
        layer.removeAllAnimations()
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
    }

    private func topCenterTransform(scale: CGFloat) -> CATransform3D {
        let cx = pillWrapperView.bounds.width / 2
        let cy = pillWrapperView.bounds.height
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, cx, cy, 0)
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
