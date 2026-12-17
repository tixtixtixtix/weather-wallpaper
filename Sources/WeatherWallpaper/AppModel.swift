import AppKit
import MediaAccessibility
import Observation
import OSLog
import ServiceManagement
import WeatherCore

@MainActor
@Observable
final class AppModel {
    private(set) var preferences: Preferences
    private(set) var snapshot: WeatherSnapshot?
    private(set) var isFetching = false
    private(set) var weatherIssue: WeatherFailure?
    private(set) var cacheWarning: String?
    private(set) var rendererError: String?
    private(set) var isLowPower = false
    private(set) var isOnBattery = false
    private(set) var isReduceMotion = false
    private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    private(set) var isDesktopWidgetSuspended = false
    private(set) var powerDescription = "Ready"
    private(set) var wallpaperActive = false
    private(set) var displayCount = NSScreen.screens.count
    private(set) var now = Date()
    private(set) var isStale = false
    private(set) var upcomingHours: [HourlyOutlook] = []
    private(set) var loginItemStatus: SMAppService.Status = SMAppService.mainApp.status
    private(set) var loginEnabled = SMAppService.mainApp.status == .enabled
    private(set) var loginItemError: String?
    private(set) var activeAppIconKey: AppIconKey = .static(.partlyCloudy)
    var generalError: String?

    // Scoped tracked properties decoupled from the monolithic `preferences` struct so
    // dragging sliders or toggling unrelated settings doesn't invalidate unrelated panes.
    private(set) var widgetRainAreas: [WidgetRainArea]
    private(set) var notchHaze: NotchHazeConfiguration
    private(set) var timeFormat: TimeFormatPreference
    private(set) var menuBarStyle: MenuBarStylePreference
    private(set) var openOnHover: Bool
    private(set) var hoverOpenDelay: Double
    private(set) var showInDock: Bool
    private(set) var desktopWidgetConfiguration: DesktopWidgetConfiguration
    private(set) var systemWidgetAppearance: SystemWidgetAppearanceSnapshot = .defaultDark
    var desktopWidgetEnabled: Bool { desktopWidgetConfiguration.enabled }
    var desktopWidgetAnonymizeLocation: Bool { desktopWidgetConfiguration.anonymizeLocation }
    var desktopWidgetFloatOnTop: Bool { desktopWidgetConfiguration.floatOnTop }
    private(set) var referenceScreenName = "the primary display"
    private(set) var referencePixelScale: Double = 1
    private(set) var referencePixelWidth: Double = 1920
    private(set) var referencePixelHeight: Double = 1080
    private(set) var referenceLogicalSize = CGSize(width: 1920, height: 1080)
    private(set) var referenceMenuBarHeight: CGFloat = 25
    private(set) var referenceBottomInset: CGFloat = 0
    private(set) var isEditingWidgetOverlay = false
    var referenceScreenSummary: String {
        "\(referenceScreenName) (\(Int(referencePixelWidth)) × \(Int(referencePixelHeight)) px)"
    }
    var referenceWidgetCanvasMetrics: WidgetCanvasMetrics {
        WidgetCanvasMetrics(
            logicalSize: referenceLogicalSize,
            menuBarHeight: referenceMenuBarHeight,
            bottomInset: referenceBottomInset
        )
    }

    var previewKind: WeatherKind? {
        didSet {
            if let genus = previewCloudGenus,
               !CloudGenus.eligiblePreviews(for: previewKind ?? .clear).contains(genus) || previewKind == nil {
                previewCloudGenus = nil
            }
            if let development = previewCloudDevelopment,
               previewKind == nil || !CloudDevelopment.eligiblePreviews(for: previewKind ?? .clear).contains(development) {
                previewCloudDevelopment = nil
            }
            updateScenes()
        }
    }
    var previewTime = PreviewTime.day { didSet { updateScenes() } }
    var previewMoonPhase = PreviewMoonPhase.waxingGibbous { didSet { updateScenes() } }
    var previewCloudGenus: CloudGenus? {
        didSet {
            if previewCloudGenus != nil { previewCloudDevelopment = nil }
            updateScenes()
        }
    }
    var previewCloudDevelopment: CloudDevelopment? {
        didSet {
            if previewCloudDevelopment != nil { previewCloudGenus = nil }
            updateScenes()
        }
    }
    var cloudCoverageBias: Double { didSet { handleCloudTuningChanged() } }
    var cloudShade: Double { didSet { handleCloudTuningChanged() } }
    var highCloudBias: Double { didSet { handleCloudTuningChanged() } }
    var previewMeteors = false { didSet { savePreviewEffects() } }
    var meteorSpeed: Double = 1 { didSet { handleMeteorSpeedChanged() } }
    var showsWidgetGuide = false { didSet { updatePolicy() } }

    var dynamicIconEnabled: Bool { preferences.effectiveDynamicIconEnabled }
    var isDynamicIconOverriddenByPreview: Bool { preferences.isPreviewWallpaperApplied }
    var staticAppIcon: StaticAppIcon { preferences.resolvedStaticAppIcon }
    var automaticUpdateChecks: Bool { updater.automaticallyChecksForUpdates }
    var includePrereleaseUpdates: Bool { updater.includePrereleases }
    var pendingBackgroundUpdateVersion: String? { updater.pendingBackgroundUpdateVersion }

    var dynamicIconStatusDescription: String {
        if isDynamicIconOverriddenByPreview {
            return "Turned off while a preview scene is applied."
        }
        guard dynamicIconEnabled else { return staticAppIcon.title }
        guard city != nil else { return "Default · Choose a city for live weather" }
        if snapshot == nil {
            return "\(activeAppIconKey.statusTitle) · Waiting for weather"
        }
        return activeAppIconKey.statusTitle
    }

