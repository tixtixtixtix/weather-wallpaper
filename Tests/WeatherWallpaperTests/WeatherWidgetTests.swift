import AppKit
import SwiftUI
import WeatherCore
import XCTest
@testable import WeatherWallpaper

final class WeatherWidgetTests: XCTestCase {
    private let testCity = City(
        name: "San Francisco",
        region: "California, United States",
        latitude: 37.7749,
        longitude: -122.4194,
        timeZoneIdentifier: "America/Los_Angeles"
    )

    private func makeSampleSnapshot(dailyHigh: Double? = 22, dailyLow: Double? = 13) -> WeatherSnapshot {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        return WeatherSnapshot(
            cityID: testCity.id,
            observedAt: base,
            fetchedAt: base,
            expiresAt: base.addingTimeInterval(900),
            kind: .cloudy,
            conditionDescription: "Mostly Cloudy",
            symbolName: "cloud.fill",
            temperatureCelsius: 21,
            cloudCover: 0.72,
            precipitationMillimetersPerHour: 0,
            windMetersPerSecond: 4.1,
            windDirectionDegrees: 260,
            visibilityMeters: 10_000,
            hourly: [
                HourlyOutlook(date: base.addingTimeInterval(3600), kind: .cloudy, symbolName: "cloud.fill", temperatureCelsius: 20, precipitationChance: 0.1),
                HourlyOutlook(date: base.addingTimeInterval(7200), kind: .partlyCloudy, symbolName: "cloud.sun.fill", temperatureCelsius: 17, precipitationChance: 0.0),
                HourlyOutlook(date: base.addingTimeInterval(10800), kind: .clear, symbolName: "sun.max.fill", temperatureCelsius: 19, precipitationChance: 0.0),
                HourlyOutlook(date: base.addingTimeInterval(14400), kind: .partlyCloudy, symbolName: "cloud.moon.fill", temperatureCelsius: 15, precipitationChance: 0.0),
                HourlyOutlook(date: base.addingTimeInterval(18000), kind: .clear, symbolName: "moon.stars.fill", temperatureCelsius: 14, precipitationChance: 0.0)
            ],
            provider: .openMeteo,
            dailyHighCelsius: dailyHigh,
            dailyLowCelsius: dailyLow
        )
    }

    @MainActor
    func testWeatherWidgetPanelConfiguresBorderlessTransparentDesktopBehaviorAndNativeHygiene() {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let panel = WeatherWidgetPanel(floatOnTop: false)
        defer { panel.close() }

        XCTAssertEqual(panel.styleMask, [.borderless, .nonactivatingPanel])
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertTrue(panel.hasShadow)
        XCTAssertTrue(panel.isMovableByWindowBackground)
        XCTAssertEqual(panel.collectionBehavior, [.canJoinAllSpaces, .stationary, .ignoresCycle])
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.canHide, "Cmd+H must never hide a native desktop widget")
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(panel.level, WeatherWidgetPanel.desktopWidgetLevel)
        XCTAssertGreaterThan(
            panel.level.rawValue,
            Int(CGWindowLevelForKey(.desktopWindow)) + 1,
            "Widget must stay strictly above the live desktop wallpaper layer"
        )
        XCTAssertLessThan(
            panel.level.rawValue,
            NSWindow.Level.normal.rawValue,
            "Default widget level must stay behind normal application windows"
        )

        panel.applyFloatOnTop(true)
        XCTAssertEqual(panel.level, .floating)

        panel.applyFloatOnTop(false)
        XCTAssertEqual(panel.level, WeatherWidgetPanel.desktopWidgetLevel)

