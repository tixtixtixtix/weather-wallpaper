import AppKit
import SwiftUI
import XCTest
import WeatherCore
@testable import WeatherWallpaper

final class WindowTests: XCTestCase {
    @MainActor
    func testMoonlitHazePreferencesHostWithoutStartingBackgroundWork() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = AppModel()
        let host = NSHostingView(rootView: PreferencesView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 580),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(host.fittingSize.width, 660)
        XCTAssertGreaterThanOrEqual(host.fittingSize.height, 480)
        XCTAssertFalse(window.isRestorable)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertTrue(SettingsWindowCoordinator.shared.isSettingsWindow(window))
        XCTAssertFalse(model.isFetching)
        XCTAssertFalse(model.wallpaperActive)
        XCTAssertFalse(window.isVisible)
        window.contentView = nil
        window.close()
        SettingsWindowCoordinator.shared.resetForTesting()
    }

    func testSettingsNavigationHistoryTracksBackForwardAndWidgetMutations() {
        var history = SettingsNavigationHistory()
        XCTAssertEqual(history.current, .general)
        XCTAssertFalse(history.canGoBack)
        XCTAssertFalse(history.canGoForward)

        history.navigate(to: .general)
        XCTAssertEqual(history.entries, [.general])

        history.navigate(to: .playback)
        history.navigate(to: .sky)
        history.navigate(to: .notchHaze)
        XCTAssertTrue(history.canGoBack)
        XCTAssertFalse(history.canGoForward)

        XCTAssertEqual(history.goBack(), .sky)
        XCTAssertEqual(history.goBack(), .playback)
        XCTAssertTrue(history.canGoForward)
        XCTAssertEqual(history.goForward(), .sky)

        // Navigating to a new pane trims forward history.
        history.navigate(to: .widgetRain)
        XCTAssertFalse(history.canGoForward)
        XCTAssertEqual(history.entries, [.general, .playback, .sky, .widgetRain])

        // Adding the first widget area replaces the empty placeholder cleanly.
        history.didAddWidgetArea(at: 0, previousCount: 0)
        XCTAssertEqual(history.current, .widgetArea(0))
        XCTAssertEqual(history.entries, [.general, .playback, .sky, .widgetArea(0)])

        // Adding a second widget area pushes it onto history.
        history.didAddWidgetArea(at: 1, previousCount: 1)
        XCTAssertEqual(history.current, .widgetArea(1))
        XCTAssertEqual(history.goBack(), .widgetArea(0))
        XCTAssertEqual(history.goForward(), .widgetArea(1))

        // Removing Widget 1 shifts Widget 2 down to index 0 without invalid indices.
        history.didRemoveWidgetArea(at: 0, remainingCount: 1)
        XCTAssertEqual(history.current, .widgetArea(0))
        XCTAssertEqual(history.entries, [.general, .playback, .sky, .widgetArea(0)])

        // Removing the last remaining widget area returns to the empty Widget Rain pane.
        history.didRemoveWidgetArea(at: 0, remainingCount: 0)
        XCTAssertEqual(history.current, .widgetRain)
        XCTAssertEqual(history.goBack(), .sky)
        XCTAssertEqual(history.goForward(), .widgetRain)

        // Removing all widget areas cleans every widget entry.
        history.didAddWidgetArea(at: 0, previousCount: 0)
        history.didAddWidgetArea(at: 1, previousCount: 1)
        history.didRemoveAllWidgetAreas()
        XCTAssertEqual(history.current, .widgetRain)
        XCTAssertFalse(history.entries.contains { $0.widgetIndex != nil })
    }

    func testSettingsPaneSymbolsAndGeneralGearIconExist() {
        XCTAssertEqual(SettingsPane.general.systemImage, "gear")
        let panes: [SettingsPane] = [.general, .weather, .playback, .sky, .notchHaze, .desktopWidget, .widgetRain, .widgetArea(0), .about]
        for pane in panes {
            XCTAssertFalse(pane.iconAssetName.isEmpty, "Missing icon asset name for \(pane.title)")
            XCTAssertNotNil(NSImage(systemSymbolName: pane.systemImage, accessibilityDescription: nil),
                            "Missing SF Symbol \(pane.systemImage) for \(pane.title)")
        }

        let rowSymbols = [
            "arrow.up.forward.app", "exclamationmark.triangle", "xmark.octagon",
            "menubar.rectangle", "cursorarrow.motionlines", "timer", "dock.rectangle", "clock",
            "square.stack", "display", "display.2", "desktopcomputer",
            "macwindow.on.rectangle", "rectangle.on.rectangle", "eye.slash", "pin",
            "aspectratio", "lock", "cloud.rain", "arrow.counterclockwise",
            "paintbrush", "eyedropper", "slider.horizontal.3", "video.slash", "hand.tap",
            "mappin.and.ellipse", "globe", "cloud.sun", "thermometer.medium",
            "clock.arrow.circlepath", "cloud.fill", "moonphase.waxing.gibbous",
            "arrow.up.right", "safari",
            "play.circle", "leaf", "gauge.with.needle", "bolt", "sun.max",
            "cloud", "cloud.bolt", "moon.stars", "shadow", "cloud.fog",
            "sparkles", "gauge.medium",
            "moon.haze", "macbook", "circle.lefthalf.filled",
            "square.dashed", "drop", "drop.fill", "viewfinder",
            "macwindow", "plus", "square", "rectangle", "square.grid.2x2", "rectangle.grid.2x2",
            "arrow.uturn.backward", "arrow.uturn.forward", "grid",
            "arrow.right.to.line", "arrow.down.to.line", "arrow.left.and.right",
            "arrow.up.and.down", "rectangle.roundedtop",
            "plus.square", "plus.square.on.square", "trash", "trash.slash",
            "moon.circle", "doc.text.magnifyingglass", "power",
            "arrow.down.circle", "arrow.triangle.2.circlepath", "wrench.and.screwdriver",
            "forward.end", "exclamationmark.shield.fill", "checkmark.circle.fill",
        ]
        for symbol in rowSymbols {
            XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
                            "Missing detail-row SF Symbol \(symbol)")
        }
    }

    func testSettingsNavigationHistorySupportsAboutAndReconcilesWidgetAreas() {
        var history = SettingsNavigationHistory()
        history.navigate(to: .weather)
        XCTAssertEqual(history.current, .weather)
        history.navigate(to: .about)
        XCTAssertEqual(history.current, .about)
        XCTAssertEqual(history.goBack(), .weather)
        XCTAssertEqual(history.goBack(), .general)
        XCTAssertEqual(history.goForward(), .weather)
        XCTAssertEqual(history.goForward(), .about)

        history.navigate(to: .widgetArea(2))
        history.reconcile(widgetAreaCount: 1)
        XCTAssertEqual(history.current, .widgetArea(0))

        history.reconcile(widgetAreaCount: 0)
        XCTAssertEqual(history.current, .widgetRain)
    }

    @MainActor
    func testSettingsWindowCoordinatorTracksIntentAndInvokesOpenHandler() {
        let coordinator = SettingsWindowCoordinator.shared
        coordinator.resetForTesting()
        defer { coordinator.resetForTesting() }

        XCTAssertFalse(coordinator.hasUserRequestedOpen)
        var openCount = 0
        coordinator.openWindowHandler = { openCount += 1 }
        coordinator.openSettings()

        XCTAssertTrue(coordinator.hasUserRequestedOpen)
        XCTAssertEqual(openCount, 1)
    }

    func testHoverOpenDelayClampingAndFormatting() {
        XCTAssertEqual(HoverOpenDelay.clamped(.nan), 0.0)
        XCTAssertEqual(HoverOpenDelay.clamped(.infinity), 0.0)
        XCTAssertEqual(HoverOpenDelay.clamped(-.infinity), 0.0)
        XCTAssertEqual(HoverOpenDelay.clamped(-0.5), 0.0)
        XCTAssertEqual(HoverOpenDelay.clamped(0.25), 0.25, accuracy: 0.0001)
        XCTAssertEqual(HoverOpenDelay.clamped(1.5), 0.5)

        XCTAssertTrue(HoverOpenDelay.isInstant(0.0))
        XCTAssertTrue(HoverOpenDelay.isInstant(0.0005))
        XCTAssertFalse(HoverOpenDelay.isInstant(0.05))
        XCTAssertEqual(HoverOpenDelay.formatted(0.0), "Instant")
        XCTAssertEqual(HoverOpenDelay.formatted(0.25), "0.25s")
    }

    func testHoverPopoverInteractionCoversInstantDelayedClickAndSheetSafety() {
        var interaction = HoverPopoverInteraction(isEnabled: false, openDelay: 0.0)
        XCTAssertEqual(interaction.statusItemEntered(), [])
        XCTAssertEqual(interaction.statusItemExited(), [])
        XCTAssertEqual(interaction.statusItemClicked(), [.cancelClose, .open])
        XCTAssertTrue(interaction.isOpen)
        XCTAssertEqual(interaction.statusItemClicked(), [.cancelClose, .close])
        XCTAssertFalse(interaction.isOpen)

        XCTAssertEqual(interaction.setEnabled(true), [])
        XCTAssertEqual(interaction.statusItemEntered(), [.cancelClose, .open])
        XCTAssertTrue(interaction.isOpen)
        XCTAssertEqual(interaction.statusItemExited(), [.scheduleClose])
        XCTAssertEqual(interaction.popoverEntered(), [.cancelClose])
        XCTAssertEqual(interaction.setSheetPresented(true), [.cancelClose])
        XCTAssertEqual(interaction.popoverExited(), [], "Sheet presentation must keep popover open")
        XCTAssertEqual(interaction.closeTimerFired(), [])
        XCTAssertEqual(interaction.setSheetPresented(false), [.scheduleClose])
        XCTAssertEqual(interaction.closeTimerFired(), [.close])
        XCTAssertFalse(interaction.isOpen)

        XCTAssertEqual(interaction.setOpenDelay(0.25), [])
        XCTAssertEqual(interaction.statusItemEntered(), [.cancelClose, .scheduleOpen])
        XCTAssertTrue(interaction.isOpenScheduled)
        XCTAssertFalse(interaction.isOpen)
        XCTAssertEqual(interaction.statusItemExited(), [.cancelOpen])
        XCTAssertFalse(interaction.isOpenScheduled)
        XCTAssertEqual(interaction.openTimerFired(), [])

        XCTAssertEqual(interaction.statusItemEntered(), [.cancelClose, .scheduleOpen])
        XCTAssertEqual(interaction.openTimerFired(), [.open])
        XCTAssertTrue(interaction.isOpen)
        XCTAssertEqual(interaction.popoverDidCloseExternally(), [.cancelClose])
        XCTAssertFalse(interaction.isOpen)

        XCTAssertEqual(interaction.statusItemEntered(), [.cancelClose, .scheduleOpen])
        XCTAssertEqual(interaction.setOpenDelay(0.0), [.cancelOpen, .open])
        XCTAssertTrue(interaction.isOpen)
        XCTAssertEqual(interaction.popoverDidCloseExternally(), [.cancelClose])

        XCTAssertEqual(interaction.setOpenDelay(0.3), [])
        XCTAssertEqual(interaction.statusItemEntered(), [.cancelClose, .scheduleOpen])
        XCTAssertEqual(interaction.setEnabled(false), [.cancelClose, .cancelOpen])
        XCTAssertFalse(interaction.isOpenScheduled)
    }

    @MainActor
    func testShowInDockKeepsRegularPolicyAndRestoresSettingsOnPolicyToggle() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var policies: [NSApplication.ActivationPolicy] = []
        var settingsRestores = 0
        let presence = WindowPresenceController(
            setPolicy: { policies.append($0) },
            restoreSettingsIfVisible: { settingsRestores += 1 }
        )
        let main = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false

        presence.track(main)
        XCTAssertEqual(policies, [.regular])

        presence.setKeepInDock(true)
        presence.setKeepInDock(true)
        XCTAssertEqual(policies, [.regular, .regular])
        XCTAssertEqual(settingsRestores, 1)

        main.close()
        XCTAssertEqual(policies, [.regular, .regular], "Show in Dock must keep Dock visible when main window closes")

        presence.setKeepInDock(false)
        XCTAssertEqual(policies, [.regular, .regular, .accessory])
        XCTAssertEqual(settingsRestores, 2)

        presence.setKeepInDock(true)
        XCTAssertEqual(policies, [.regular, .regular, .accessory, .regular])
        XCTAssertEqual(settingsRestores, 3)
    }

    func testMenuBarAndDockPreferencesPersistCompatibly() throws {
        let decodedDefault = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(Preferences()))
        XCTAssertNil(decodedDefault.menuBarStyle)
        XCTAssertEqual(decodedDefault.resolvedMenuBarStyle, .capsule)
        XCTAssertFalse(decodedDefault.resolvedOpenOnHover)
        XCTAssertEqual(decodedDefault.resolvedHoverOpenDelay, 0.0)
        XCTAssertFalse(decodedDefault.resolvedShowInDock)

        var custom = Preferences()
        custom.menuBarStyle = .popover
        custom.openOnHover = true
        custom.hoverOpenDelay = 0.35
        custom.showInDock = true
        let roundTrip = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(roundTrip.resolvedMenuBarStyle, .popover)
        XCTAssertTrue(roundTrip.resolvedOpenOnHover)
        XCTAssertEqual(roundTrip.resolvedHoverOpenDelay, 0.35, accuracy: 0.0001)
        XCTAssertTrue(roundTrip.resolvedShowInDock)
    }

    @MainActor
    func testAdaptiveFramePacingTargetsCalmSkiesAndRampsUpForMotion() {
        var policy = RenderPolicy()
        var clearNight = SceneState.preview(kind: .clear, time: .night)
        clearNight.cloud = 0
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: clearNight, policy: policy,
                                                           transitioning: false, meteorActive: false), 1.0 / 6.0, accuracy: 0.0001)
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: clearNight, policy: policy,
                                                           transitioning: false, meteorActive: true), 0)
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: clearNight, policy: policy,
                                                           transitioning: true, meteorActive: false), 0)
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: .preview(kind: .clear, time: .day), policy: policy,
                                                           transitioning: false, meteorActive: false), 1.0 / 15.0, accuracy: 0.0001)
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: .preview(kind: .partlyCloudy, time: .day), policy: policy,
                                                           transitioning: false, meteorActive: false), 1.0 / 15.0, accuracy: 0.0001)
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: .preview(kind: .rain, time: .day), policy: policy,
                                                           transitioning: false, meteorActive: false), 0)
        var lightDrizzle = SceneState.preview(kind: .rain, time: .day)
        lightDrizzle.rain = 0.16
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: lightDrizzle, policy: policy,
                                                           transitioning: false, meteorActive: false), 0)
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: .preview(kind: .snow, time: .night), policy: policy,
                                                           transitioning: false, meteorActive: false), 0)
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: .preview(kind: .thunderstorm, time: .night), policy: policy,
                                                           transitioning: false, meteorActive: false), 0)
        policy.showsWidgetGuide = true
        XCTAssertEqual(WeatherRenderer.targetFrameInterval(scene: clearNight, policy: policy,
                                                           transitioning: false, meteorActive: false), 0)
    }

    func testMoonlitHazePreferencesAndUniformsStayCompatible() throws {
        var preferences = try JSONDecoder().decode(Preferences.self,from: JSONEncoder().encode(Preferences()))
        XCTAssertNil(preferences.notchHaze)
        var configuration = NotchHazeConfiguration()
        configuration.layout = .compact; configuration.intensity = .nan
        XCTAssertEqual(configuration.sanitized.intensity,0.75)
        configuration.intensity = 4
        XCTAssertEqual(configuration.sanitized.intensity,1)
        configuration.intensity = -1
        XCTAssertEqual(configuration.sanitized.intensity,0)
        configuration.intensity = 0.65; preferences.notchHaze = configuration
        let restored = try JSONDecoder().decode(Preferences.self,from: JSONEncoder().encode(preferences))
        XCTAssertEqual(restored.notchHaze,configuration)
        XCTAssertEqual(MemoryLayout<MoonlitHazeUniforms>.stride,32)
        XCTAssertEqual(MemoryLayout<ShaderUniforms>.stride,256)
        let compact = MoonlitHazeUniforms(configuration: configuration,seconds: 360000)
        XCTAssertEqual(compact.appearance.x,0.65); XCTAssertEqual(compact.appearance.y,0)
        XCTAssertTrue((0..<4).allSatisfy { compact.motion[$0] >= 0 && compact.motion[$0] < 1 })
        configuration.enabled = false
        XCTAssertEqual(MoonlitHazeUniforms(configuration: configuration).appearance.x,0)
    }

    func testMoonlitHazeLayoutTransitionsAreContinuousAndPauseSnapsWithoutATimer() {
        var transition = NotchHazeTransition(), configuration = NotchHazeConfiguration()
        configuration.layout = .compact
        let compact = transition.value(configuration: configuration,at: 10,animated: true)
        XCTAssertEqual(compact.y,0)
        configuration.layout = .expanded
        XCTAssertEqual(transition.value(configuration: configuration,at: 10.1,animated: true),compact)
        let middle = transition.value(configuration: configuration,at: 10.4,animated: true)
        XCTAssertGreaterThan(middle.y,0); XCTAssertLessThan(middle.y,1)
        configuration.layout = .compact
        XCTAssertEqual(transition.value(configuration: configuration,at: 10.4,animated: true),middle,"Retarget without a jump")
        XCTAssertEqual(transition.value(configuration: configuration,at: 11.4,animated: true).y,0)
        configuration.layout = .expanded
        XCTAssertEqual(transition.value(configuration: configuration,at: 11.4,animated: false).y,1)
        configuration.enabled = false
        XCTAssertEqual(transition.value(configuration: configuration,at: 11.4,animated: false).x,0)
    }

    func testWidgetLayoutCacheReusesBytesAndInvalidatesEveryRelevantInput() {
        var cache = WidgetRainLayoutCache()
        var area = WidgetRainArea(); area.enabled = true
        var areas = [area], height: Float = 1000
        var guide = false, animated = true
        func check(_ expectedGeneration: Int) {
            let packed = cache.uniforms(areas: areas,screenHeight: height,guide: guide,animated: animated)
            XCTAssertEqual(packed.vectors,WidgetRainLayoutUniforms(areas: areas,screenHeight: height,guide: guide,animated: animated).vectors)
            XCTAssertEqual(cache.generation,expectedGeneration)
        }
        for _ in 0..<100 { check(1) }
        var secondDisplay = WidgetRainLayoutCache()
        let secondary = secondDisplay.uniforms(areas: areas,screenHeight: 720,guide: true,animated: false)
        XCTAssertEqual(secondary.vectors,WidgetRainLayoutUniforms(areas: areas,screenHeight: 720,guide: true,animated: false).vectors)
        XCTAssertEqual(cache.generation,1,"Each renderer keeps independent display-sized bytes")
        areas[0].x = 0.3; check(2)
        height = 500; check(3)
        guide = true; check(4)
        animated = false; check(5)
        areas[0].enabled = false; check(6)
        areas = []; check(7)
        area.y = 4 // The conservative bound must use the sanitized GPU rectangle.
        areas = [area]; check(8)
        let packed = cache.uniforms(areas: areas,screenHeight: height,guide: guide,animated: animated)
        XCTAssertEqual(packed.vectors[0].w,packed.vectors[1].y)
    }

    func testWidgetAreaIsOptionalClampedAndPersistsWithoutDiskWrites() throws {
        var preferences = try JSONDecoder().decode(Preferences.self,from: JSONEncoder().encode(Preferences()))
        XCTAssertNil(preferences.widgetRainArea)
        XCTAssertFalse(WidgetRainArea().enabled)
        var area = WidgetRainArea()
        area.enabled = true; area.width = 2; area.height = -1
        area.x = 0.8; area.y = .infinity; area.cornerRadius = .nan
        area = area.sanitized
        XCTAssertEqual(area.width,1); XCTAssertEqual(area.height,0.02)
        XCTAssertEqual(area.x,0); XCTAssertEqual(area.y,0); XCTAssertEqual(area.cornerRadius,24)
        preferences.widgetRainArea = area
        let restored = try JSONDecoder().decode(Preferences.self,from: JSONEncoder().encode(preferences))
        XCTAssertEqual(restored.widgetRainArea,area)
        XCTAssertEqual(MemoryLayout<WidgetRainUniforms>.stride,32)
        let uniforms = WidgetRainUniforms(area: area,screenHeight: 1000,guide: true,animated: false)
        XCTAssertEqual(uniforms.options.x,0.024,accuracy: 0.00001)
        XCTAssertEqual(uniforms.options.z,1); XCTAssertEqual(uniforms.options.w,0)
    }

    func testMultipleWidgetAreasMigrateAndPackWithinTheGPULimit() throws {
        var preferences = Preferences()
        var original = WidgetRainArea(); original.enabled = true
        preferences.widgetRainArea = original
        XCTAssertEqual(preferences.resolvedWidgetRainAreas,[original])
        preferences.widgetRainAreas = []
        XCTAssertEqual(preferences.resolvedWidgetRainAreas,[],"Removing all areas must not restore the legacy area")
        var second = original; second.x = 0.5; second.cornerRadius = 40
        preferences.widgetRainAreas = [original,second]
        let restored = try JSONDecoder().decode(Preferences.self,from: JSONEncoder().encode(preferences))
        XCTAssertEqual(restored.resolvedWidgetRainAreas,[original,second])
        let packed = WidgetRainLayoutUniforms(areas: restored.resolvedWidgetRainAreas,
            screenHeight: 1000,guide: true,animated: true)
        XCTAssertEqual(packed.count,2); XCTAssertTrue(packed.showsGuide)
        XCTAssertEqual(packed.vectors.count*MemoryLayout<SIMD4<Float>>.stride,784)
        XCTAssertEqual(packed.vectors[3].x,0.5); XCTAssertEqual(packed.vectors[4].x,0.04,accuracy: 0.00001)
        original.enabled = false
        XCTAssertEqual(WidgetRainLayoutUniforms(areas: [original,second],screenHeight: 1000,guide: false,animated: false).count,1)
        preferences.widgetRainAreas = Array(repeating: second,count: 100)
        XCTAssertEqual(preferences.resolvedWidgetRainAreas.count,24)
        XCTAssertEqual(RainRenderingBudget.rainCount(intensity: 1,scale: 1),5200)
        XCTAssertEqual(RainRenderingBudget.rainCount(intensity: 1,scale: 0.5),2600)
        XCTAssertEqual(RainRenderingBudget.rainCount(intensity: 0,scale: 1),0)
    }

    func testDisplayLinkCadenceAndMeteorImminenceThrottleCalmSkies() {
        XCTAssertEqual(WeatherRenderer.preferredDisplayLinkFPS(for: 1.0 / 6.0, maxFPS: 30), 6)
        XCTAssertEqual(WeatherRenderer.preferredDisplayLinkFPS(for: 1.0 / 15.0, maxFPS: 30), 15)
        XCTAssertEqual(WeatherRenderer.preferredDisplayLinkFPS(for: 0, maxFPS: 30), 30)
        XCTAssertEqual(WeatherRenderer.preferredDisplayLinkFPS(for: 1.0 / 15.0, maxFPS: 15), 15)
        XCTAssertEqual(WeatherRenderer.preferredDisplayLinkFPS(for: 1.0 / 6.0, maxFPS: 15), 6)

        // Ensure imminence ramps up ahead of active meteor streaks and stays calm between cycles.
        var sawActive = false
        var sawCalm = false
        for step in 0..<280 {
            let t = Double(step) * 0.1
            if MeteorAppearance.sample(at: t, aspect: 1.6, speed: 1) != nil {
                sawActive = true
                XCTAssertTrue(MeteorAppearance.isActiveOrImminent(at: t, speed: 1))
                XCTAssertTrue(MeteorAppearance.isActiveOrImminent(at: max(0, t - 0.15), speed: 1))
            } else if !MeteorAppearance.isActiveOrImminent(at: t, speed: 1) {
                sawCalm = true
            }
        }
        XCTAssertTrue(sawActive)
        XCTAssertTrue(sawCalm)
    }

    @MainActor
    func testDevelopmentAndGenusSelectionAreExclusiveAndResetForLive() async {
        let model = AppModel()
        model.previewKind = .partlyCloudy
        model.previewCloudGenus = .cumulus
        model.previewCloudDevelopment = .toweringCumulus
        XCTAssertNil(model.previewCloudGenus)
        model.previewCloudGenus = .cirrus
        XCTAssertNil(model.previewCloudDevelopment)
        model.previewCloudDevelopment = .toweringCumulus
        model.previewKind = .rain
        XCTAssertNil(model.previewCloudDevelopment)
        model.previewKind = .thunderstorm
        model.previewCloudDevelopment = .developingThunderstorm
        model.previewKind = nil
        XCTAssertNil(model.previewCloudDevelopment)
        XCTAssertFalse(model.wallpaperActive)
        XCTAssertFalse(model.isFetching)
    }

    func testPreferencesKeepOldUnknownKeysAndPersistDevelopmentWithoutDiskWrites() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Preferences())) as? [String: Any])
        // Old reserved keys must be ignored rather than rejecting the whole file.
        object["contrailsEnabled"] = true
        let data = try JSONSerialization.data(withJSONObject: object)
        var decoded = try JSONDecoder().decode(Preferences.self,from: data)
        XCTAssertNil(decoded.appliedCloudDevelopment)
        decoded.appliedCloudDevelopment = .toweringCumulus
        decoded.appliedCloudGenus = .cumulus
        let encoded = try JSONEncoder().encode(decoded)
        let roundTrip = try JSONDecoder().decode(Preferences.self,from: encoded)
        XCTAssertEqual(roundTrip.appliedCloudDevelopment,.toweringCumulus)
        XCTAssertEqual(roundTrip.appliedCloudGenus,.cumulus)
        XCTAssertFalse(String(decoding: encoded,as: UTF8.self).contains("contrails"))
    }
    @MainActor
    func testCloudPreviewSelectionResetsWhenTheWeatherIsIncompatible() async {
        let model = AppModel()
        model.previewKind = .partlyCloudy
        model.previewCloudGenus = .cirrocumulus
        model.previewKind = .rain
        XCTAssertNil(model.previewCloudGenus)
        XCTAssertFalse(model.isFetching)
        model.previewCloudGenus = .nimbostratus
        model.previewKind = nil
        XCTAssertNil(model.previewCloudGenus)
    }

    @MainActor
    func testWeatherPopoverUsesNativeCompactLayoutWithoutStartingWork() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = AppModel()
        XCTAssertEqual(model.menuBarStyle, .capsule)

        let emptyHost = NSHostingView(
            rootView: WeatherMenuView(model: model, usesStandaloneSurface: true, styleOverride: .capsule)
        )
        emptyHost.layoutSubtreeIfNeeded()
        XCTAssertEqual(emptyHost.fittingSize.height, WeatherMenuView.capsuleHeight, accuracy: 2)
        XCTAssertGreaterThan(emptyHost.fittingSize.width, 180)
        XCTAssertLessThan(emptyHost.fittingSize.width, 460)

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let hours: [HourlyOutlook] = (1...6).map { offset in
            let isEven = offset % 2 == 0
            let kind: WeatherKind = isEven ? .clear : .rain
            let symbol = offset == 6 ? "moon.stars.fill" : (isEven ? "sun.max.fill" : "cloud.rain.fill")
            return HourlyOutlook(
                date: base.addingTimeInterval(Double(offset) * 3600),
                kind: kind,
                symbolName: symbol,
                temperatureCelsius: Double(21 - offset),
                precipitationChance: isEven ? 0.0 : 0.65
            )
        }
        let snapshot = WeatherSnapshot(
            cityID: "51.5,-0.1",
            observedAt: base,
            fetchedAt: base,
            expiresAt: base.addingTimeInterval(900),
            kind: .partlyCloudy,
            conditionDescription: "Partly Cloudy",
            symbolName: "cloud.sun.fill",
            temperatureCelsius: 19,
            cloudCover: 0.4,
            precipitationMillimetersPerHour: 0,
            windMetersPerSecond: 3.5,
            windDirectionDegrees: 180,
            visibilityMeters: 10_000,
            hourly: hours,
            provider: .openMeteo
        )
        let populatedLight = NSHostingView(
            rootView: WeatherMenuView(
                model: model,
                usesStandaloneSurface: true,
                styleOverride: .capsule,
                snapshotOverride: snapshot,
                upcomingHoursOverride: hours
            ).preferredColorScheme(.light)
        )
        populatedLight.layoutSubtreeIfNeeded()
        XCTAssertEqual(populatedLight.fittingSize.height, WeatherMenuView.capsuleHeight, accuracy: 2)
        XCTAssertGreaterThan(populatedLight.fittingSize.width, 380)
        XCTAssertLessThan(populatedLight.fittingSize.width, 620)

        let populatedDark = NSHostingView(
            rootView: WeatherMenuView(
                model: model,
                usesStandaloneSurface: true,
                styleOverride: .capsule,
                snapshotOverride: snapshot,
                upcomingHoursOverride: hours
            ).preferredColorScheme(.dark)
        )
        populatedDark.layoutSubtreeIfNeeded()
        XCTAssertEqual(populatedDark.fittingSize.height, WeatherMenuView.capsuleHeight, accuracy: 2)
        XCTAssertFalse(model.isFetching)
        XCTAssertFalse(model.wallpaperActive)

        // Visible gentle-reminder update pill keeps the capsule height and expands cleanly.
        let populatedWithUpdate = NSHostingView(
            rootView: WeatherMenuView(
                model: model,
                usesStandaloneSurface: true,
                styleOverride: .capsule,
                snapshotOverride: snapshot,
                upcomingHoursOverride: hours,
                pendingUpdateVersionOverride: "1.0.6"
            )
        )
        populatedWithUpdate.layoutSubtreeIfNeeded()
        XCTAssertEqual(populatedWithUpdate.fittingSize.height, WeatherMenuView.capsuleHeight, accuracy: 2)
        XCTAssertGreaterThan(populatedWithUpdate.fittingSize.width, populatedLight.fittingSize.width)

        let emptyWithUpdate = NSHostingView(
            rootView: WeatherMenuView(
                model: model,
                usesStandaloneSurface: true,
                styleOverride: .capsule,
                pendingUpdateVersionOverride: "1.0.6"
            )
        )
        emptyWithUpdate.layoutSubtreeIfNeeded()
        XCTAssertEqual(emptyWithUpdate.fittingSize.height, WeatherMenuView.capsuleHeight, accuracy: 2)
        XCTAssertGreaterThan(emptyWithUpdate.fittingSize.width, emptyHost.fittingSize.width)

        // Popover card layout hosts cleanly at 300pt width and expands vertically for update rows.
        let popoverPopulated = NSHostingView(
            rootView: WeatherMenuView(
                model: model,
                usesStandaloneSurface: true,
                styleOverride: .popover,
                snapshotOverride: snapshot,
                upcomingHoursOverride: hours
            )
        )
        popoverPopulated.layoutSubtreeIfNeeded()
        XCTAssertEqual(popoverPopulated.fittingSize.width, WeatherMenuView.popoverWidth, accuracy: 2)
        XCTAssertGreaterThan(popoverPopulated.fittingSize.height, 170)

        let popoverWithUpdate = NSHostingView(
            rootView: WeatherMenuView(
                model: model,
                usesStandaloneSurface: true,
                styleOverride: .popover,
                snapshotOverride: snapshot,
                upcomingHoursOverride: hours,
                pendingUpdateVersionOverride: "1.0.6"
            )
        )
        popoverWithUpdate.layoutSubtreeIfNeeded()
        XCTAssertEqual(popoverWithUpdate.fittingSize.width, WeatherMenuView.popoverWidth, accuracy: 2)
        XCTAssertGreaterThan(popoverWithUpdate.fittingSize.height, popoverPopulated.fittingSize.height)

        let popoverEmpty = NSHostingView(
            rootView: WeatherMenuView(
                model: model,
                usesStandaloneSurface: true,
                styleOverride: .popover
            )
        )
        popoverEmpty.layoutSubtreeIfNeeded()
        XCTAssertEqual(popoverEmpty.fittingSize.width, WeatherMenuView.popoverWidth, accuracy: 2)
        XCTAssertGreaterThan(popoverEmpty.fittingSize.height, 120)

        // Status bar button presentation reflects pending updates and expanded upward-arrow quick peek.
        let idleStatus = WeatherMenuBarController.buildStatusButtonState(
            snapshot: snapshot,
            cityName: "London",
            isStale: false,
            pendingUpdateVersion: nil
        )
        XCTAssertFalse(idleStatus.isExpanded)
        XCTAssertEqual(idleStatus.symbolName, "cloud.sun.fill")
        XCTAssertNotNil(idleStatus.tempText)
        XCTAssertNil(idleStatus.pendingUpdateVersion)
        XCTAssertNil(idleStatus.toolTip)
        XCTAssertFalse(idleStatus.accessibilityLabel.contains("update"))

        let expandedStatus = WeatherMenuBarController.buildStatusButtonState(
            snapshot: snapshot,
            cityName: "London",
            isStale: false,
            pendingUpdateVersion: "1.0.6",
            isExpanded: true
        )
        XCTAssertTrue(expandedStatus.isExpanded)
        XCTAssertEqual(expandedStatus.symbolName, "chevron.up")
        XCTAssertNil(expandedStatus.tempText)
        XCTAssertNil(expandedStatus.pendingUpdateVersion)
        XCTAssertEqual(expandedStatus.toolTip, "Hide Weather")
        XCTAssertEqual(expandedStatus.accessibilityLabel, "Hide Weather Preview")

        let updateStatus = WeatherMenuBarController.buildStatusButtonState(
            snapshot: snapshot,
            cityName: "London",
            isStale: false,
            pendingUpdateVersion: "1.0.6"
        )
        XCTAssertEqual(updateStatus.pendingUpdateVersion, "1.0.6")
        XCTAssertEqual(updateStatus.toolTip, "Update available: Weather Wallpaper v1.0.6")
        XCTAssertTrue(updateStatus.accessibilityLabel.contains("update v1.0.6 available"))

        let emptyUpdateStatus = WeatherMenuBarController.buildStatusButtonState(
            snapshot: nil,
            cityName: nil,
            isStale: false,
            pendingUpdateVersion: "1.0.6"
        )
        XCTAssertEqual(emptyUpdateStatus.pendingUpdateVersion, "1.0.6")
        XCTAssertEqual(emptyUpdateStatus.toolTip, "Update available: Weather Wallpaper v1.0.6")
        XCTAssertEqual(emptyUpdateStatus.accessibilityLabel, "Weather Wallpaper, update v1.0.6 available")
    }

    @MainActor
    func testMenuBarRightClickMenuOffersSettingsWallpaperToggleUpdatesAndQuit() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = AppModel()
        var openedMain = 0
        var openedSettings = 0
        var checkedUpdates = 0
        var quitCalls = 0
        let controller = WeatherMenuBarController(
            model: model,
            openSettings: { openedSettings += 1 },
            openMainWindow: { openedMain += 1 },
            checkForUpdates: { checkedUpdates += 1 },
            quit: { quitCalls += 1 }
        )

        let activeMenu = controller.makeContextMenu(
            wallpaperActive: true,
            canResumeWallpaper: true,
            desktopWidgetEnabled: true
        )
        XCTAssertEqual(activeMenu.items.count, 8)
        XCTAssertEqual(activeMenu.items[0].title, "Open Weather Wallpaper")
        XCTAssertEqual(activeMenu.items[0].keyEquivalent, "0")
        XCTAssertEqual(activeMenu.items[0].keyEquivalentModifierMask, [.command])
        XCTAssertEqual(activeMenu.items[1].title, "Settings…")
        XCTAssertEqual(activeMenu.items[1].keyEquivalent, ",")
        XCTAssertEqual(activeMenu.items[1].keyEquivalentModifierMask, [.command])
        XCTAssertTrue(activeMenu.items[2].isSeparatorItem)
        XCTAssertEqual(activeMenu.items[3].title, "Remove Wallpaper")
        XCTAssertTrue(activeMenu.items[3].isEnabled)
        XCTAssertEqual(activeMenu.items[4].title, "Hide Desktop Widget")
        XCTAssertTrue(activeMenu.items[4].isEnabled)
        XCTAssertEqual(activeMenu.items[5].title, "Check for Updates…")
        XCTAssertTrue(activeMenu.items[5].isEnabled)
        XCTAssertTrue(activeMenu.items[6].isSeparatorItem)
        XCTAssertEqual(activeMenu.items[7].title, "Quit Weather Wallpaper")
        XCTAssertEqual(activeMenu.items[7].keyEquivalent, "q")
        XCTAssertEqual(activeMenu.items[7].keyEquivalentModifierMask, [.command])
        for index in [0, 1, 3, 4, 5, 7] {
            XCTAssertNil(activeMenu.items[index].image)
        }

        let inactiveEnabledMenu = controller.makeContextMenu(
            wallpaperActive: false,
            canResumeWallpaper: true,
            desktopWidgetEnabled: false
        )
        XCTAssertEqual(inactiveEnabledMenu.items[3].title, "Resume Wallpaper")
        XCTAssertTrue(inactiveEnabledMenu.items[3].isEnabled)
        XCTAssertNil(inactiveEnabledMenu.items[3].image)
        XCTAssertEqual(inactiveEnabledMenu.items[4].title, "Show Desktop Widget")
        XCTAssertTrue(inactiveEnabledMenu.items[4].isEnabled)

        let inactiveDisabledMenu = controller.makeContextMenu(wallpaperActive: false, canResumeWallpaper: false)
        XCTAssertEqual(inactiveDisabledMenu.items[3].title, "Resume Wallpaper")
        XCTAssertFalse(inactiveDisabledMenu.items[3].isEnabled)

        activeMenu.performActionForItem(at: 0)
        XCTAssertEqual(openedMain, 1)
        activeMenu.performActionForItem(at: 1)
        XCTAssertEqual(openedSettings, 1)
        activeMenu.performActionForItem(at: 5)
        XCTAssertEqual(checkedUpdates, 1)
        activeMenu.performActionForItem(at: 7)
        XCTAssertEqual(quitCalls, 1)

        model.updater.setPendingBackgroundUpdateVersion("1.0.6")
        let pendingUpdateMenu = controller.makeContextMenu(wallpaperActive: true, canResumeWallpaper: true)
        XCTAssertEqual(pendingUpdateMenu.items[5].title, "Install Update (v1.0.6)…")
        model.updater.setPendingBackgroundUpdateVersion(nil)
        let clearedUpdateMenu = controller.makeContextMenu(wallpaperActive: true, canResumeWallpaper: true)
        XCTAssertEqual(clearedUpdateMenu.items[5].title, "Check for Updates…")
    }

    @MainActor
    func testMenuBarStatusButtonClickClassification() {
        XCTAssertEqual(
            WeatherMenuBarController.classifyStatusButtonClick(type: .rightMouseDown, modifierFlags: []),
            .secondary
        )
        XCTAssertEqual(
            WeatherMenuBarController.classifyStatusButtonClick(type: .rightMouseUp, modifierFlags: []),
            .ignore
        )
        XCTAssertEqual(
            WeatherMenuBarController.classifyStatusButtonClick(type: .leftMouseDown, modifierFlags: []),
            .primary
        )
        XCTAssertEqual(
            WeatherMenuBarController.classifyStatusButtonClick(type: .leftMouseDown, modifierFlags: [.control]),
            .secondary
        )
        XCTAssertEqual(
            WeatherMenuBarController.classifyStatusButtonClick(type: .leftMouseUp, modifierFlags: []),
            .primary
        )
        XCTAssertEqual(
            WeatherMenuBarController.classifyStatusButtonClick(type: .leftMouseUp, modifierFlags: [.control]),
            .secondary
        )
    }

    @MainActor
    func testMenuBarStatusItemWidthAdaptsAndCrossfadePreservesStatusButtonGeometry() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let iconOnlyWidth = WeatherMenuBarController.statusItemWidth(
            symbolName: "cloud.sun",
            tempText: nil,
            isStale: false,
            hasPendingUpdate: false
        )
        let sunnySingleDigitWidth = WeatherMenuBarController.statusItemWidth(
            symbolName: "sun.max.fill",
            tempText: "9°",
            isStale: false,
            hasPendingUpdate: false
        )
        let partlyCloudyTwoDigitWidth = WeatherMenuBarController.statusItemWidth(
            symbolName: "cloud.sun.fill",
            tempText: "22°",
            isStale: false,
            hasPendingUpdate: false
        )
        let negativeWithBadgesWidth = WeatherMenuBarController.statusItemWidth(
            symbolName: "cloud.sun.fill",
            tempText: "-12°",
            isStale: true,
            hasPendingUpdate: true
        )

        XCTAssertGreaterThan(sunnySingleDigitWidth, iconOnlyWidth)
        XCTAssertGreaterThan(partlyCloudyTwoDigitWidth, sunnySingleDigitWidth)
        XCTAssertGreaterThan(negativeWithBadgesWidth, partlyCloudyTwoDigitWidth)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        button.image = nil
        button.title = ""

        let content = StatusBarCrossfadeView(frame: button.bounds)
        content.autoresizingMask = [.width, .height]
        button.addSubview(content)

        let width1 = content.updateWeather(
            symbolName: "sun.max.fill",
            tempText: "9°",
            isStale: false,
            hasPendingUpdate: false
        )
        XCTAssertEqual(width1, sunnySingleDigitWidth, accuracy: 0.5)
        item.length = width1
        button.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.frame.width, width1, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(button.frame.height, 20)
        XCTAssertEqual(content.weatherAlpha, 1, accuracy: 0.001)
        XCTAssertEqual(content.chevronAlpha, 0, accuracy: 0.001)

        // Expanding crossfades to the chevron while preserving the exact weather width.
        content.setExpanded(true, animated: false)
        XCTAssertEqual(content.weatherAlpha, 0, accuracy: 0.001)
        XCTAssertEqual(content.chevronAlpha, 1, accuracy: 0.001)
        XCTAssertEqual(button.frame.width, width1, accuracy: 0.5)

        // Collapsing and updating to a wider weather condition adapts the status item width.
        content.setExpanded(false, animated: false)
        XCTAssertEqual(content.weatherAlpha, 1, accuracy: 0.001)
        XCTAssertEqual(content.chevronAlpha, 0, accuracy: 0.001)

        let width2 = content.updateWeather(
            symbolName: "cloud.sun.fill",
            tempText: "22°",
            isStale: false,
            hasPendingUpdate: false
        )
        XCTAssertEqual(width2, partlyCloudyTwoDigitWidth, accuracy: 0.5)
        XCTAssertGreaterThan(width2, width1)
        item.length = width2
        button.layoutSubtreeIfNeeded()
        XCTAssertEqual(button.frame.width, width2, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(button.frame.height, 20)

        // Regression guard: never embed NSTextField subviews inside NSStatusBarButton, which
        // triggers an infinite NSStatusItem replicant redraw loop on multi-display macOS.
        func containsTextField(_ view: NSView) -> Bool {
            if view is NSTextField { return true }
            return view.subviews.contains(where: containsTextField)
        }
        XCTAssertFalse(containsTextField(content))

        // Unchanged weather updates must be idempotent and avoid dirtying layout.
        XCTAssertFalse(content.needsLayout)
        let repeatedWidth = content.updateWeather(
            symbolName: "cloud.sun.fill",
            tempText: "22°",
            isStale: false,
            hasPendingUpdate: false
        )
        XCTAssertEqual(repeatedWidth, width2, accuracy: 0.001)
        XCTAssertFalse(content.needsLayout)
    }

    @MainActor
    func testMenuBarPanelOriginCentersAndClampsToScreenVisibleFrame() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let panelSize = NSSize(width: 540, height: 74)

        let centered = WeatherMenuBarController.panelOrigin(
            anchorRect: NSRect(x: 700, y: 875, width: 48, height: 25),
            panelSize: panelSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(centered.x, 454)
        XCTAssertEqual(centered.y, 776)

        let rightEdge = WeatherMenuBarController.panelOrigin(
            anchorRect: NSRect(x: 1360, y: 875, width: 48, height: 25),
            panelSize: panelSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(rightEdge.x, 890)
        XCTAssertEqual(rightEdge.y, 776)

        let leftEdge = WeatherMenuBarController.panelOrigin(
            anchorRect: NSRect(x: 20, y: 875, width: 48, height: 25),
            panelSize: panelSize,
            screenVisibleFrame: visible
        )
        XCTAssertEqual(leftEdge.x, 10)
        XCTAssertEqual(leftEdge.y, 776)
    }

    func testNarrowTemperatureFormattingOmitsUnitLetter() {
        let formatted = WeatherFormatting.narrowTemperature(19)
        XCTAssertTrue(formatted.contains("°"))
        XCTAssertFalse(formatted.contains("C"))
        XCTAssertFalse(formatted.contains("F"))
    }

    func testTimeFormatPreferenceFormats12HourAnd24HourAndPersistsCompatibly() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        var components = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: utc)
        components.year = 2026; components.month = 6; components.day = 15
        components.hour = 14; components.minute = 30
        let afternoon = try XCTUnwrap(components.date)
        components.hour = 0; components.minute = 0
        let midnight = try XCTUnwrap(components.date)

        XCTAssertEqual(WeatherFormatting.hour(afternoon, zone: utc, format: .twelveHour), "2 PM")
        XCTAssertEqual(WeatherFormatting.hour(afternoon, zone: utc, format: .twentyFourHour), "14:00")
        XCTAssertEqual(WeatherFormatting.time(afternoon, zone: utc, format: .twelveHour), "2:30 PM")
        XCTAssertEqual(WeatherFormatting.time(afternoon, zone: utc, format: .twentyFourHour), "14:30")
        XCTAssertEqual(WeatherFormatting.hour(midnight, zone: utc, format: .twelveHour), "12 AM")
        XCTAssertEqual(WeatherFormatting.hour(midnight, zone: utc, format: .twentyFourHour), "00:00")

        var prefs = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(Preferences()))
        XCTAssertNil(prefs.timeFormat)
        prefs.timeFormat = .twelveHour
        let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(restored.timeFormat, .twelveHour)
    }

    func testLiquidGlassTemperatureOutlineStaysCompactAndNonEmpty() {
        for sample in ["16°C", "-4°C", "102°F"] {
            let outline = LiquidGlassGlyphOutline(text: sample, fontSize: 84, weight: .bold)
            XCTAssertFalse(outline.path.isEmpty)
            XCTAssertGreaterThan(outline.size.width, 100)
            XCTAssertGreaterThan(outline.size.height, 45)
            XCTAssertLessThanOrEqual(outline.size.height, 84)
        }
    }

    @MainActor
    func testMenuBarDismissCheckIgnoresStatusItemAndPanelClicks() {
        let statusButton = NSRect(x: 1320, y: 875, width: 52, height: 25)
        let panel = NSRect(x: 890, y: 795, width: 540, height: 74)

        XCTAssertFalse(WeatherMenuBarController.shouldDismissForClick(
            at: NSPoint(x: 1345, y: 886),
            statusButtonFrame: statusButton,
            panelFrame: panel
        ))
        XCTAssertFalse(WeatherMenuBarController.shouldDismissForClick(
            at: NSPoint(x: 960, y: 830),
            statusButtonFrame: statusButton,
            panelFrame: panel
        ))
        XCTAssertTrue(WeatherMenuBarController.shouldDismissForClick(
            at: NSPoint(x: 500, y: 400),
            statusButtonFrame: statusButton,
            panelFrame: panel
        ))
    }

    @MainActor
    func testClosingMainWindowHidesDockAndReopeningRestoresIt() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var policies: [NSApplication.ActivationPolicy] = []
        let presence = WindowPresenceController { policies.append($0) }
        let main = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        let desktop = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        desktop.isReleasedWhenClosed = false
        presence.track(main)
        presence.track(main) // SwiftUI may attach the same view/window again.
        XCTAssertEqual(policies, [.regular])

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: desktop)
        XCTAssertEqual(policies, [.regular], "Desktop window changes must not affect Dock presence")
        main.close()
        XCTAssertEqual(policies, [.regular, .accessory])

        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: main)
        XCTAssertEqual(policies, [.regular, .accessory, .regular])
        desktop.close()
    }

    @MainActor
    func testReplacingMainWindowStopsObservingTheOldWindow() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var policies: [NSApplication.ActivationPolicy] = []
        let presence = WindowPresenceController { policies.append($0) }
        let old = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let replacement = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        old.isReleasedWhenClosed = false
        replacement.isReleasedWhenClosed = false
        presence.track(old)
        presence.track(replacement)
        old.close()
        XCTAssertEqual(policies, [.regular, .regular])
        replacement.close()
        XCTAssertEqual(policies, [.regular, .regular, .accessory])
    }

    @MainActor
    func testMainInterfaceHostsInANativeWindowWithoutStartingBackgroundWork() async {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited) // Test process only; don't open a Dock icon or visible window.
        let model = AppModel()
        let host = NSHostingView(rootView: MainView(model: model).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1140, height: 820),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(host.fittingSize.width, 800)
        XCTAssertGreaterThanOrEqual(host.fittingSize.height, 560)
        XCTAssertFalse(model.isFetching)
        XCTAssertFalse(model.wallpaperActive)
        XCTAssertFalse(window.isVisible)
        window.contentView = nil
        window.close()
    }
}