    func setTimeFormat(_ format: TimeFormatPreference) {
        guard timeFormat != format else { return }
        timeFormat = format
        preferences.timeFormat = format
        saveImmediately()
        syncDesktopWidgetState()
        onMenuBarStateChanged?()
    }

    func setMenuBarStyle(_ style: MenuBarStylePreference) {
        guard menuBarStyle != style else { return }
        menuBarStyle = style
        preferences.menuBarStyle = style
        saveImmediately()
        onMenuBarStateChanged?()
    }

    func setNotchHaze(_ configuration: NotchHazeConfiguration) {
        let sanitized = configuration.sanitized
        guard notchHaze != sanitized else { return }
        notchHaze = sanitized
        updatePolicy()
        scheduleDebouncedSave()
    }

    func setWidgetRainAreas(_ areas: [WidgetRainArea]) {
        let sanitized = Array(areas.prefix(WidgetRainArea.maximumCount)).map(\.sanitized)
        guard widgetRainAreas != sanitized else { return }
        widgetRainAreas = sanitized
        preferences.widgetRainAreas = sanitized
        updatePolicy()
        scheduleDebouncedSave()
    }

    func beginWidgetOverlayPreview(_ areas: [WidgetRainArea]) {
        isEditingWidgetOverlay = true
        widgetOverlayPreviewAreas = Array(areas.prefix(WidgetRainArea.maximumCount)).map(\.sanitized)
        updatePolicy()
    }

    func updateWidgetOverlayPreview(_ areas: [WidgetRainArea]) {
        guard isEditingWidgetOverlay else { return }
        let sanitized = Array(areas.prefix(WidgetRainArea.maximumCount)).map(\.sanitized)
        guard widgetOverlayPreviewAreas != sanitized else { return }
        widgetOverlayPreviewAreas = sanitized
        updatePolicy()
    }

    func commitWidgetOverlayPreview(_ areas: [WidgetRainArea]) {
        isEditingWidgetOverlay = false
        widgetOverlayPreviewAreas = nil
        let sanitized = Array(areas.prefix(WidgetRainArea.maximumCount)).map(\.sanitized)
        if widgetRainAreas != sanitized {
            widgetRainAreas = sanitized
            preferences.widgetRainAreas = sanitized
            saveImmediately()
        }
        updatePolicy()
    }

    func cancelWidgetOverlayPreview() {
        guard isEditingWidgetOverlay || widgetOverlayPreviewAreas != nil else { return }
        isEditingWidgetOverlay = false
        widgetOverlayPreviewAreas = nil
        updatePolicy()
    }

    func detectDesktopWidgets() -> DesktopWidgetDetectionResult {
        DesktopWidgetDetector.detectLiveWidgets()
    }

    @ObservationIgnored let previewEnvironment: SceneEnvironment
    @ObservationIgnored let desktopEnvironment: SceneEnvironment
    @ObservationIgnored let desktopWidgetState: WeatherWidgetState
    @ObservationIgnored let updater: SparkleUpdateController
    @ObservationIgnored var showMainWindow: (() -> Void)?
    @ObservationIgnored var showSettingsWindow: (() -> Void)?
    @ObservationIgnored var onShowInDockChanged: ((Bool) -> Void)?
    @ObservationIgnored var onAppIconKeyChanged: ((AppIconKey) -> Void)?
    @ObservationIgnored var onMenuBarStateChanged: (() -> Void)?
    @ObservationIgnored var onHoverPreferenceChanged: ((Bool, Double) -> Void)?
    @ObservationIgnored var onStopWidgetOverlay: (() -> Void)?
    @ObservationIgnored var onDesktopWidgetEnabledChanged: ((Bool) -> Void)?
    @ObservationIgnored var onDesktopWidgetConfigurationChanged: ((DesktopWidgetConfiguration) -> Void)?
    @ObservationIgnored var onDesktopWidgetFloatOnTopChanged: ((Bool) -> Void)?
    @ObservationIgnored var onDesktopWidgetBackdropInvalidated: (() -> Void)?
    @ObservationIgnored var onResetDesktopWidgetPosition: (() -> Void)?
    @ObservationIgnored var onScreenParametersChanged: (() -> Void)?
    @ObservationIgnored private var widgetOverlayPreviewAreas: [WidgetRainArea]?
    @ObservationIgnored private var liveDesktopWidgetRainArea: WidgetRainArea?

    @ObservationIgnored private let weatherClient = WeatherClient()
    @ObservationIgnored private let logger = Logger(subsystem: "com.weatherwallpaper.mac", category: "App")
    @ObservationIgnored private lazy var powerMonitor = PowerMonitor { [weak self] in self?.updatePolicy() }
    @ObservationIgnored private lazy var systemAppearanceMonitor = SystemWidgetAppearanceMonitor { [weak self] snapshot in
        self?.handleSystemWidgetAppearanceChanged(snapshot)
    }
    @ObservationIgnored private lazy var desktop = DesktopController(environment: desktopEnvironment) { [weak self] error in
        self?.rendererError = error.localizedDescription
    }
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var weatherTask: Task<Void, Never>?
    @ObservationIgnored private var debouncedSaveTask: Task<Void, Never>?
    @ObservationIgnored private var cacheWriteTask: Task<Void, Never>?
    @ObservationIgnored private let observerRegistry = NotificationObserverRegistry()
    @ObservationIgnored private var dimFlashingLightsObserver: LocalCFNotificationObserver?
    @ObservationIgnored private var nextRefresh = Date.distantPast
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var systemSleeping = false
    @ObservationIgnored private var displaysSleeping = false
    @ObservationIgnored private var sleeping: Bool { systemSleeping || displaysSleeping }
    @ObservationIgnored private var sessionInactive = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var hasPendingDebouncedSave = false

