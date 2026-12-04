import AppKit
import Combine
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
    private let quitHandler: @MainActor () -> Void

    private var statusItem: NSStatusItem?
    private var buttonTrackingArea: NSTrackingArea?
    private var panel: WeatherWidgetPanel?
    private var containerView: WeatherPillContainerView?
    private var hostingView: NSHostingView<WeatherMenuView>?
    private var activeContextMenu: NSMenu?

    private var interaction: HoverPopoverInteraction
    private var hoverOpenGeneration: UInt64 = 0
    private var hoverCloseGeneration: UInt64 = 0
    private var pendingOpenWork: DispatchWorkItem?
    private var pendingCloseWork: DispatchWorkItem?

    private var cancellables: Set<AnyCancellable> = []
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var workspaceObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isPanelOpen = false
    private var transitionGeneration = 0
    private var currentPillSize = NSSize(width: 320, height: 78)

    /// Transparent breathing room around the capsule inside the borderless panel so
    /// native spring scale/overshoot animations never clip at the window bounds.
    private static let stageInsets = NSEdgeInsets(top: 10, left: 24, bottom: 24, right: 24)

    init(
        model: AppModel,
        openSettings: @escaping @MainActor () -> Void,
        openMainWindow: @escaping @MainActor () -> Void,
        quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.model = model
        self.openSettingsHandler = openSettings
        self.openMainWindowHandler = openMainWindow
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
        cancellables.removeAll()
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
    }

    // MARK: - Click & Hover Routing

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseDown
            || event?.type == .rightMouseUp
            || ((event?.type == .leftMouseDown || event?.type == .leftMouseUp)
                && event?.modifierFlags.contains(.control) == true)

        if isSecondary {
            cancelPendingOpen()
            cancelPendingClose()
            closePanel(animated: false)
            presentContextMenu()
        } else {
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

    // MARK: - Right-Click Context Menu

    /// Builds the dedicated right-click menu with Open Settings, Remove/Resume Wallpaper, and Quit App.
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
            keyEquivalent: ","
        )
        settingsItem.target = self
        settingsItem.image = NSImage(systemSymbolName: "gear", accessibilityDescription: nil)
        menu.addItem(settingsItem)

        let wallpaperItem: NSMenuItem
        if isWallpaperActive {
            wallpaperItem = NSMenuItem(
                title: "Remove Wallpaper",
                action: #selector(handleWallpaperToggle),
                keyEquivalent: ""
            )
            wallpaperItem.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
            wallpaperItem.isEnabled = true
        } else {
            wallpaperItem = NSMenuItem(
                title: "Resume Wallpaper",
                action: #selector(handleWallpaperToggle),
                keyEquivalent: ""
            )
            wallpaperItem.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: nil)
            wallpaperItem.isEnabled = canResume
        }
        wallpaperItem.target = self
        menu.addItem(wallpaperItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit App",
            action: #selector(handleQuitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quitItem)

        return menu
    }

    private func presentContextMenu() {
        guard let statusItem, let button = statusItem.button else { return }
        let menu = makeContextMenu()
        menu.delegate = self
        activeContextMenu = menu
        statusItem.menu = menu
        button.performClick(nil)
        // Safety cleanup in case menu tracking finishes without invoking menuDidClose.
        if statusItem.menu === menu {
            statusItem.menu = nil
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
        openSettingsHandler()
    }

    @objc private func handleWallpaperToggle() {
        if model.wallpaperActive {
            model.removeWallpaper()
        } else {
            model.resumeWallpaper()
        }
    }

    @objc private func handleQuitApp() {
        closePanel(animated: false)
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
            usesStandaloneSurface: false
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [.intrinsicContentSize]

        let container = WeatherPillContainerView(
            hostedView: hosting,
            stageInsets: Self.stageInsets,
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
        let panel = ensurePanel()
        positionPanel(panel, relativeTo: button)

        transitionGeneration += 1
        isPanelOpen = true
        button.highlight(true)
        installDismissMonitors()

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
        removeDismissMonitors()
        statusItem?.button?.highlight(false)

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

    private func positionPanel(_ panel: WeatherWidgetPanel, relativeTo button: NSStatusBarButton) {
        guard let hostingView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let pillSize = NSSize(
            width: max(180, ceil(fittingSize.width)),
            height: max(78, ceil(fittingSize.height))
        )
        currentPillSize = pillSize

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

        let pillOrigin = Self.panelOrigin(
            anchorRect: anchorRect,
            panelSize: pillSize,
            screenVisibleFrame: visibleFrame
        )
        let windowFrame = NSRect(
            x: pillOrigin.x - Self.stageInsets.left,
            y: pillOrigin.y - Self.stageInsets.bottom,
            width: pillSize.width + Self.stageInsets.left + Self.stageInsets.right,
            height: pillSize.height + Self.stageInsets.top + Self.stageInsets.bottom
        )
        panel.setFrame(windowFrame, display: true)
        containerView?.updateMaskAndCornerRadius()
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
        guard let panel else { return nil }
        return NSRect(
            x: panel.frame.minX + Self.stageInsets.left,
            y: panel.frame.minY + Self.stageInsets.bottom,
            width: currentPillSize.width,
            height: currentPillSize.height
        )
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.isPanelOpen else { return }
                guard Self.shouldDismissForClick(
                    at: location,
                    statusButtonFrame: self.currentStatusButtonScreenFrame(),
                    panelFrame: self.currentVisualPillScreenFrame()
                ) else { return }
                self.closePanel(animated: true)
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
            if event.window === self.statusItem?.button?.window {
                return event
            }
            guard Self.shouldDismissForClick(
                at: NSEvent.mouseLocation,
                statusButtonFrame: self.currentStatusButtonScreenFrame(),
                panelFrame: self.currentVisualPillScreenFrame()
            ) else { return event }
            self.closePanel(animated: true)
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
        cancellables.removeAll()
        let scheduleUpdate: () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateStatusButton()
                if self.isPanelOpen, let panel = self.panel, let button = self.statusItem?.button {
                    self.positionPanel(panel, relativeTo: button)
                }
            }
        }

        model.$snapshot.sink { _ in scheduleUpdate() }.store(in: &cancellables)
        model.$now.sink { _ in scheduleUpdate() }.store(in: &cancellables)
        model.$isFetching.sink { _ in scheduleUpdate() }.store(in: &cancellables)
        model.$weatherIssue.sink { _ in scheduleUpdate() }.store(in: &cancellables)
        model.$preferences.sink { [weak self] preferences in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let enabledActions = self.interaction.setEnabled(preferences.resolvedOpenOnHover)
                self.execute(enabledActions)
                let delayActions = self.interaction.setOpenDelay(preferences.resolvedHoverOpenDelay)
                self.execute(delayActions)
                self.updateStatusButton()
                if self.isPanelOpen, let panel = self.panel, let button = self.statusItem?.button {
                    self.positionPanel(panel, relativeTo: button)
                }
            }
        }
        .store(in: &cancellables)
    }

    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }

        let symbolName = model.snapshot?.symbolName ?? "cloud.sun"
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)
        image?.isTemplate = true
        button.image = image

        if let snapshot = model.snapshot {
            let tempText = WeatherFormatting.narrowTemperature(snapshot.temperatureCelsius)
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            let title = NSMutableAttributedString(
                string: " \(tempText)",
                attributes: [.font: font]
            )
            if model.isStale,
               let clock = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)) {
                clock.isTemplate = true
                let attachment = NSTextAttachment()
                attachment.image = clock
                attachment.bounds = NSRect(x: 0, y: -1, width: clock.size.width, height: clock.size.height)
                title.append(NSAttributedString(string: " ", attributes: [.font: font]))
                title.append(NSAttributedString(attachment: attachment))
            }
            button.attributedTitle = title
            let cityName = model.city?.name ?? "Weather"
            let stale = model.isStale ? ", cached" : ""
            button.setAccessibilityLabel(
                "\(cityName): \(WeatherFormatting.temperature(snapshot.temperatureCelsius)), \(snapshot.conditionDescription)\(stale)"
            )
        } else {
            button.attributedTitle = NSAttributedString(string: "")
            button.setAccessibilityLabel("Weather Wallpaper")
        }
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