        panel.applyScreenCapturePrivacy(true)
        XCTAssertTrue(panel.hidesFromScreenCapture)
        XCTAssertEqual(panel.sharingType, .none)
        panel.applyScreenCapturePrivacy(false)
        XCTAssertFalse(panel.hidesFromScreenCapture)
    }

    func testWeatherWidgetPositionStorePersistsAndClampsAcrossScreens() {
        let suiteName = "com.weatherwallpaper.tests.widget.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WeatherWidgetPositionStore(defaults: defaults)
        XCTAssertNil(store.loadOrigin())

        let savedOrigin = CGPoint(x: 320, y: 480)
        store.saveOrigin(savedOrigin)
        XCTAssertEqual(store.loadOrigin(), savedOrigin)

        store.saveOrigin(.zero)
        XCTAssertEqual(store.loadOrigin(), .zero)

        store.saveOrigin(CGPoint(x: CGFloat.nan, y: 100))
        XCTAssertEqual(store.loadOrigin(), .zero)

        let primary = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let secondary = CGRect(x: 1440, y: 0, width: 1920, height: 1055)
        let size = DesktopWidgetSize.small.cardSize

        // Default placement sits in the top-right desktop widget slot with macOS's 16 pt margin.
        let defaultOrigin = WeatherWidgetPositionStore.resolvedOrigin(
            saved: nil,
            widgetSize: size,
            visibleFrames: [primary, secondary]
        )
        XCTAssertEqual(defaultOrigin, CGPoint(x: 1440 - 164 - 16, y: 875 - 164 - 16))

        let onSecondary = WeatherWidgetPositionStore.resolvedOrigin(
            saved: CGPoint(x: 1600, y: 500),
            widgetSize: size,
            visibleFrames: [primary, secondary]
        )
        XCTAssertEqual(onSecondary, CGPoint(x: 1600, y: 500))

        let recovered = WeatherWidgetPositionStore.resolvedOrigin(
            saved: CGPoint(x: 2400, y: 950),
            widgetSize: size,
            visibleFrames: [primary]
        )
        XCTAssertEqual(recovered.x, 1440 - 164)
        XCTAssertEqual(recovered.y, 875 - 164)

        store.clearOrigin()
        XCTAssertNil(store.loadOrigin())
    }

    func testDesktopWidgetSnappingAlignsToEdgesNeighbors180ptGridAndSupportsOptionBypass() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = DesktopWidgetSize.small.cardSize // 164 x 164

        // 1. Snaps cleanly to top-left 16pt margin.
        let nearTopLeft = DesktopWidgetSnapping.snap(
            proposedOrigin: CGPoint(x: 22, y: 875 - 164 - 22),
            widgetSize: size,
            screenVisibleFrame: visible
        )
        XCTAssertTrue(nearTopLeft.didSnapX)
        XCTAssertTrue(nearTopLeft.didSnapY)
        XCTAssertEqual(nearTopLeft.origin, CGPoint(x: 16, y: 875 - 164 - 16))

        // 2. Snaps to a neighboring native macOS desktop widget with exact 16pt gutter & top alignment.
        let neighbor = CGRect(x: 16, y: 875 - 164 - 16, width: 164, height: 164)
        let besideNeighbor = DesktopWidgetSnapping.snap(
            proposedOrigin: CGPoint(x: 192, y: 875 - 164 - 10),
            widgetSize: size,
            screenVisibleFrame: visible,
            neighborFrames: [neighbor]
        )
        XCTAssertTrue(besideNeighbor.didSnap)
        XCTAssertEqual(besideNeighbor.origin.x, 16 + 164 + 16) // 196
        XCTAssertEqual(besideNeighbor.origin.y, neighbor.minY)

        // 3. Snaps to 180pt desktop widget grid column cleanly.
        let nearSecondColumn = DesktopWidgetSnapping.snap(
            proposedOrigin: CGPoint(x: 16 + 180 + 6, y: 875 - 164 - 16 - 180 - 5),
            widgetSize: size,
            screenVisibleFrame: visible
        )
        XCTAssertTrue(nearSecondColumn.didSnapX)
        XCTAssertTrue(nearSecondColumn.didSnapY)
        XCTAssertEqual(nearSecondColumn.origin, CGPoint(x: 16 + 180, y: 875 - 164 - 16 - 180))

        // 4. Option-bypass disables snapping while still clamping inside screen bounds.
        let bypassed = DesktopWidgetSnapping.snap(
            proposedOrigin: CGPoint(x: 22, y: 875 - 164 - 22),
            widgetSize: size,
            screenVisibleFrame: visible,
            snapEnabled: false
        )
        XCTAssertFalse(bypassed.didSnap)
        XCTAssertEqual(bypassed.origin, CGPoint(x: 22, y: 875 - 164 - 22))

        // 5. Widget Rain normalized coordinate conversion maps AppKit bottom-left to GPU top-left.
        let screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cardFrame = CGRect(x: 144, y: 900 - 180 - 164, width: 164, height: 164)
        let rainArea = DesktopWidgetSnapping.widgetRainArea(
            forAppKitFrame: cardFrame,
            screenFrame: screenFrame,
            cornerRadius: 24
        )
        XCTAssertNotNil(rainArea)
        XCTAssertEqual(rainArea?.x ?? -1, Float(144.0 / 1440.0), accuracy: 0.001)
        XCTAssertEqual(rainArea?.y ?? -1, Float(180.0 / 900.0), accuracy: 0.001)
        XCTAssertEqual(rainArea?.cornerRadius ?? -1, 24, accuracy: 0.1)
    }

    func testSystemWidgetThemeParsingAndAppearanceResolutionMatchesMacOSStyles() {
        let accent = WidgetRGBColor(red: 0.2, green: 0.5, blue: 0.9)

        let clearDarkSys = SystemWidgetAppearanceSnapshot.parse(
            interfaceStyle: "Dark",
            iconAppearanceTheme: "ClearAutomatic",
            iconTintName: nil,
            customTintString: nil,
            accentColor: accent,
            reduceTransparency: false,
            increaseContrast: false,
            isDesktopFrontmost: true
        )
        XCTAssertEqual(clearDarkSys.detectedStyle, .clear(isDark: true))

        let clearLightSys = SystemWidgetAppearanceSnapshot.parse(
            interfaceStyle: "Dark",
            iconAppearanceTheme: "ClearLight",
            iconTintName: nil,
            customTintString: nil,
            accentColor: accent,
            reduceTransparency: false,
            increaseContrast: false,
            isDesktopFrontmost: true
        )
        XCTAssertEqual(clearLightSys.detectedStyle, .clear(isDark: false))

        let tintedCustomSys = SystemWidgetAppearanceSnapshot.parse(
            interfaceStyle: "Dark",
            iconAppearanceTheme: "TintedDark",
            iconTintName: "Other",
            customTintString: "0.10 0.76 0.95 1.0",
            accentColor: accent,
            reduceTransparency: false,
            increaseContrast: false,
            isDesktopFrontmost: false
        )
        XCTAssertEqual(tintedCustomSys.detectedStyle, .tinted(isDark: true))
        XCTAssertEqual(tintedCustomSys.systemTintColor.red, 0.10, accuracy: 0.001)
        XCTAssertEqual(tintedCustomSys.systemTintColor.green, 0.76, accuracy: 0.001)
        XCTAssertEqual(tintedCustomSys.systemTintColor.blue, 0.95, accuracy: 0.001)

        // Named preset tint takes precedence over stale custom tint string.
        let presetOverStaleCustom = SystemWidgetAppearanceSnapshot.parse(
            interfaceStyle: "Dark",
            iconAppearanceTheme: "TintedDark",
            iconTintName: "Blue",
            customTintString: "0.90 0.10 0.10 1.0",
            accentColor: accent,
            reduceTransparency: false,
            increaseContrast: false,
            isDesktopFrontmost: true
        )
        XCTAssertEqual(presetOverStaleCustom.detectedStyle, .tinted(isDark: true))
        XCTAssertGreaterThan(presetOverStaleCustom.systemTintColor.blue, 0.85)
        XCTAssertLessThan(presetOverStaleCustom.systemTintColor.red, 0.15)

        // Dark Tinted uses `.clear` glass beneath our deep obsidian velvet glaze so inactive
        // `.regular` glass never lifts the card into mid-gray; Light Tinted keeps `.regular` frosted glass.
        var tintedConfig = DesktopWidgetConfiguration()
        tintedConfig.theme = .matchSystem
        let resolvedDarkTinted = ResolvedWidgetAppearance.resolve(configuration: tintedConfig, system: presetOverStaleCustom)
        XCTAssertTrue(resolvedDarkTinted.usesNativeLiquidGlass)
        XCTAssertTrue(resolvedDarkTinted.glassIsClearStyle)
        XCTAssertTrue(resolvedDarkTinted.prefersDarkAppearance)
        XCTAssertFalse(resolvedDarkTinted.usesMulticolorSymbols)

        // Explicit `Dark Clear` option always resolves to dark clear glass even in system Light mode.
        tintedConfig.theme = .darkClear
        tintedConfig.clearTone = .light
        let resolvedExplicitDarkClear = ResolvedWidgetAppearance.resolve(
            configuration: tintedConfig,
            system: .defaultLight,
            backdropColor: WidgetRGBColor(red: 35.0 / 255.0, green: 100.0 / 255.0, blue: 162.0 / 255.0)
        )
        XCTAssertEqual(resolvedExplicitDarkClear.surfaceMode, .clear(isDark: true))
        XCTAssertTrue(resolvedExplicitDarkClear.prefersDarkAppearance)
        XCTAssertTrue(resolvedExplicitDarkClear.glassIsClearStyle)
        XCTAssertNotNil(resolvedExplicitDarkClear.clearBackdropOptics)
        XCTAssertNil(
            WeatherWidgetTheme.theme(for: .rain, isDaylight: true)
                .glassTintNSColor(for: resolvedExplicitDarkClear.surfaceMode, intensity: 0.85)
        )

        // Explicit `Clear` option resolves directly to Light Clear even in system Dark mode.
        tintedConfig.theme = .clear
        let resolvedExplicitLightClear = ResolvedWidgetAppearance.resolve(configuration: tintedConfig, system: .defaultDark)
        XCTAssertEqual(resolvedExplicitLightClear.surfaceMode, .clear(isDark: false))
        XCTAssertFalse(resolvedExplicitLightClear.prefersDarkAppearance)
        XCTAssertTrue(resolvedExplicitLightClear.glassIsClearStyle)

        // Legacy saved `"darkTinted"` preference migrates cleanly to `.darkClear`.
        let migratedTheme = try? JSONDecoder().decode(DesktopWidgetThemePreference.self, from: Data("\"darkTinted\"".utf8))
        XCTAssertEqual(migratedTheme, .darkClear)

        // Light Tinted keeps `.regular` frosted Liquid Glass.
        tintedConfig.theme = .tinted
        tintedConfig.clearTone = .light
        let resolvedLightTinted = ResolvedWidgetAppearance.resolve(configuration: tintedConfig, system: .defaultLight)
        XCTAssertFalse(resolvedLightTinted.prefersDarkAppearance)
        XCTAssertFalse(resolvedLightTinted.glassIsClearStyle)
        XCTAssertNotNil(
            WeatherWidgetTheme.theme(for: .rain, isDaylight: true)
                .glassTintNSColor(for: resolvedLightTinted.surfaceMode, intensity: 0.85)
        )

        // RegularAutomatic resolves cleanly to standard weather theme.
        let regularAutoSys = SystemWidgetAppearanceSnapshot.parse(
            interfaceStyle: "Dark",
            iconAppearanceTheme: "RegularAutomatic",
            iconTintName: nil,
            customTintString: nil,
            accentColor: accent,
            reduceTransparency: false,
            increaseContrast: false,
            isDesktopFrontmost: true
        )
        XCTAssertEqual(regularAutoSys.detectedStyle, .standard(isDark: true))

        // Match macOS follows Clear Liquid Glass automatically.
        var config = DesktopWidgetConfiguration()
        config.theme = .matchSystem
        let resolvedClear = ResolvedWidgetAppearance.resolve(configuration: config, system: clearDarkSys)
        XCTAssertEqual(resolvedClear.surfaceMode, .clear(isDark: true))
        XCTAssertTrue(resolvedClear.usesNativeLiquidGlass)
        XCTAssertTrue(resolvedClear.glassIsClearStyle)
        XCTAssertFalse(resolvedClear.usesMulticolorSymbols)

        // Clear Light uses dark dust/foreground contrast over bright glass.
        let resolvedClearLight = ResolvedWidgetAppearance.resolve(configuration: config, system: clearLightSys)
        XCTAssertEqual(resolvedClearLight.surfaceMode, .clear(isDark: false))
        XCTAssertLessThan(resolvedClearLight.dustParticleTint.red, 0.30)

        // Reduce Transparency disables native glass cleanly.
        let reducedTransSys = SystemWidgetAppearanceSnapshot.parse(
            interfaceStyle: "Light",
            iconAppearanceTheme: "ClearLight",
            iconTintName: nil,
            customTintString: nil,
            accentColor: accent,
            reduceTransparency: true,
            increaseContrast: true,
            isDesktopFrontmost: true
        )
        let resolvedAccessible = ResolvedWidgetAppearance.resolve(configuration: config, system: reducedTransSys)
        XCTAssertFalse(resolvedAccessible.usesNativeLiquidGlass)
        XCTAssertTrue(resolvedAccessible.reduceTransparency)
        XCTAssertTrue(resolvedAccessible.increaseContrast)

        // Automatic desktop dimming dims when another app is frontmost, un-dims on hover.
        config.theme = .weather
        config.dimmingMode = .automatic
        let dimmedAway = ResolvedWidgetAppearance.resolve(configuration: config, system: tintedCustomSys, isHovered: false)
        XCTAssertTrue(dimmedAway.isDimmed)
        XCTAssertTrue(dimmedAway.usesNativeLiquidGlass, "All widget themes should use native Liquid Glass when transparency is enabled")
        XCTAssertFalse(dimmedAway.usesMulticolorSymbols)
        XCTAssertEqual(dimmedAway.textShadowOpacity, 0.0)

        let hoveredBright = ResolvedWidgetAppearance.resolve(configuration: config, system: tintedCustomSys, isHovered: true)
        XCTAssertFalse(hoveredBright.isDimmed)
        XCTAssertTrue(hoveredBright.usesMulticolorSymbols)

        config.theme = .dark
        let darkGlass = ResolvedWidgetAppearance.resolve(configuration: config, system: clearDarkSys)
        XCTAssertTrue(darkGlass.usesNativeLiquidGlass)
        XCTAssertFalse(darkGlass.glassIsClearStyle)

        // Apple Weather SF Symbols cover drizzle, rain, heavy rain, showers, hail, and day/night storms.
        XCTAssertEqual(WeatherCode(53).symbol(isDaylight: true), "cloud.drizzle.fill")
        XCTAssertEqual(WeatherCode(65).symbol(isDaylight: true), "cloud.heavyrain.fill")
        XCTAssertEqual(WeatherCode(80).symbol(isDaylight: true), "cloud.sun.rain.fill")
        XCTAssertEqual(WeatherCode(95).symbol(isDaylight: true), "cloud.sun.bolt.fill")
        XCTAssertEqual(WeatherCode(95).symbol(isDaylight: false), "cloud.moon.bolt.fill")
        XCTAssertEqual(WeatherCode(63).symbol(isDaylight: false), "cloud.moon.rain.fill")
        XCTAssertEqual(WeatherCode(96).symbol(isDaylight: true), "cloud.hail.fill")
    }

    func testLocationReassemblySupportsBothLTRAndRTLReadingOrderAndConvergesOntoLetters() {
        // Writing direction detection from the location string itself.
        XCTAssertEqual(LocationTextDirection.detect(for: "San Francisco"), .leftToRight)
        XCTAssertEqual(LocationTextDirection.detect(for: "London"), .leftToRight)
        XCTAssertEqual(LocationTextDirection.detect(for: "東京"), .leftToRight)
        XCTAssertEqual(LocationTextDirection.detect(for: "תל אביב"), .rightToLeft)
        XCTAssertEqual(LocationTextDirection.detect(for: "ירושלים"), .rightToLeft)
        XCTAssertEqual(LocationTextDirection.detect(for: "القاهرة"), .rightToLeft)
        XCTAssertEqual(LocationTextDirection.detect(for: "دبي"), .rightToLeft)
        XCTAssertEqual(LocationTextDirection.detect(for: "تهران"), .rightToLeft)

        let maxWidth: CGFloat = 122
        let rowHeight: CGFloat = 20

        // LTR: first targets (low readingOrder) lie on the LEFT; final targets lie on the RIGHT.
        let ltr = LocationGlyphLayout.sample(
            text: "San Francisco",
            maxWidth: maxWidth,
            rowHeight: rowHeight,
            targetCount: 180
        )
        XCTAssertEqual(ltr.direction, .leftToRight)
        XCTAssertEqual(ltr.targets.count, 180)
        XCTAssertLessThan(ltr.targets.first!.x, ltr.targets.last!.x)
        XCTAssertLessThan(ltr.targets.first!.readingOrder, ltr.targets.last!.readingOrder)

        // RTL: first targets (low readingOrder) lie on the RIGHT; final targets lie on the LEFT!
        let rtl = LocationGlyphLayout.sample(
            text: "תל אביב",
            maxWidth: maxWidth,
            rowHeight: rowHeight,
            targetCount: 180
        )
        XCTAssertEqual(rtl.direction, .rightToLeft)
        XCTAssertEqual(rtl.targets.count, 180)
        XCTAssertGreaterThan(
            rtl.targets.first!.x,
            rtl.targets.last!.x,
            "RTL reassembly targets must sweep from right to left"
        )
        XCTAssertLessThan(rtl.targets.first!.readingOrder, rtl.targets.last!.readingOrder)

        let arabicRTL = LocationGlyphLayout.sample(
            text: "القاهرة",
            maxWidth: maxWidth,
            rowHeight: rowHeight,
            targetCount: 160
        )
        XCTAssertEqual(arabicRTL.direction, .rightToLeft)
        XCTAssertGreaterThan(arabicRTL.targets.first!.x, arabicRTL.targets.last!.x)

        // Reassembly physics: starts at dust position at p=0, converges onto glyph target, then dissolves.
        let dust = DustParticleSample(x: 90, y: 4, diameter: 2.0, white: 0.95, opacity: 0.75, cycle: 1)
        let firstTarget = rtl.targets.first! // readingOrder near 0 (rightmost letter)
        let lastTarget = rtl.targets.last!   // readingOrder near 1 (leftmost letter)

        let startStep = LocationGlyphLayout.reassembleStep(from: dust, to: firstTarget, progress: 0.0, particleIndex: 0)
        XCTAssertEqual(startStep.x, dust.x, accuracy: 0.01)
        XCTAssertEqual(startStep.y, dust.y, accuracy: 0.01)

        // Mid-sweep: the first letter has already converged significantly while the last letter hasn't finished yet.
        let midFirst = LocationGlyphLayout.reassembleStep(from: dust, to: firstTarget, progress: 0.45, particleIndex: 0)
        let midLast = LocationGlyphLayout.reassembleStep(from: dust, to: lastTarget, progress: 0.45, particleIndex: 1)
        let distFirst = hypot(midFirst.x - firstTarget.x, midFirst.y - firstTarget.y)
        let distLast = hypot(midLast.x - lastTarget.x, midLast.y - lastTarget.y)
        XCTAssertLessThan(distFirst, 1.5, "First letter in reading order must assemble first")
        XCTAssertGreaterThan(distLast, distFirst, "Later letters must trail the reading-direction wave")

        // End of sweep: dust reaches glyph target and fades out cleanly as the solid letter takes over.
        let endStep = LocationGlyphLayout.reassembleStep(from: dust, to: lastTarget, progress: 1.0, particleIndex: 2)
        XCTAssertEqual(endStep.x, lastTarget.x, accuracy: 0.01)
        XCTAssertEqual(endStep.y, lastTarget.y, accuracy: 0.01)
        XCTAssertEqual(endStep.opacity, 0.0, accuracy: 0.01)

        // Exact reverse disintegration (letters -> dust) sweeps from trailing letter back to leading letter
        // and lands each particle seamlessly at its exact live dust destination at progress = 1.0.
        let disStart = LocationGlyphLayout.disintegrateStep(from: lastTarget, to: dust, progress: 0.0, particleIndex: 2)
        XCTAssertEqual(disStart.x, lastTarget.x, accuracy: 0.01)
        XCTAssertEqual(disStart.y, lastTarget.y, accuracy: 0.01)
        XCTAssertEqual(disStart.opacity, 0.0, accuracy: 0.01)

        let disMidTrailing = LocationGlyphLayout.disintegrateStep(from: lastTarget, to: dust, progress: 0.55, particleIndex: 2)
        let disMidLeading = LocationGlyphLayout.disintegrateStep(from: firstTarget, to: dust, progress: 0.55, particleIndex: 0)
        let distTrailingToDust = hypot(disMidTrailing.x - dust.x, disMidTrailing.y - dust.y)
        let distLeadingToGlyph = hypot(disMidLeading.x - firstTarget.x, disMidLeading.y - firstTarget.y)
        XCTAssertLessThan(distTrailingToDust, 1.5, "Trailing letter should break apart into dust first in reverse animation")
        XCTAssertLessThan(distLeadingToGlyph, 1.5, "Leading letter should remain intact until the reverse wave reaches it")

        let disEnd = LocationGlyphLayout.disintegrateStep(from: firstTarget, to: dust, progress: 1.0, particleIndex: 0)
        XCTAssertEqual(disEnd.x, dust.x, accuracy: 0.01)
        XCTAssertEqual(disEnd.y, dust.y, accuracy: 0.01)
        XCTAssertEqual(disEnd.opacity, dust.opacity, accuracy: 0.01)
    }

    @MainActor
    func testSnapOutlineIsThickAndCompletelyHollowWithCursorBasedMultiMonitorSelection() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        XCTAssertEqual(SnapOutlineView.strokeWidth, 3.0, accuracy: 0.001)
        XCTAssertEqual(SnapOutlineView.strokeOpacity, 0.30, accuracy: 0.001)
        XCTAssertEqual(SnapOutlineView.outerGap, 1.0, accuracy: 0.001)

        // Outer placement outline expands outside the widget's physical card rect with an exact 1 pt gap.
        let cardRect = CGRect(x: 100, y: 200, width: 164, height: 164)
        let panelRect = SnapOutlineView.panelFrame(forCardRect: cardRect)
        let localBounds = CGRect(origin: .zero, size: panelRect.size)
        let geometry = SnapOutlineView.strokeGeometry(
            forBounds: localBounds,
            cardCornerRadius: DesktopWidgetSize.small.cornerRadius
        )
        let strokeInnerRectInScreen = CGRect(
            x: panelRect.minX + geometry.rect.minX + SnapOutlineView.strokeWidth * 0.5,
            y: panelRect.minY + geometry.rect.minY + SnapOutlineView.strokeWidth * 0.5,
            width: geometry.rect.width - SnapOutlineView.strokeWidth,
            height: geometry.rect.height - SnapOutlineView.strokeWidth
        )
        XCTAssertEqual(strokeInnerRectInScreen.minX, cardRect.minX - 1.0, accuracy: 0.001)
        XCTAssertEqual(strokeInnerRectInScreen.minY, cardRect.minY - 1.0, accuracy: 0.001)
        XCTAssertEqual(strokeInnerRectInScreen.width, cardRect.width + 2.0, accuracy: 0.001)
        XCTAssertEqual(strokeInnerRectInScreen.height, cardRect.height + 2.0, accuracy: 0.001)
        XCTAssertEqual(
            geometry.cornerRadius,
            DesktopWidgetSize.small.cornerRadius + SnapOutlineView.outerGap + SnapOutlineView.strokeWidth * 0.5,
            accuracy: 0.001
        )

        let outline = SnapOutlineView(frame: localBounds)
        outline.cornerRadius = DesktopWidgetSize.small.cornerRadius
        let rep = try XCTUnwrap(outline.bitmapImageRepForCachingDisplay(in: outline.bounds))
        outline.cacheDisplay(in: outline.bounds, to: rep)

        // Center of the snap outline must be completely transparent (zero tinted/colored background fill).
        let centerColor = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
        XCTAssertEqual(centerColor.alphaComponent, 0.0, accuracy: 0.01, "Snap outline interior must stay hollow")

        // Top outer edge stroke must render cleanly at ~30% translucent white opacity.
        var maxEdgeAlpha: CGFloat = 0
        for y in 0..<min(16, rep.pixelsHigh) {
            if let sample = rep.colorAt(x: rep.pixelsWide / 2, y: y) {
                maxEdgeAlpha = max(maxEdgeAlpha, sample.alphaComponent)
            }
        }
        XCTAssertEqual(maxEdgeAlpha, 0.30, accuracy: 0.08, "Snap outline edge should render at 30% white opacity")

        // Cursor-driven multi-monitor selection immediately picks the screen containing the pointer.
        let primary = (frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
        let secondary = (frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055))
        let chosen = WeatherWidgetPositionStore.screenVisibleFrame(
            forCursor: CGPoint(x: 1500, y: 600),
            fallbackOrigin: CGPoint(x: 1380, y: 600),
            widgetSize: DesktopWidgetSize.small.cardSize,
            screens: [primary, secondary]
        )
        XCTAssertEqual(chosen, secondary.visibleFrame)
    }

    func testDustParticleFieldMeetsVisualDensityMotionOpacityAndRespawnSpecs() {
        let field = DustParticleField()
        XCTAssertGreaterThanOrEqual(field.particles.count, 150)
        XCTAssertLessThanOrEqual(field.particles.count, 250)

        let boxSize = CGSize(width: WeatherWidgetView.smallDustBoxWidth, height: WeatherWidgetView.locationRowHeight)
        let t0: TimeInterval = 12.0
        let t1: TimeInterval = 13.5
        let tLater: TimeInterval = 26.0 // Exceeds max calm particle lifetime (7.8s / 0.60 = 13.0s)

        let s0 = field.samples(at: t0, in: boxSize)
        let s1 = field.samples(at: t1, in: boxSize)
        let sLater = field.samples(at: tLater, in: boxSize)

        var movedCount = 0
        var respawnedCount = 0
        var centerBandCount = 0
        var edgeBandCount = 0

        for index in field.particles.indices {
            let a = s0[index]
            let b = s1[index]
            let c = sLater[index]

            XCTAssertGreaterThanOrEqual(a.diameter, 1.0)
            XCTAssertLessThanOrEqual(a.diameter, 2.5)
            XCTAssertGreaterThanOrEqual(a.white, 0.70)
            XCTAssertLessThanOrEqual(a.white, 1.0)
            XCTAssertGreaterThanOrEqual(a.opacity, 0.0)
            XCTAssertLessThanOrEqual(a.opacity, 0.95)
            XCTAssertGreaterThanOrEqual(a.x, 0.0)
            XCTAssertLessThanOrEqual(a.x, Double(boxSize.width))
            XCTAssertGreaterThanOrEqual(a.y, 0.0)
            XCTAssertLessThanOrEqual(a.y, Double(boxSize.height))

            if hypot(b.x - a.x, b.y - a.y) > 0.05 { movedCount += 1 }
            if c.cycle > a.cycle { respawnedCount += 1 }

            let nx = a.x / Double(boxSize.width)
            let ny = a.y / Double(boxSize.height)
            if (0.25...0.75).contains(nx) && (0.25...0.75).contains(ny) {
                centerBandCount += 1
            } else if nx < 0.12 || nx > 0.88 || ny < 0.12 || ny > 0.88 {
                edgeBandCount += 1
            }
        }

        XCTAssertGreaterThan(movedCount, field.particles.count * 8 / 10)
        XCTAssertEqual(respawnedCount, field.particles.count)
        let centerDensity = Double(centerBandCount) / 0.25
        let edgeDensity = Double(edgeBandCount) / (1.0 - 0.76 * 0.76)
        XCTAssertGreaterThan(centerDensity, edgeDensity * 1.5)
    }

    func testDustAnimationCadencePausesWhenOccludedAndThrottlesInLowPowerMode() {
        XCTAssertEqual(
            DustAnimationCadence.resolve(isOccluded: false, isLowPowerMode: false, isReduceMotion: false, isSuspended: false, thermalState: .nominal),
            .active(fps: 30)
        )
        XCTAssertEqual(
            DustAnimationCadence.resolve(isOccluded: false, isLowPowerMode: true, isReduceMotion: false, isSuspended: false, thermalState: .nominal),
            .throttled(fps: 10)
        )
        XCTAssertEqual(
            DustAnimationCadence.resolve(isOccluded: true, isLowPowerMode: false, isReduceMotion: false, isSuspended: false, thermalState: .nominal),
            .paused
        )
        XCTAssertEqual(
            DustAnimationCadence.resolve(isOccluded: false, isLowPowerMode: false, isReduceMotion: true, isSuspended: false, thermalState: .nominal),
            .paused
        )
        XCTAssertEqual(
            DustAnimationCadence.resolve(isOccluded: false, isLowPowerMode: false, isReduceMotion: false, isSuspended: true, thermalState: .nominal),
            .paused
        )
        XCTAssertEqual(
            DustAnimationCadence.resolve(isOccluded: false, isLowPowerMode: false, isReduceMotion: false, isSuspended: false, thermalState: .critical),
            .paused
        )
    }

    func testWidgetDataTrueAnonymizationLocalDayDailyRangeAndTemperatureUnits() throws {
        let snapshot = makeSampleSnapshot(dailyHigh: 22, dailyLow: 13)
        let liveData = WeatherWidgetData.from(snapshot: snapshot, city: testCity)

        XCTAssertEqual(liveData.formattedTemperature(unit: .celsius), "21°")
        XCTAssertEqual(liveData.formattedTemperature(unit: .fahrenheit), "70°")
        XCTAssertEqual(liveData.formattedHighLow(unit: .celsius), "H:22° L:13°")

        let hiddenLabel = liveData.accessibilitySummary(anonymized: true)
        XCTAssertTrue(hiddenLabel.contains("Location hidden"))
        XCTAssertFalse(hiddenLabel.contains("San Francisco"))

        let revealedLabel = liveData.accessibilitySummary(anonymized: false)
        XCTAssertTrue(revealedLabel.contains("San Francisco"))

        // Local-day matching: Tokyo at 18:00 UTC is already the NEXT calendar day (+9h = 03:00 local).
        let tokyo = City(name: "Tokyo", region: "Japan", latitude: 35.6762, longitude: 139.6503, timeZoneIdentifier: "Asia/Tokyo")
        let day0UTC = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 00:00 UTC
        let day1UTC = day0UTC.addingTimeInterval(86_400)        // 2026-01-02 00:00 UTC
        let currentAt18UTC = day0UTC.addingTimeInterval(18 * 3600) // 2026-01-02 03:00 JST!
        let twoDayPayload = Data("""
        {"current":{"time":\(currentAt18UTC.timeIntervalSince1970),"interval":900,"temperature_2m":6.0,"precipitation":0.0,
         "weather_code":0,"cloud_cover":10,"wind_speed_10m":2.0,"wind_direction_10m":90,
         "visibility":10000,"is_day":0},"hourly":{"time":[\(currentAt18UTC.timeIntervalSince1970 + 3600)],
         "temperature_2m":[5],"precipitation_probability":[0],"weather_code":[0],"is_day":[0]},
         "daily":{"time":[\(day0UTC.timeIntervalSince1970),\(day1UTC.timeIntervalSince1970),\(day1UTC.timeIntervalSince1970 + 86_400)],
         "weather_code":[3,0,61],
         "temperature_2m_max":[10.0,15.0,18.0],"temperature_2m_min":[2.0,4.0,7.0],
         "precipitation_probability_max":[20,0,70]}}
        """.utf8)
        let decodedTokyo = try WeatherClient.decode(twoDayPayload, for: tokyo, fetchedAt: currentAt18UTC)
        XCTAssertEqual(decodedTokyo.dailyHighCelsius ?? -999, 15.0, accuracy: 0.001)
        XCTAssertEqual(decodedTokyo.dailyLowCelsius ?? -999, 4.0, accuracy: 0.001)
        XCTAssertEqual(decodedTokyo.daily?.count, 2)
        XCTAssertEqual(decodedTokyo.daily?.first?.symbolName, "sun.max.fill")
        XCTAssertEqual(decodedTokyo.daily?.last?.symbolName, "cloud.rain.fill")
        XCTAssertEqual(decodedTokyo.daily?.last?.precipitationChance ?? -1, 0.70, accuracy: 0.001)

        // Compact Apple widget hourly & weekday formatters.
        XCTAssertEqual(
            WeatherFormatting.widgetHour(day0UTC.addingTimeInterval(15 * 3600), zone: .gmt, format: .twelveHour),
            "3PM"
        )
        XCTAssertEqual(
            WeatherFormatting.widgetHour(day0UTC.addingTimeInterval(15 * 3600), zone: .gmt, format: .twentyFourHour),
            "15"
        )
        XCTAssertEqual(WeatherFormatting.widgetWeekday(day0UTC, zone: .gmt, isToday: true), "Today")
        XCTAssertFalse(WeatherFormatting.widgetWeekday(day1UTC, zone: .gmt, isToday: false).isEmpty)
    }

    @MainActor
    func testWidgetContextMenuSupportsSizeThemePrivacyFloatLockRefreshEditAndClose() {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let prefsKey = "WeatherWallpaper.preferences.v1"
        let savedPrefsData = UserDefaults.standard.data(forKey: prefsKey)
        defer {
            if let savedPrefsData {
                UserDefaults.standard.set(savedPrefsData, forKey: prefsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: prefsKey)
            }
        }

        let model = AppModel()
        model.setDesktopWidgetConfiguration(DesktopWidgetConfiguration())

        let suiteName = "com.weatherwallpaper.tests.controller.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var editOpened = 0
        let controller = WeatherWidgetController(
            model: model,
            positionStore: WeatherWidgetPositionStore(defaults: defaults),
            openWidgetSettings: { editOpened += 1 }
        )
        defer { controller.stop() }

        let menu = controller.makeContextMenu()
        let titles = menu.items.map(\.title)
        XCTAssertTrue(titles.contains("Size"))
        XCTAssertTrue(titles.contains("Theme"))
        XCTAssertTrue(titles.contains("Anonymize Location"))
        XCTAssertTrue(titles.contains("Float on Top"))
        XCTAssertTrue(titles.contains("Lock Position"))
        XCTAssertTrue(titles.contains("Refresh Weather"))
        XCTAssertTrue(titles.contains("Edit Widget…"))
        XCTAssertTrue(titles.contains("Close Widget"))

        // Select Medium size via submenu.
        let sizeSubmenu = menu.items.first(where: { $0.title == "Size" })?.submenu
        XCTAssertEqual(sizeSubmenu?.items.count, DesktopWidgetSize.allCases.count)
        sizeSubmenu?.performActionForItem(at: 1) // Medium
        XCTAssertEqual(model.desktopWidgetConfiguration.size, .medium)

        // Select Clear theme via submenu.
        let themeSubmenu = menu.items.first(where: { $0.title == "Theme" })?.submenu
        XCTAssertEqual(themeSubmenu?.items.count, DesktopWidgetThemePreference.allCases.count)
        if let clearIndex = themeSubmenu?.items.firstIndex(where: { $0.title == "Clear" }) {
            themeSubmenu?.performActionForItem(at: clearIndex)
        }
        XCTAssertEqual(model.desktopWidgetConfiguration.theme, .clear)

        // Toggle Anonymize Location, Float on Top, Lock Position, Edit Widget, Close Widget.
        if let idx = menu.items.firstIndex(where: { $0.title == "Anonymize Location" }) {
            XCTAssertEqual(menu.items[idx].state, .on)
            menu.performActionForItem(at: idx)
            XCTAssertFalse(model.desktopWidgetAnonymizeLocation)
        }
        if let idx = menu.items.firstIndex(where: { $0.title == "Float on Top" }) {
            menu.performActionForItem(at: idx)
            XCTAssertTrue(model.desktopWidgetFloatOnTop)
        }
        if let idx = menu.items.firstIndex(where: { $0.title == "Lock Position" }) {
            menu.performActionForItem(at: idx)
            XCTAssertTrue(model.desktopWidgetConfiguration.lockPosition)
        }
        if let idx = menu.items.firstIndex(where: { $0.title == "Edit Widget…" }) {
            menu.performActionForItem(at: idx)
            XCTAssertEqual(editOpened, 1)
        }
        if let idx = menu.items.firstIndex(where: { $0.title == "Close Widget" }) {
            menu.performActionForItem(at: idx)
            XCTAssertFalse(model.desktopWidgetEnabled)
        }
    }

    @MainActor
    func testWeatherWidgetViewHostsAllThreeSizesAndRendersThemesCleanly() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let data = WeatherWidgetData.from(snapshot: makeSampleSnapshot(), city: testCity)

        for widgetSize in DesktopWidgetSize.allCases {
            let host = WeatherWidgetHostingView(
                rootView: WeatherWidgetView(
                    data: data,
                    anonymizeLocation: true,
                    dustCadence: .paused,
                    size: widgetSize
                )
            )
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, widgetSize.cardSize.width, accuracy: 1)
            XCTAssertEqual(host.fittingSize.height, widgetSize.cardSize.height, accuracy: 1)
        }

        // Verify optional visual preview rendering matching Apple's reference screenshots.
        if let dir = ProcessInfo.processInfo.environment["WEATHER_WIDGET_PREVIEW_DIR"] {
            let baseURL = URL(fileURLWithPath: dir, isDirectory: true)
            let jhbData = WeatherWidgetData(
                locationName: "Johannesburg",
                temperatureCelsius: 18,
                highCelsius: 22,
                lowCelsius: 13,
                conditionDescription: "Isolated Thunderstorms",
                symbolName: "cloud.moon.bolt.fill",
                kind: .thunderstorm,
                isDaylight: false,
                isPlaceholder: false,
                isStale: false,
                timeZoneIdentifier: "Africa/Johannesburg",
                upcomingHours: data.upcomingHours,
                dailyForecast: WeatherWidgetData.fallback().dailyForecast,
                windMetersPerSecond: 4.0,
                cloudCover: 0.85,
                visibilityMeters: 10_000,
                precipitationMillimetersPerHour: 1.2,
                observedAt: data.observedAt
            )
            let samples: [(String, WeatherWidgetData, DesktopWidgetThemePreference, DesktopWidgetSize, Bool, [Color])] = [
                ("jhb-weather-small", jhbData, .weather, .small, false, [Color(red: 0.32, green: 0.62, blue: 0.84), Color(red: 0.65, green: 0.78, blue: 0.88)]),
                ("jhb-clear-anon", jhbData, .clear, .small, true, [Color(red: 0.17, green: 0.42, blue: 0.66), Color(red: 0.14, green: 0.36, blue: 0.60)]),
                ("jhb-tinted-small", jhbData, .tinted, .small, false, [Color(red: 0.17, green: 0.42, blue: 0.66), Color(red: 0.14, green: 0.36, blue: 0.60)]),
                ("jhb-weather-medium", jhbData, .weather, .medium, false, [Color(red: 0.32, green: 0.62, blue: 0.84), Color(red: 0.65, green: 0.78, blue: 0.88)]),
                ("jhb-weather-large", jhbData, .weather, .large, false, [Color(red: 0.32, green: 0.62, blue: 0.84), Color(red: 0.65, green: 0.78, blue: 0.88)])
            ]
            for (name, sampleData, themePref, widgetSize, anon, bgColors) in samples {
                var cfg = DesktopWidgetConfiguration()
                cfg.theme = themePref
                cfg.size = widgetSize
                cfg.useSystemTintColor = false
                cfg.customTintColor = WidgetRGBColor(red: 0.04, green: 0.44, blue: 0.94)
                let appearance = ResolvedWidgetAppearance.resolve(configuration: cfg, system: .defaultDark)

                let backdrop = ZStack {
                    LinearGradient(colors: bgColors, startPoint: .top, endPoint: .bottom)
                    WeatherWidgetView(
                        data: sampleData,
                        anonymizeLocation: anon,
                        dustCadence: .paused,
                        size: widgetSize,
                        appearance: appearance,
                        hostedInNativeGlass: themePref == .weather
                    )
                }
                .frame(width: widgetSize.cardSize.width + 48, height: widgetSize.cardSize.height + 48)

                let renderer = ImageRenderer(content: backdrop)
                renderer.scale = 2.0
                let cgImage = try XCTUnwrap(renderer.cgImage)
                let rep = NSBitmapImageRep(cgImage: cgImage)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try png.write(to: baseURL.appendingPathComponent("\(name).png"))
            }
        }
    }

    @MainActor
    func testWidgetControllerDoesNotCreateRetainCycleWithAppModel() {
        NSApplication.shared.setActivationPolicy(.prohibited)

        weak var weakModel: AppModel?
        weak var weakController: WeatherWidgetController?
        let suiteName = "com.weatherwallpaper.tests.lifecycle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        autoreleasepool {
            let model = AppModel()
            let controller = WeatherWidgetController(
                model: model,
                positionStore: WeatherWidgetPositionStore(defaults: defaults)
            )
            weakModel = model
            weakController = controller
            _ = controller.makeContextMenu()
            controller.stop()
        }

        XCTAssertNil(weakController)
        XCTAssertNil(weakModel)
    }

    func testDesktopWidgetPreferencesPersistAndMigrateLegacyFieldsCompatibly() throws {
        // Legacy Preferences payload containing only the original 3 bools migrates cleanly into resolvedDesktopWidget.
        var legacyPrefs = Preferences()
        legacyPrefs.desktopWidgetEnabled = false
        legacyPrefs.desktopWidgetAnonymizeLocation = false
        legacyPrefs.desktopWidgetFloatOnTop = true
        let legacyJSON = try JSONEncoder().encode(legacyPrefs)
        let migrated = try JSONDecoder().decode(Preferences.self, from: legacyJSON)
        XCTAssertFalse(migrated.resolvedDesktopWidget.enabled)
        XCTAssertFalse(migrated.resolvedDesktopWidget.anonymizeLocation)
        XCTAssertTrue(migrated.resolvedDesktopWidget.floatOnTop)
        XCTAssertEqual(migrated.resolvedDesktopWidget.size, .small)
        XCTAssertEqual(migrated.resolvedDesktopWidget.theme, .matchSystem)

        // Full DesktopWidgetConfiguration round-trips cleanly with clamping.
        var custom = Preferences()
        var cfg = DesktopWidgetConfiguration()
        cfg.size = .large
        cfg.theme = .tinted
        cfg.clearTone = .light
        cfg.useSystemTintColor = false
        cfg.customTintColor = WidgetRGBColor(red: 0.4, green: 0.6, blue: 0.9)
        cfg.dimmingMode = .automatic
        cfg.lockPosition = true
        cfg.snapToGrid = false
        cfg.includeInWidgetRain = true
        cfg.revealLocationOnHover = true
        cfg.dustDensity = .high
        cfg.hideFromScreenCapture = true
        cfg.temperatureUnit = .fahrenheit
        cfg.doubleClickAction = .toggleLocation
        cfg.tintIntensity = 4.0 // Out of range -> clamped to 1.0
        custom.desktopWidget = cfg

        let roundTrip = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(roundTrip.resolvedDesktopWidget.size, .large)
        XCTAssertEqual(roundTrip.resolvedDesktopWidget.theme, .tinted)
        XCTAssertEqual(roundTrip.resolvedDesktopWidget.dimmingMode, .automatic)
        XCTAssertTrue(roundTrip.resolvedDesktopWidget.lockPosition)
        XCTAssertFalse(roundTrip.resolvedDesktopWidget.snapToGrid)
        XCTAssertTrue(roundTrip.resolvedDesktopWidget.includeInWidgetRain)
        XCTAssertTrue(roundTrip.resolvedDesktopWidget.revealLocationOnHover)
        XCTAssertEqual(roundTrip.resolvedDesktopWidget.dustDensity, .high)
        XCTAssertEqual(DustParticleField.calmSpeedMultiplier, 0.60, accuracy: 0.001)
        XCTAssertTrue(roundTrip.resolvedDesktopWidget.hideFromScreenCapture)
        XCTAssertEqual(roundTrip.resolvedDesktopWidget.temperatureUnit, .fahrenheit)
        XCTAssertEqual(roundTrip.resolvedDesktopWidget.doubleClickAction, .toggleLocation)
        XCTAssertEqual(roundTrip.resolvedDesktopWidget.tintIntensity, 1.0)
    }

    @MainActor
    func testSettingsWindowCoordinatorRoutesEditWidgetDirectlyToDesktopWidgetPane() {
        let coordinator = SettingsWindowCoordinator.shared
        coordinator.resetForTesting()
        defer { coordinator.resetForTesting() }

        var openCount = 0
        coordinator.openWindowHandler = { openCount += 1 }
        coordinator.openSettings(to: .desktopWidget)

        XCTAssertEqual(openCount, 1)
        XCTAssertEqual(coordinator.requestedPane, .desktopWidget)
        XCTAssertEqual(coordinator.consumeRequestedPane(), .desktopWidget)
        XCTAssertNil(coordinator.requestedPane)
    }

    func testLiquidGlassOpticsAndBevelMaskMatchAppleClearGlassPhysics() {
        // 1. Dark Clear (`isDark: true`):
        // Day blue sky (35, 100, 162) -> deep midnight-navy smoked glass + luminous blue rim + pale ink.
        let dayBlueSky = WidgetRGBColor(red: 35.0 / 255.0, green: 100.0 / 255.0, blue: 162.0 / 255.0)
        let darkDayOptics = LiquidGlassOptics.derive(from: dayBlueSky, isDark: true)
        XCTAssertLessThan(darkDayOptics.interiorGlaze.red, 0.03, "Dark Clear over blue sky should pull red near zero")
        XCTAssertGreaterThan(darkDayOptics.interiorGlaze.blue, darkDayOptics.interiorGlaze.green)
        XCTAssertLessThan(darkDayOptics.interiorGlaze.blue, 0.30, "Dark Clear body must stay deep midnight navy")
        XCTAssertGreaterThan(darkDayOptics.interiorGlazeOpacity, 0.80)
        XCTAssertGreaterThan(darkDayOptics.rimColor.blue, 0.90)
        XCTAssertGreaterThan(darkDayOptics.rimColor.green, darkDayOptics.rimColor.red)
        XCTAssertGreaterThan(darkDayOptics.primaryInk.blue, 0.85)

        // Night dark sky (11, 17, 31) -> obsidian midnight glass + cool silver-indigo rim.
        let nightSkySample = WidgetRGBColor(red: 11.0 / 255.0, green: 17.0 / 255.0, blue: 31.0 / 255.0)
        let darkNightOptics = LiquidGlassOptics.derive(from: nightSkySample, isDark: true)
        XCTAssertLessThan(darkNightOptics.interiorGlaze.blue, 0.08)
        XCTAssertGreaterThan(darkNightOptics.interiorGlazeOpacity, 0.80)
        XCTAssertGreaterThan(darkNightOptics.rimColor.blue, 0.55)
        XCTAssertGreaterThan(darkNightOptics.primaryInk.red, 0.80)

        // Neutral gray backdrop in Dark Clear still renders as smoked dark glass (not un-darkened gray).
        let neutral = WidgetRGBColor(red: 0.45, green: 0.45, blue: 0.45)
        let darkNeutralOptics = LiquidGlassOptics.derive(from: neutral, isDark: true)
        XCTAssertGreaterThan(darkNeutralOptics.interiorGlazeOpacity, 0.80)
        XCTAssertLessThan(darkNeutralOptics.interiorGlaze.red, 0.16)

        // 2. Light Clear (`isDark: false`):
        // Blue sky backdrop (45, 105, 167) -> luminous jewel blue + bright cyan-blue rim + light ink.
        let blueSky = WidgetRGBColor(red: 45.0 / 255.0, green: 105.0 / 255.0, blue: 167.0 / 255.0)
        let lightBlueOptics = LiquidGlassOptics.derive(from: blueSky, isDark: false)
        XCTAssertLessThan(lightBlueOptics.interiorGlaze.red, blueSky.red * 0.5, "Blue saturation boost should pull red down cleanly")
        XCTAssertGreaterThan(lightBlueOptics.interiorGlaze.blue, blueSky.blue, "Blue saturation boost should enrich blue channel")
        XCTAssertGreaterThan(lightBlueOptics.interiorGlazeOpacity, 0.55)
        XCTAssertGreaterThan(lightBlueOptics.rimColor.blue, 0.92, "Top/bottom specular rim should glow luminous sky-blue")
        XCTAssertGreaterThan(lightBlueOptics.primaryInk.blue, 0.85, "Light Clear over medium-dark blue sky adapts to light ink")

        // Bright white snow backdrop in Light Clear adapts to crisp dark ink.
        let brightSnow = WidgetRGBColor(red: 0.92, green: 0.94, blue: 0.96)
        let lightSnowOptics = LiquidGlassOptics.derive(from: brightSnow, isDark: false)
        XCTAssertLessThan(lightSnowOptics.primaryInk.red, 0.30, "Light Clear over bright snow adapts to dark ink")

        // Low-chroma plum backdrop (95, 66, 73) in Light Clear -> subtle glaze + rose-plum specular rim.
        let plum = WidgetRGBColor(red: 95.0 / 255.0, green: 66.0 / 255.0, blue: 73.0 / 255.0)
        let plumOptics = LiquidGlassOptics.derive(from: plum, isDark: false)
        XCTAssertLessThan(plumOptics.interiorGlazeOpacity, 0.25)
        XCTAssertGreaterThan(plumOptics.rimColor.red, plumOptics.rimColor.green)
        XCTAssertGreaterThan(plumOptics.rimColor.red, 0.70)

        // Neutral gray backdrop in Light Clear -> zero artificial chromatic glaze.
        let lightNeutralOptics = LiquidGlassOptics.derive(from: neutral, isDark: false)
        XCTAssertEqual(lightNeutralOptics.interiorGlazeOpacity, 0.0, accuracy: 0.0001)

        // ResolvedWidgetAppearance applies clearBackdropOptics in both Clear and Dark Clear when transparency is enabled.
        var clearCfg = DesktopWidgetConfiguration()
        clearCfg.theme = .darkClear
        let clearResolved = ResolvedWidgetAppearance.resolve(
            configuration: clearCfg,
            system: .defaultDark,
            backdropColor: blueSky
        )
        XCTAssertEqual(clearResolved.surfaceMode, .clear(isDark: true))
        XCTAssertNotNil(clearResolved.clearBackdropOptics)

        let reducedSys = SystemWidgetAppearanceSnapshot.parse(
            interfaceStyle: "Dark",
            iconAppearanceTheme: "ClearDark",
            iconTintName: nil,
            customTintString: nil,
            accentColor: .defaultAccent,
            reduceTransparency: true,
            increaseContrast: false,
            isDesktopFrontmost: true
        )
        let reducedResolved = ResolvedWidgetAppearance.resolve(
            configuration: clearCfg,
            system: reducedSys,
            backdropColor: blueSky
        )
        XCTAssertNil(reducedResolved.clearBackdropOptics, "Reduce Transparency must disable Clear backdrop optics")

        // Point-space Liquid Glass bevel mask: 1.0 at top/bottom, strictly 0.0 along vertical straight sides,
        // scaling corner stop fraction inversely with card height across Small (164pt) and Large (344pt).
        let smallStops = LiquidGlassBevelOverlay.edgeMaskStopOpacities(cornerRadius: 28, cardHeight: 164, power: 2.75)
        let largeStops = LiquidGlassBevelOverlay.edgeMaskStopOpacities(cornerRadius: 28, cardHeight: 344, power: 2.75)
        XCTAssertEqual(smallStops.first?.opacity ?? -1, 1.0, accuracy: 0.001)
        XCTAssertEqual(smallStops.last?.opacity ?? -1, 1.0, accuracy: 0.001)
        // Middle two stops frame the vertical walls and must be strictly 0.0.
        let midIdx = smallStops.count / 2
        XCTAssertEqual(smallStops[midIdx - 1].opacity, 0.0, accuracy: 0.0001)
        XCTAssertEqual(smallStops[midIdx].opacity, 0.0, accuracy: 0.0001)
        XCTAssertEqual(largeStops[midIdx - 1].opacity, 0.0, accuracy: 0.0001)
        // Same physical point distance from top edge (`0.96 * 28 pt`) -> smaller fraction on Large card.
        XCTAssertEqual(smallStops[midIdx - 1].location * 164, largeStops[midIdx - 1].location * 344, accuracy: 0.05)

        // Live sky backdrop resolver tracks day vs night and top-to-bottom coordinates accurately.
        let daySky = DesktopBackdropColorResolver.liveSkyColor(for: .preview(kind: .clear, time: .day), normalizedY: 0.25)
        let nightSky = DesktopBackdropColorResolver.liveSkyColor(for: .preview(kind: .clear, time: .night), normalizedY: 0.25)
        XCTAssertGreaterThan(daySky.blue, daySky.red + 0.30, "Clear day sky must be distinctly blue")
        XCTAssertGreaterThan(daySky.blue, nightSky.blue + 0.25, "Day sky must be substantially brighter than night sky")

        let norm = DesktopBackdropColorResolver.normalizedTopLeftRect(
            cardFrame: CGRect(x: 100, y: 700, width: 164, height: 164),
            in: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertEqual(norm.minX, 100.0 / 1440.0, accuracy: 0.001)
        XCTAssertEqual(norm.minY, (900.0 - 864.0) / 900.0, accuracy: 0.001)
    }

    @MainActor
    func testDustLayerViewRendersExactParticleFieldWithCoalescedTimerAndPassesHitTestsThrough() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dustView = DustLayerNSView(frame: NSRect(x: 0, y: 0, width: 124, height: 18.5))
        dustView.configure(
            field: .sharedDefault,
            tint: WidgetRGBColor(red: 0.95, green: 0.97, blue: 1.0),
            speedMultiplier: DustParticleField.calmSpeedMultiplier,
            targetFPS: 15
        )
        XCTAssertNil(dustView.hitTest(NSPoint(x: 20, y: 8)), "Dust layer must never intercept widget drag or clicks")
        XCTAssertFalse(dustView.isTimerRunning, "Detached dust layer must not run a timer before attaching to a window")

        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 124, height: 18.5),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { dustView.stopTimer(); window.orderOut(nil); window.contentView = nil; window.close() }
        window.contentView = dustView
        XCTAssertTrue(dustView.isTimerRunning)
        XCTAssertEqual(dustView.activeTimerFPS, 15)

        let rep = try XCTUnwrap(dustView.bitmapImageRepForCachingDisplay(in: dustView.bounds))
        dustView.cacheDisplay(in: dustView.bounds, to: rep)
        var nonTransparentPixels = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.05 {
                    nonTransparentPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(nonTransparentPixels, 40, "Dust layer should render crisp visible particles")

        dustView.configure(
            field: .sharedDefault,
            tint: WidgetRGBColor(red: 0.95, green: 0.97, blue: 1.0),
            speedMultiplier: DustParticleField.calmSpeedMultiplier,
            targetFPS: 0
        )
        XCTAssertFalse(dustView.isTimerRunning, "Paused dust layer must cancel its timer cleanly")
    }
}