    init() {
        let saved = Persistence.loadPreferences()
        preferences = saved
        cloudCoverageBias = Double(saved.cloudCoverageBias ?? 0)
        cloudShade = Double(saved.cloudShade ?? 0.5)
        highCloudBias = Double(saved.highCloudBias ?? 0)
        previewMeteors = saved.previewMeteors ?? false
        meteorSpeed = Double(saved.meteorSpeed ?? 1)
        widgetRainAreas = saved.resolvedWidgetRainAreas
        notchHaze = (saved.notchHaze ?? NotchHazeConfiguration()).sanitized
        timeFormat = saved.timeFormat ?? .system
        menuBarStyle = saved.resolvedMenuBarStyle
        openOnHover = saved.resolvedOpenOnHover
        hoverOpenDelay = saved.resolvedHoverOpenDelay
        showInDock = saved.resolvedShowInDock
        let resolvedWidget = saved.resolvedDesktopWidget
        desktopWidgetConfiguration = resolvedWidget
        let loadedSnapshot = Persistence.loadSnapshot(for: saved.city)
        snapshot = loadedSnapshot
        let initial = SceneState.preview(kind: .partlyCloudy, time: .day)
        previewEnvironment = SceneEnvironment(scene: initial, renderLabel: "Weather preview")
        desktopEnvironment = SceneEnvironment(scene: initial, renderLabel: "Desktop wallpaper")
        let initialNow = Date()
        let initialStale = loadedSnapshot?.isStale(at: initialNow) ?? false
        let initialHours = loadedSnapshot?.hourly.filter { $0.date > initialNow } ?? []
        desktopWidgetState = WeatherWidgetState(
            data: WeatherWidgetData.from(
                snapshot: loadedSnapshot,
                city: saved.city,
                upcomingHours: initialHours,
                isStale: initialStale
            ),
            configuration: resolvedWidget,
            systemAppearance: SystemWidgetAppearanceSnapshot.current(),
            timeFormat: saved.timeFormat ?? .system
        )
        systemWidgetAppearance = desktopWidgetState.systemAppearance
        updater = SparkleUpdateController(
            legacyAutomaticChecksPreference: saved.automaticUpdateChecks,
            includePrereleases: saved.resolvedIncludePrereleaseUpdates
        )
        if let loadedSnapshot {
            previewKind = nil
            nextRefresh = loadedSnapshot.effectiveProvider == .openMeteo ? RefreshPolicy.nextRefresh(after: loadedSnapshot) : .distantPast
        }
        now = initialNow
        isStale = initialStale
        upcomingHours = initialHours
        activeAppIconKey = AppIconResolver.resolve(preferences: saved, snapshot: loadedSnapshot, city: saved.city, now: initialNow)
        refreshReferenceScreenMetrics()
        previewEnvironment.onObserverCountChanged = { [weak self] _ in
            guard let self, self.started else { return }
            self.startHeartbeat()
        }
        updater.onDidMigrateLegacyAutomaticChecks = { [weak self] in
            guard let self, self.preferences.automaticUpdateChecks != nil else { return }
            self.preferences.automaticUpdateChecks = nil
            self.saveImmediately()
        }
        updater.onPendingBackgroundUpdateChanged = { [weak self] _ in
            self?.onMenuBarStateChanged?()
        }
    }

    var isLivePreview: Bool { previewKind == nil }
    var weatherError: String? { weatherIssue?.errorDescription }
    var diagnosticText: String {
        "Provider: Open-Meteo\nEndpoint: api.open-meteo.com\nAuthentication: none required\n"
            + "Data: model-derived current conditions, refreshed every 15 minutes\n\n"
            + (weatherIssue?.diagnostics ?? "No weather error recorded.")
    }
    var city: City? { preferences.city }
    var canApplyLive: Bool { snapshot != nil && city != nil }
    var isPreviewWallpaper: Bool { wallpaperActive && preferences.wallpaperSource == .preview }

    func start() {
        guard !started else { return }
        started = true
        observeLifecycle()
        powerMonitor.start()
        systemAppearanceMonitor.setObservesFrontmostApplication(
            desktopWidgetConfiguration.enabled && desktopWidgetConfiguration.dimmingMode == .automatic
        )
        systemAppearanceMonitor.start()
        updatePolicy()
        let solar = updateScenes(immediate: true)
        updateAppIcon(solarOverride: solar)
        syncDesktop()
        syncDesktopWidgetState()
        startHeartbeat()
        updater.start()
    }

    func stop() {
        onStopWidgetOverlay?()
        cancelWidgetOverlayPreview()
        flushPendingSave()
        heartbeat?.cancel()
        weatherTask?.cancel()
        cacheWriteTask?.cancel()
        cacheWriteTask = nil
        updater.stop()
        powerMonitor.stop()
        systemAppearanceMonitor.stop()
        desktop.stop()
        observerRegistry.removeAll()
        dimFlashingLightsObserver?.invalidate()
        dimFlashingLightsObserver = nil
    }

    func selectCity(_ city: City) {
        weatherTask?.cancel()
        weatherTask = nil
        isFetching = false
        preferences.city = city
        snapshot = Persistence.loadSnapshot(for: city)
        previewKind = nil
        weatherIssue = nil
        failures = 0
        nextRefresh = .distantPast
        refreshDerivedSnapshotState(at: now)
        saveImmediately()
        let solar = updateScenes()
        updateAppIcon(solarOverride: solar)
        syncDesktop()
        syncDesktopWidgetState()
        onMenuBarStateChanged?()
        startHeartbeat()
        refresh()
    }