/// Hosts the SwiftUI capsule inside a native behind-window translucent pill surface
/// (pure Liquid Glass on macOS 26+, capsule-masked NSVisualEffectView on macOS 14–15),
/// inset inside a transparent stage so spring bounce animations never clip and no window outline appears.
@MainActor
private final class WeatherPillContainerView: NSView {
    private let hostedView: NSView
    private let pillWrapperView = NSView()
    private let stageInsets: NSEdgeInsets
    private let onMouseEntered: @MainActor () -> Void
    private let onMouseExited: @MainActor () -> Void
    private var hoverTrackingArea: NSTrackingArea?
    private var lastMaskSize: NSSize = .zero
    private var legacyVisualEffectView: NSVisualEffectView?
    private var glassViewStorage: AnyObject?

    init(
        hostedView: NSView,
        stageInsets: NSEdgeInsets,
        onMouseEntered: @escaping @MainActor () -> Void,
        onMouseExited: @escaping @MainActor () -> Void
    ) {
        self.hostedView = hostedView
        self.stageInsets = stageInsets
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

        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        pillWrapperView.addTrackingArea(tracking)
        hoverTrackingArea = tracking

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
            effect.material = .hudWindow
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
        onMouseEntered()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExited()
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
        if #available(macOS 26.0, *), let glass = glassViewStorage as? NSGlassEffectView {
            glass.cornerRadius = size.height / 2
        } else if let effect = legacyVisualEffectView, lastMaskSize != size {
            lastMaskSize = size
            effect.maskImage = Self.capsuleMaskImage(size: size)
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

    private static func capsuleMaskImage(size: NSSize) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            let radius = min(rect.width, rect.height) / 2
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