    func refresh() {
        guard let city, weatherTask == nil, !sleeping, !sessionInactive else { return }
        isFetching = true
        weatherIssue = nil
        syncDesktopWidgetState()
        onMenuBarStateChanged?()
        let client = weatherClient
        weatherTask = Task { [weak self] in
            guard let self else { return }
            do {
                let value = try await client.fetch(for: city)
                try Task.checkCancellation()
                guard self.city?.id == city.id else { return }
                self.snapshot = value
                let refreshTime = Date()
                self.now = refreshTime
                self.refreshDerivedSnapshotState(at: refreshTime)
                self.failures = 0
                self.nextRefresh = RefreshPolicy.nextRefresh(after: value)
                self.cacheWarning = nil
                self.persistSnapshotInBackground(value)
                let solar = self.updateScenes()
                self.updateAppIcon(solarOverride: solar)
                self.syncDesktop()
            } catch {
                guard !Task.isCancelled else { return }
                self.failures += 1
                self.nextRefresh = Date().addingTimeInterval(RefreshPolicy.retryDelay(failureCount: self.failures))
                self.weatherIssue = WeatherFailure(error: error)
                if self.weatherIssue == .http(429) { self.nextRefresh = Date().addingTimeInterval(30 * 60) }
                let nsError = error as NSError
                self.logger.error("Open-Meteo (\(nsError.domain, privacy: .public) code \(nsError.code)): \(error.localizedDescription, privacy: .private)")
            }
            self.isFetching = false
            self.weatherTask = nil
            self.syncDesktopWidgetState()
            self.onMenuBarStateChanged?()
            if self.started { self.startHeartbeat() }
        }
    }

    func applyWallpaper() {
        if let kind = previewKind {
            var next = preferences
            next.applyPreviewWallpaper(
                kind: kind,
                time: previewTime,
                moonPhase: previewMoonPhase,
                cloudGenus: previewCloudGenus,
                cloudDevelopment: previewCloudDevelopment
            )
            preferences = next
        } else {
            guard canApplyLive else { return }
            var next = preferences
            next.wallpaperSource = .live
            next.wallpaperEnabled = true
            preferences = next
        }
        rendererError = nil
        saveImmediately()
        let solar = updateScenes()
        updateAppIcon(solarOverride: solar)
        syncDesktop()
        onMenuBarStateChanged?()
        if started { startHeartbeat() }
    }

    func removeWallpaper() {
        preferences.wallpaperEnabled = false
        saveImmediately()
        updateAppIcon()
        syncDesktop()
        onMenuBarStateChanged?()
        if started { startHeartbeat() }
    }

    func resumeWallpaper() {
        var next = preferences
        next.resumeWallpaperState()
        preferences = next
        saveImmediately()
        let solar = updateScenes()
        updateAppIcon(solarOverride: solar)
        syncDesktop()
        onMenuBarStateChanged?()
        if started { startHeartbeat() }
        if !canApplyLive && preferences.wallpaperSource == .live { refresh() }
    }

    func setAnimations(_ enabled: Bool) {
        preferences.animationsEnabled = enabled
        saveImmediately()
        updatePolicy()
    }

    func setEfficientRendering(_ enabled: Bool) {
        preferences.efficientRendering = enabled
        saveImmediately()
        updatePolicy()
    }

    func setLightning(_ enabled: Bool) {
        preferences.lightningEnabled = enabled
        saveImmediately()
        updatePolicy()
    }

    func setBloom(_ enabled: Bool) {
        preferences.bloomEnabled = enabled
        saveImmediately()
        updatePolicy()
    }

    func setMeteors(_ enabled: Bool) {
        preferences.meteorsEnabled = enabled
        saveImmediately()
        updatePolicy()
    }

    func setOpenOnHover(_ enabled: Bool) {
        guard openOnHover != enabled else { return }
        openOnHover = enabled
        preferences.openOnHover = enabled
        saveImmediately()
        onHoverPreferenceChanged?(enabled, hoverOpenDelay)
    }

    func setHoverOpenDelay(_ delay: Double) {
        let clamped = HoverOpenDelay.clamped(delay)
        guard hoverOpenDelay != clamped else { return }
        hoverOpenDelay = clamped
        onHoverPreferenceChanged?(openOnHover, clamped)
        scheduleDebouncedSave()
    }

    func setShowInDock(_ enabled: Bool) {
        guard showInDock != enabled else { return }
        showInDock = enabled
        preferences.showInDock = enabled
        saveImmediately()
        onShowInDockChanged?(enabled)
    }

    func setDesktopWidgetConfiguration(_ configuration: DesktopWidgetConfiguration, immediateSave: Bool = true) {
        let sanitized = configuration.sanitized
        let previous = desktopWidgetConfiguration
        guard previous != sanitized else { return }
        desktopWidgetConfiguration = sanitized
        preferences.desktopWidget = sanitized
        preferences.desktopWidgetEnabled = sanitized.enabled
        preferences.desktopWidgetAnonymizeLocation = sanitized.anonymizeLocation
        preferences.desktopWidgetFloatOnTop = sanitized.floatOnTop
        if immediateSave {
            saveImmediately()
        } else {
            scheduleDebouncedSave()
        }
        syncDesktopWidgetState()
        systemAppearanceMonitor.setObservesFrontmostApplication(
            sanitized.enabled && sanitized.dimmingMode == .automatic
        )
        if previous.enabled != sanitized.enabled {
            onDesktopWidgetEnabledChanged?(sanitized.enabled)
        }
        if previous.floatOnTop != sanitized.floatOnTop {
            onDesktopWidgetFloatOnTopChanged?(sanitized.floatOnTop)
        }
        onDesktopWidgetConfigurationChanged?(sanitized)
        if previous.includeInWidgetRain != sanitized.includeInWidgetRain
            || previous.enabled != sanitized.enabled {
            updatePolicy()
        }
    }

    func setDesktopWidgetEnabled(_ enabled: Bool) {
        guard desktopWidgetConfiguration.enabled != enabled else { return }
        var next = desktopWidgetConfiguration
        next.enabled = enabled
        setDesktopWidgetConfiguration(next)
    }

    func setDesktopWidgetAnonymizeLocation(_ anonymized: Bool) {
        guard desktopWidgetConfiguration.anonymizeLocation != anonymized else { return }
        var next = desktopWidgetConfiguration
        next.anonymizeLocation = anonymized
        setDesktopWidgetConfiguration(next)
    }

    func setDesktopWidgetFloatOnTop(_ floatOnTop: Bool) {
        guard desktopWidgetConfiguration.floatOnTop != floatOnTop else { return }
        var next = desktopWidgetConfiguration
        next.floatOnTop = floatOnTop
        setDesktopWidgetConfiguration(next)
    }

    func resetDesktopWidgetPosition() {
        onResetDesktopWidgetPosition?()
    }

    /// Evaluates the live sky sRGB color rendered directly behind the desktop widget when
    /// `Weather Wallpaper`'s own desktop sky surface is active; returns `nil` otherwise.
    func currentDesktopSkyColor(normalizedY: Double) -> WidgetRGBColor? {
        guard wallpaperActive else { return nil }
        let scene = desktopEnvironment.scene(at: ProcessInfo.processInfo.systemUptime)
        return DesktopBackdropColorResolver.liveSkyColor(for: scene, normalizedY: normalizedY)
    }

    func setLiveDesktopWidgetRainArea(_ area: WidgetRainArea?) {
        let sanitized = area?.sanitized
        guard liveDesktopWidgetRainArea != sanitized else { return }
        liveDesktopWidgetRainArea = sanitized
        if desktopWidgetConfiguration.includeInWidgetRain {
            updatePolicy()
        }
    }

    func setDynamicIconEnabled(_ enabled: Bool) {
        guard !isDynamicIconOverriddenByPreview else { return }
        preferences.dynamicIconEnabled = enabled
        saveImmediately()
        updateAppIcon()
    }

    func setStaticAppIcon(_ icon: StaticAppIcon) {
        preferences.staticAppIcon = icon
        saveImmediately()
        updateAppIcon()
    }

    func setAutomaticUpdateChecks(_ enabled: Bool) {
        updater.setAutomaticallyChecksForUpdates(enabled)
        if preferences.automaticUpdateChecks != nil {
            preferences.automaticUpdateChecks = nil
            saveImmediately()
        }
    }

    func setIncludePrereleaseUpdates(_ enabled: Bool) {
        preferences.includePrereleaseUpdates = enabled
        updater.setIncludePrereleases(enabled)
        saveImmediately()
    }

    func checkForUpdates() {
        updater.checkForUpdates()
    }

    func refreshLoginItemStatus() {
        let status = SMAppService.mainApp.status
        if loginItemStatus != status { loginItemStatus = status }
        let enabled = status == .enabled
        if loginEnabled != enabled { loginEnabled = enabled }
        if enabled, loginItemError != nil {
            loginItemError = nil
        }
    }

    func setLoginEnabled(_ enabled: Bool) {
        loginItemError = nil
        Task {
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
                refreshLoginItemStatus()
            } catch {
                refreshLoginItemStatus()
                loginItemError = error.localizedDescription
            }
        }
    }

    func reportRendererError(_ error: Error) {
        rendererError = error.localizedDescription
    }

    private func syncDeferredFieldsIntoPreferences() {
        var next = preferences
        next.cloudCoverageBias = Float(cloudCoverageBias)
        next.cloudShade = Float(cloudShade)
        next.highCloudBias = Float(highCloudBias)
        next.meteorSpeed = Float(max(0.25, min(2.5, meteorSpeed)))
        next.notchHaze = notchHaze
        next.hoverOpenDelay = hoverOpenDelay
        next.widgetRainAreas = widgetRainAreas
        next.desktopWidget = desktopWidgetConfiguration
        next.desktopWidgetEnabled = desktopWidgetConfiguration.enabled
        next.desktopWidgetAnonymizeLocation = desktopWidgetConfiguration.anonymizeLocation
        next.desktopWidgetFloatOnTop = desktopWidgetConfiguration.floatOnTop
        preferences = next
    }

    private func saveImmediately() {
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
        hasPendingDebouncedSave = false
        syncDeferredFieldsIntoPreferences()
        Persistence.save(preferences)
    }

    private func scheduleDebouncedSave() {
        hasPendingDebouncedSave = true
        debouncedSaveTask?.cancel()
        debouncedSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300), tolerance: .milliseconds(50)) } catch { return }
            self?.flushPendingSave()
        }
    }

    func flushPendingSave() {
        debouncedSaveTask?.cancel()
        debouncedSaveTask = nil
        guard hasPendingDebouncedSave else { return }
        hasPendingDebouncedSave = false
        syncDeferredFieldsIntoPreferences()
        Persistence.save(preferences)
    }

    private func persistSnapshotInBackground(_ value: WeatherSnapshot) {
        let logger = logger
        cacheWriteTask?.cancel()
        cacheWriteTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                try Persistence.save(value)
            } catch {
                guard !Task.isCancelled else { return }
                let nsError = error as NSError
                logger.error("Weather cache write failed (\(nsError.domain, privacy: .public) code \(nsError.code)): \(error.localizedDescription, privacy: .private)")
                await MainActor.run { [weak self] in
                    self?.cacheWarning = "Weather is live, but its offline cache couldn't be saved."
                }
            }
        }
    }

    private func refreshDerivedSnapshotState(at date: Date) {
        let nextStale = snapshot?.isStale(at: date) ?? false
        if isStale != nextStale { isStale = nextStale }
        let nextHours = snapshot?.hourly.filter { $0.date > date } ?? []
        if upcomingHours != nextHours { upcomingHours = nextHours }
    }

    private func refreshReferenceScreenMetrics() {
        let screen = NSScreen.screens.first
        let name = screen?.localizedName ?? "Primary display"
        let scale = Double(screen?.backingScaleFactor ?? 1)
        let logicalWidth = screen?.frame.width ?? 1920
        let logicalHeight = screen?.frame.height ?? 1080
        let width = Double(logicalWidth) * scale
        let height = Double(logicalHeight) * scale
        let logicalSize = CGSize(width: logicalWidth, height: logicalHeight)
        let menuBarHeight: CGFloat
        let bottomInset: CGFloat
        if let screen {
            menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
            bottomInset = max(0, screen.visibleFrame.minY - screen.frame.minY)
        } else {
            menuBarHeight = 25
            bottomInset = 0
        }
        if referenceScreenName != name { referenceScreenName = name }
        if referencePixelScale != scale { referencePixelScale = scale }
        if referencePixelWidth != width { referencePixelWidth = width }
        if referencePixelHeight != height { referencePixelHeight = height }
        if referenceLogicalSize != logicalSize { referenceLogicalSize = logicalSize }
        if referenceMenuBarHeight != menuBarHeight { referenceMenuBarHeight = menuBarHeight }
        if referenceBottomInset != bottomInset { referenceBottomInset = bottomInset }
    }

    private func handleCloudTuningChanged() {
        updateScenes()
        scheduleDebouncedSave()
    }

    private func applyCloudTuning(to scene: inout SceneState) {
        scene.cloud = max(0, min(1, scene.cloud + Float(cloudCoverageBias)))
        guard var presentation = scene.cloudPresentation else { return }
        presentation.density = max(18, min(48, presentation.density * Float(0.7 + 0.6 * cloudShade)))
        presentation.erosion = max(0.008, min(0.09, presentation.erosion * Float(1.25 - 0.5 * cloudShade)))
        presentation.highFraction = max(0, min(1, presentation.highFraction + Float(highCloudBias) * 0.5))
        scene.cloudPresentation = presentation
    }

    private func savePreviewEffects() {
        preferences.previewMeteors = previewMeteors
        saveImmediately()
        updateScenes()
    }

    private func handleMeteorSpeedChanged() {
        updatePolicy()
        scheduleDebouncedSave()
    }

    /// Preview-only meteor demo. Live weather never passes through here.
    private func applyPreviewEffects(to scene: inout SceneState) {
        if previewMeteors {
            scene.solar = SolarState.preview(.night, phase: previewMoonPhase)
            if scene.cloud > 0.25 { scene.cloud = 0.12 }
            scene.cloudPresentation?.convection = .zero
        }
    }

    @discardableResult
    private func updateScenes(immediate: Bool = false) -> SolarState? {
        let date = Date()
        var live: SceneState
        if let snapshot, let city {
            live = .live(snapshot: snapshot, city: city, at: date)
        } else {
            live = .preview(kind: .partlyCloudy, time: .day)
            if let city { live.solar = SolarCalculator.state(at: date, latitude: city.latitude, longitude: city.longitude) }
        }
        // Cloud tuning is a preview-look tool only. Live scenes use weather data directly.
        let uptime = ProcessInfo.processInfo.systemUptime
        let needsLiveSolarMotion = (isLivePreview && previewEnvironment.hasObservers)
            || (preferences.wallpaperSource == .live && desktopEnvironment.hasObservers)
        if let city, needsLiveSolarMotion {
            let next = SolarCalculator.state(at: date.addingTimeInterval(120), latitude: city.latitude, longitude: city.longitude)
            if isLivePreview { previewEnvironment.setSolarMotion(from: live.solar, to: next, at: uptime) }
            else { previewEnvironment.clearSolarMotion() }
            if preferences.wallpaperSource == .live { desktopEnvironment.setSolarMotion(from: live.solar, to: next, at: uptime) }
            else { desktopEnvironment.clearSolarMotion() }
        } else {
            previewEnvironment.clearSolarMotion()
            desktopEnvironment.clearSolarMotion()
        }
        previewEnvironment.setScene(previewKind.map {
            var scene = SceneState.preview(kind: $0, time: previewTime, moonPhase: previewMoonPhase,
                                           cloudGenus: previewCloudGenus, cloudDevelopment: previewCloudDevelopment)
            applyCloudTuning(to: &scene)
            applyPreviewEffects(to: &scene)
            return scene
        } ?? live,
                                    immediate: immediate)
        var applied = preferences.wallpaperSource == .live ? live
            : SceneState.preview(kind: preferences.appliedKind, time: preferences.appliedTime,
                                 moonPhase: preferences.appliedMoonPhase ?? .waxingGibbous, cloudGenus: preferences.appliedCloudGenus,
                                 cloudDevelopment: preferences.appliedCloudDevelopment)
        if preferences.wallpaperSource != .live {
            applyCloudTuning(to: &applied)
            if preferences.previewMeteors ?? false {
                applied.solar = SolarState.preview(.night, phase: preferences.appliedMoonPhase ?? .waxingGibbous)
                if applied.cloud > 0.25 { applied.cloud = 0.12 }
                applied.cloudPresentation?.convection = .zero
            }
        }
        desktopEnvironment.setScene(applied, immediate: immediate)
        if wallpaperActive {
            onDesktopWidgetBackdropInvalidated?()
        }
        return city != nil ? live.solar : nil
    }

    private func updateAppIcon(solarOverride: SolarState? = nil) {
        let resolved = AppIconResolver.resolve(
            preferences: preferences,
            snapshot: snapshot,
            city: city,
            now: now,
            solarOverride: solarOverride
        )
        if activeAppIconKey != resolved {
            activeAppIconKey = resolved
            onAppIconKeyChanged?(resolved)
        }
    }

    private func syncDesktop() {
        let wasActive = wallpaperActive
        let hasSource = preferences.wallpaperSource == .preview || canApplyLive
        if preferences.wallpaperEnabled && hasSource {
            desktop.start()
            wallpaperActive = desktop.isRunning
        } else {
            desktop.stop()
            wallpaperActive = false
        }
        if wallpaperActive != wasActive {
            onDesktopWidgetBackdropInvalidated?()
        }
    }

    private func handleSystemWidgetAppearanceChanged(_ snapshot: SystemWidgetAppearanceSnapshot) {
        guard systemWidgetAppearance != snapshot else { return }
        let previousResolved = desktopWidgetState.resolvedAppearance
        systemWidgetAppearance = snapshot
        syncDesktopWidgetState()
        if desktopWidgetState.resolvedAppearance != previousResolved {
            onDesktopWidgetConfigurationChanged?(desktopWidgetConfiguration)
        }
    }

    private func syncDesktopWidgetState() {
        let nextData = WeatherWidgetData.from(
            snapshot: snapshot,
            city: city,
            upcomingHours: upcomingHours,
            isStale: isStale
        )
        let previousKind = desktopWidgetState.data.kind
        let previousDaylight = desktopWidgetState.data.isDaylight
        if desktopWidgetState.data != nextData { desktopWidgetState.data = nextData }
        if desktopWidgetState.configuration != desktopWidgetConfiguration {
            desktopWidgetState.configuration = desktopWidgetConfiguration
        }
        if desktopWidgetState.systemAppearance != systemWidgetAppearance {
            desktopWidgetState.systemAppearance = systemWidgetAppearance
        }
        if desktopWidgetState.timeFormat != timeFormat {
            desktopWidgetState.timeFormat = timeFormat
        }
        if desktopWidgetState.isRefreshing != isFetching {
            desktopWidgetState.isRefreshing = isFetching
        }
        if desktopWidgetState.isLowPower != isLowPower {
            desktopWidgetState.isLowPower = isLowPower
        }
        if desktopWidgetState.isReduceMotion != isReduceMotion {
            desktopWidgetState.isReduceMotion = isReduceMotion
        }
        if desktopWidgetState.isSuspended != isDesktopWidgetSuspended {
            desktopWidgetState.isSuspended = isDesktopWidgetSuspended
        }
        if desktopWidgetState.thermalState != thermalState {
            desktopWidgetState.thermalState = thermalState
        }
        if previousKind != nextData.kind || previousDaylight != nextData.isDaylight {
            onDesktopWidgetConfigurationChanged?(desktopWidgetConfiguration)
        }
    }

    private var hasActiveRenderSurface: Bool {
        wallpaperActive || previewEnvironment.hasObservers
    }

    private func idleWakeInterval(at current: Date) -> TimeInterval {
        var nextDeadline = current.addingTimeInterval(15 * 60)
        if nextRefresh > current, nextRefresh < nextDeadline {
            nextDeadline = nextRefresh
        }
        if let snapshot {
            if !snapshot.isStale(at: current), snapshot.expiresAt > current, snapshot.expiresAt < nextDeadline {
                nextDeadline = snapshot.expiresAt
            }
            if let nextHour = snapshot.hourly.first(where: { $0.date > current })?.date, nextHour < nextDeadline {
                nextDeadline = nextHour
            }
        }
        return max(30, nextDeadline.timeIntervalSince(current))
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        guard city != nil, !sleeping, !sessionInactive else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let current = Date()
                self.now = current
                let previousStale = self.isStale
                let previousHours = self.upcomingHours
                self.refreshDerivedSnapshotState(at: current)
                let activeSurface = self.hasActiveRenderSurface
                if activeSurface {
                    // Use immediate solar update for routine 60s clock ticks so we don't trigger
                    // a 6-second un-cached 30 fps raymarch transition every minute; live solar
                    // motion (`setSolarMotion`) already interpolates the sun continuously.
                    let solar = self.updateScenes(immediate: true)
                    self.updateAppIcon(solarOverride: solar)
                } else {
                    self.updateAppIcon()
                }
                if previousStale != self.isStale || previousHours != self.upcomingHours {
                    self.syncDesktopWidgetState()
                    self.onMenuBarStateChanged?()
                }
                if current >= self.nextRefresh { self.refresh() }
                let sleepDuration: Duration
                let tolerance: Duration
                if activeSurface {
                    sleepDuration = .seconds(60)
                    tolerance = .seconds(10)
                } else {
                    // When no desktop or preview surface is rendering, sleep until the next
                    // weather refresh or forecast boundary so macOS App Nap can engage cleanly.
                    let seconds = self.idleWakeInterval(at: current)
                    sleepDuration = .seconds(seconds)
                    tolerance = .seconds(min(30, max(5, seconds * 0.1)))
                }
                do { try await Task.sleep(for: sleepDuration, tolerance: tolerance) } catch { return }
            }
        }
    }

    private func updatePolicy() {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let onBattery = PowerMonitor.isOnBattery
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if isLowPower != lowPower { isLowPower = lowPower }
        if isOnBattery != onBattery { isOnBattery = onBattery }
        if isReduceMotion != reduceMotion { isReduceMotion = reduceMotion }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermalState != thermal { thermalState = thermal }
        let widgetSuspended = sleeping || sessionInactive
        if isDesktopWidgetSuspended != widgetSuspended { isDesktopWidgetSuspended = widgetSuspended }
        syncDesktopWidgetState()
        let efficient = preferences.efficientRendering || onBattery || lowPower || thermal == .serious || thermal == .critical
        let screensCount = NSScreen.screens.count
        var policy = RenderPolicy()
        policy.framesPerSecond = efficient ? 15 : 30
        // Bound total fragment work as displays are attached, not just per-display resolution.
        policy.maximumDimension = (efficient ? 1600 : 2560) / sqrt(CGFloat(max(1, screensCount)))
        policy.particleScale = efficient ? 0.5 : 1
        policy.animated = preferences.animationsEnabled && !reduceMotion && thermal != .critical
        policy.suspended = sleeping || sessionInactive
        policy.permitsLightning = !reduceMotion && !MADimFlashingLightsEnabled() && !efficient
            && (preferences.lightningEnabled ?? true)
        policy.bloom = preferences.bloomEnabled ?? true
        policy.bloomDownsample = efficient ? 8 : 4
        policy.cloudDownsample = policy.cloudRenderMode == .baked6Way ? (efficient ? 2 : 1) : (efficient ? 4 : 2)
        policy.cloudSteps = efficient ? 20 : 48
        policy.meteorSpeed = Float(max(0.25, min(2.5, meteorSpeed)))
        policy.permitsMeteors = preferences.meteorsEnabled ?? true
        var resolvedRainAreas = widgetOverlayPreviewAreas ?? widgetRainAreas
        if !isEditingWidgetOverlay,
           desktopWidgetConfiguration.enabled,
           desktopWidgetConfiguration.includeInWidgetRain,
           let widgetRain = liveDesktopWidgetRainArea,
           resolvedRainAreas.count < WidgetRainArea.maximumCount {
            resolvedRainAreas.append(widgetRain)
        }
        policy.widgetRainAreas = resolvedRainAreas
        policy.showsWidgetGuide = isEditingWidgetOverlay ? false : showsWidgetGuide
        policy.notchHaze = notchHaze
        desktopEnvironment.setPolicy(policy)
        var previewPolicy = policy
        previewPolicy.maximumDimension = min(1440, policy.maximumDimension)
        previewEnvironment.setPolicy(previewPolicy)
        if displayCount != screensCount { displayCount = screensCount }
        let nextDescription: String
        if thermal == .critical { nextDescription = "Paused to let your Mac cool down" }
        else if reduceMotion { nextDescription = "Still frame · Reduce Motion" }
        else if !preferences.animationsEnabled { nextDescription = "Animation paused" }
        else if thermal == .serious { nextDescription = "15 fps · Thermal protection" }
        else if lowPower { nextDescription = "15 fps · Low Power Mode" }
        else if onBattery { nextDescription = "15 fps · Battery power" }
        else if efficient { nextDescription = "15 fps · Energy saver" }
        else { nextDescription = "30 fps · Adaptive resolution" }
        if powerDescription != nextDescription { powerDescription = nextDescription }
    }

    private func observeLifecycle() {
        func observe(_ center: NotificationCenter, _ name: Notification.Name,
                     _ action: @escaping @MainActor (AppModel) -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if let self { action(self) } }
            }
            observerRegistry.add(center: center, token: token)
        }
        let system = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        dimFlashingLightsObserver?.invalidate()
        dimFlashingLightsObserver = LocalCFNotificationObserver(
            name: CFNotificationName(kMADimFlashingLightsChangedNotification)
        ) { [weak self] in
            self?.updatePolicy()
        }
        observe(system, .NSProcessInfoPowerStateDidChange) { $0.updatePolicy() }
        observe(system, ProcessInfo.thermalStateDidChangeNotification) { $0.updatePolicy() }
        observe(system, NSApplication.didChangeScreenParametersNotification) {
            $0.refreshReferenceScreenMetrics()
            $0.updatePolicy()
            $0.desktop.reconcileScreensIfRunning()
            $0.onScreenParametersChanged?()
            $0.wallpaperActive = $0.desktop.isRunning
        }
        observe(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { $0.updatePolicy() }
        observe(workspace, NSWorkspace.willSleepNotification) { $0.systemSleeping = true; $0.handleActivityChange() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.displaysSleeping = true; $0.handleActivityChange() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.systemSleeping = false; $0.handleActivityChange() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.displaysSleeping = false; $0.handleActivityChange() }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.setSessionInactive(true) }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.setSessionInactive(false) }
    }

    private func setSessionInactive(_ value: Bool) {
        sessionInactive = value
        handleActivityChange()
    }

    private func handleActivityChange() {
        updatePolicy()
        if sleeping || sessionInactive {
            heartbeat?.cancel()
            weatherTask?.cancel()
            weatherTask = nil
            isFetching = false
            syncDesktopWidgetState()
        } else {
            let wakeTime = Date()
            now = wakeTime
            refreshDerivedSnapshotState(at: wakeTime)
            let solar = updateScenes(immediate: true)
            updateAppIcon(solarOverride: solar)
            startHeartbeat()
        }
    }
}

private final class NotificationObserverRegistry {
    private var entries: [(NotificationCenter, NSObjectProtocol)] = []

    func add(center: NotificationCenter, token: NSObjectProtocol) {
        entries.append((center, token))
    }

    func removeAll() {
        for (center, token) in entries {
            center.removeObserver(token)
        }
        entries.removeAll()
    }

    deinit {
        removeAll()
    }
}

/// Owns a local `CFNotificationCenter` registration and unregisters unconditionally in `deinit`,
/// preventing dangling raw-pointer callbacks if the owning model is deallocated without `stop()`.
private final class LocalCFNotificationObserver {
    private let name: CFNotificationName
    private let onNotify: @MainActor @Sendable () -> Void
    private var active = true

    init(name: CFNotificationName, onNotify: @escaping @MainActor @Sendable () -> Void) {
        self.name = name
        self.onNotify = onNotify
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetLocalCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let box = Unmanaged<LocalCFNotificationObserver>.fromOpaque(observer).takeUnretainedValue()
                let callback = box.onNotify
                Task { @MainActor in callback() }
            },
            name.rawValue,
            nil,
            .deliverImmediately
        )
    }

    func invalidate() {
        guard active else { return }
        active = false
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetLocalCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            name,
            nil
        )
    }

    deinit {
        invalidate()
    }
}
