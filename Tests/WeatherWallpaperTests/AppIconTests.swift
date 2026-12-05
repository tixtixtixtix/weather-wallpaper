import AppKit
import XCTest
import WeatherCore
@testable import WeatherWallpaper

final class AppIconTests: XCTestCase {
    private static func utcDate(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> Date {
        var components = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(secondsFromGMT: 0))
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return components.date!
    }

    private static func makeSnapshot(city: City, kind: WeatherKind, at date: Date) -> WeatherSnapshot {
        WeatherSnapshot(
            cityID: city.id,
            observedAt: date,
            fetchedAt: date,
            expiresAt: date.addingTimeInterval(900),
            kind: kind,
            conditionDescription: kind.title,
            symbolName: kind.symbol,
            temperatureCelsius: 18,
            cloudCover: 0.4,
            precipitationMillimetersPerHour: 0,
            windMetersPerSecond: 3,
            windDirectionDegrees: 180,
            visibilityMeters: 10_000,
            provider: .openMeteo
        )
    }

    func testIconTimeOfDayMapsSolarPreviewAndPolarStates() {
        XCTAssertEqual(IconTimeOfDay.from(solar: .preview(.day)), .day)
        XCTAssertEqual(IconTimeOfDay.from(solar: .preview(.dawn)), .twilight)
        XCTAssertEqual(IconTimeOfDay.from(solar: .preview(.dusk)), .twilight)
        XCTAssertEqual(IconTimeOfDay.from(solar: .preview(.night)), .night)

        XCTAssertEqual(IconTimeOfDay.from(previewTime: .day), .day)
        XCTAssertEqual(IconTimeOfDay.from(previewTime: .dawn), .twilight)
        XCTAssertEqual(IconTimeOfDay.from(previewTime: .dusk), .twilight)
        XCTAssertEqual(IconTimeOfDay.from(previewTime: .night), .night)

        // Boundary behavior between civil twilight and deep night
        XCTAssertEqual(
            IconTimeOfDay.from(solar: SolarState(daylight: 0, twilight: 0.66, sunPosition: .zero, moonIllumination: 0.5)),
            .twilight
        )
        XCTAssertEqual(
            IconTimeOfDay.from(solar: SolarState(daylight: 0, twilight: 0.50, sunPosition: .zero, moonIllumination: 0.5)),
            .night
        )
        XCTAssertEqual(
            IconTimeOfDay.from(solar: SolarState(daylight: 0.85, twilight: 0.45, sunPosition: .zero, moonIllumination: 0.5)),
            .day
        )

        // Real astronomy: London summer noon vs midnight, and Svalbard polar day vs polar night
        let londonNoon = SolarCalculator.state(at: Self.utcDate(year: 2026, month: 6, day: 21, hour: 12), latitude: 51.5, longitude: -0.1)
        let londonMidnight = SolarCalculator.state(at: Self.utcDate(year: 2026, month: 6, day: 21, hour: 0), latitude: 51.5, longitude: -0.1)
        let svalbardSummer = SolarCalculator.state(at: Self.utcDate(year: 2026, month: 6, day: 21, hour: 0), latitude: 78.22, longitude: 15.63)
        let svalbardWinter = SolarCalculator.state(at: Self.utcDate(year: 2026, month: 12, day: 21, hour: 12), latitude: 78.22, longitude: 15.63)

        XCTAssertEqual(IconTimeOfDay.from(solar: londonNoon), .day)
        XCTAssertEqual(IconTimeOfDay.from(solar: londonMidnight), .night)
        XCTAssertEqual(IconTimeOfDay.from(solar: svalbardSummer), .day)
        XCTAssertEqual(IconTimeOfDay.from(solar: svalbardWinter), .night)
    }

    func testAppIconPreferencesDefaultOnAndPersistCompatibly() throws {
        let decodedDefault = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(Preferences()))
        XCTAssertNil(decodedDefault.dynamicIconEnabled)
        XCTAssertNil(decodedDefault.staticAppIcon)
        XCTAssertTrue(decodedDefault.resolvedDynamicIconEnabled)
        XCTAssertTrue(decodedDefault.effectiveDynamicIconEnabled)
        XCTAssertEqual(decodedDefault.resolvedStaticAppIcon, .partlyCloudy)

        // Legacy saved "classic" raw value decodes cleanly to .partlyCloudy.
        var legacyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Preferences())) as? [String: Any])
        legacyObject["staticAppIcon"] = "classic"
        legacyObject["dynamicIconEnabled"] = false
        let legacyJSON = try JSONSerialization.data(withJSONObject: legacyObject)
        let decodedLegacy = try JSONDecoder().decode(Preferences.self, from: legacyJSON)
        XCTAssertFalse(decodedLegacy.resolvedDynamicIconEnabled)
        XCTAssertEqual(decodedLegacy.resolvedStaticAppIcon, .partlyCloudy)

        for icon in StaticAppIcon.allCases {
            var prefs = Preferences()
            prefs.dynamicIconEnabled = false
            prefs.staticAppIcon = icon
            let roundTrip = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
            XCTAssertFalse(roundTrip.resolvedDynamicIconEnabled)
            XCTAssertFalse(roundTrip.effectiveDynamicIconEnabled)
            XCTAssertEqual(roundTrip.resolvedStaticAppIcon, icon)
        }
    }

    func testPreviewWallpaperOverridesAndTurnsOffDynamicIcon() {
        var prefs = Preferences()
        XCTAssertTrue(prefs.resolvedDynamicIconEnabled)
        XCTAssertTrue(prefs.effectiveDynamicIconEnabled)

        prefs.applyPreviewWallpaper(
            kind: .thunderstorm,
            time: .night,
            moonPhase: .waxingGibbous,
            cloudGenus: nil,
            cloudDevelopment: nil
        )
        XCTAssertEqual(prefs.wallpaperSource, .preview)
        XCTAssertTrue(prefs.wallpaperEnabled)
        XCTAssertEqual(prefs.dynamicIconEnabled, false)
        XCTAssertTrue(prefs.isPreviewWallpaperApplied)
        XCTAssertFalse(prefs.effectiveDynamicIconEnabled)

        // Removing the wallpaper ends the active override while keeping the setting turned off.
        prefs.wallpaperEnabled = false
        XCTAssertFalse(prefs.isPreviewWallpaperApplied)
        XCTAssertFalse(prefs.resolvedDynamicIconEnabled)

        // Re-enabling dynamic icon then resuming a preview wallpaper turns it off again.
        prefs.dynamicIconEnabled = true
        XCTAssertTrue(prefs.effectiveDynamicIconEnabled)
        prefs.resumeWallpaperState()
        XCTAssertEqual(prefs.dynamicIconEnabled, false)
        XCTAssertFalse(prefs.effectiveDynamicIconEnabled)

        // Legacy saved preferences with preview wallpaper active and nil dynamicIconEnabled are still overridden off.
        var legacyPreview = Preferences()
        legacyPreview.wallpaperEnabled = true
        legacyPreview.wallpaperSource = .preview
        legacyPreview.dynamicIconEnabled = nil
        XCTAssertFalse(legacyPreview.effectiveDynamicIconEnabled)
    }

    func testAppIconResolverHandlesAllConditionsTimesStaticAndPreviewOverride() {
        let london = City(name: "London", region: "United Kingdom", latitude: 51.5, longitude: -0.1, timeZoneIdentifier: "Europe/London")
        let noon = Self.utcDate(year: 2026, month: 6, day: 21, hour: 12)
        let midnight = Self.utcDate(year: 2026, month: 6, day: 21, hour: 0)

        var prefs = Preferences()
        // Default ON with no city falls back to Partly Cloudy static icon.
        XCTAssertEqual(
            AppIconResolver.resolve(preferences: prefs, snapshot: nil, city: nil, now: noon),
            .static(.partlyCloudy)
        )

        // Default ON with city but no snapshot yet reflects time of day with partlyCloudy.
        XCTAssertEqual(
            AppIconResolver.resolve(preferences: prefs, snapshot: nil, city: london, now: midnight),
            .dynamic(kind: .partlyCloudy, timeOfDay: .night)
        )

        // Default ON with live snapshots resolves every WeatherKind across day and night.
        for kind in WeatherKind.allCases {
            let daySnap = Self.makeSnapshot(city: london, kind: kind, at: noon)
            XCTAssertEqual(
                AppIconResolver.resolve(preferences: prefs, snapshot: daySnap, city: london, now: noon),
                .dynamic(kind: kind, timeOfDay: .day)
            )
            let nightSnap = Self.makeSnapshot(city: london, kind: kind, at: midnight)
            XCTAssertEqual(
                AppIconResolver.resolve(preferences: prefs, snapshot: nightSnap, city: london, now: midnight),
                .dynamic(kind: kind, timeOfDay: .night)
            )
        }

        // Snapshot from a different city is ignored cleanly.
        let tokyo = City(name: "Tokyo", region: "Japan", latitude: 35.68, longitude: 139.69, timeZoneIdentifier: "Asia/Tokyo")
        let tokyoStorm = Self.makeSnapshot(city: tokyo, kind: .thunderstorm, at: noon)
        XCTAssertEqual(
            AppIconResolver.resolve(preferences: prefs, snapshot: tokyoStorm, city: london, now: noon),
            .dynamic(kind: .partlyCloudy, timeOfDay: .day)
        )

        // Turning dynamic OFF selects the chosen static icon regardless of live weather.
        prefs.dynamicIconEnabled = false
        prefs.staticAppIcon = .obsidian
        let stormSnap = Self.makeSnapshot(city: london, kind: .thunderstorm, at: midnight)
        XCTAssertEqual(
            AppIconResolver.resolve(preferences: prefs, snapshot: stormSnap, city: london, now: midnight),
            .static(.obsidian)
        )

        // Active preview wallpaper overrides dynamic icon off even if dynamicIconEnabled is true.
        prefs.dynamicIconEnabled = true
        prefs.wallpaperEnabled = true
        prefs.wallpaperSource = .preview
        prefs.staticAppIcon = .storm
        XCTAssertEqual(
            AppIconResolver.resolve(preferences: prefs, snapshot: stormSnap, city: london, now: noon),
            .static(.storm)
        )
    }

    @MainActor
    func testAppIconControllerDeduplicatesAppliesAndReappliesOnRegularPolicy() {
        NSApplication.shared.setActivationPolicy(.prohibited)

        var appliedImages: [NSImage?] = []
        let stubImage = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        var missingMode = false
        let controller = AppIconController(
            loadAssetImage: { _ in missingMode ? nil : stubImage },
            applyIcon: { appliedImages.append($0) }
        )

        // Deduplicates identical discrete keys without extra Dock updates.
        controller.apply(key: .dynamic(kind: .rain, timeOfDay: .day))
        controller.apply(key: .dynamic(kind: .rain, timeOfDay: .day))
        XCTAssertEqual(appliedImages.count, 1)
        XCTAssertNotNil(appliedImages.last ?? nil)

        // Switching to a new key applies once.
        controller.apply(key: .dynamic(kind: .thunderstorm, timeOfDay: .night))
        XCTAssertEqual(appliedImages.count, 2)

        // Re-applying for Dock visibility re-sends the cached framed icon.
        controller.reapplyForDockVisibility()
        XCTAssertEqual(appliedImages.count, 3)
        XCTAssertTrue(appliedImages[1] === appliedImages[2])

        // Missing asset falls back cleanly to nil (bundle default).
        missingMode = true
        controller.apply(key: .static(.obsidian))
        XCTAssertEqual(appliedImages.count, 4)
        XCTAssertNil(appliedImages[3])

        // Verify WindowPresenceController triggers onDidEnterRegularPolicy on .accessory -> .regular.
        var regularTransitions = 0
        let presence = WindowPresenceController(setPolicy: { _ in }, restoreSettingsIfVisible: {})
        presence.onDidEnterRegularPolicy = { regularTransitions += 1 }
        presence.setKeepInDock(true)
        presence.setKeepInDock(false)
        presence.setKeepInDock(true)
        XCTAssertEqual(regularTransitions, 2)
    }

    @MainActor
    func testAllDynamicAndStaticIconAssetsExistAndDockFramingMatchesStandardInset() throws {
        var testedAssets: Set<String> = []
        for kind in WeatherKind.allCases {
            for time in IconTimeOfDay.allCases {
                let key = AppIconKey.dynamic(kind: kind, timeOfDay: time)
                testedAssets.insert(key.assetName)
                let image = AppIconController.resolvedAssetImage(named: key.assetName)
                XCTAssertNotNil(image, "Missing dynamic app icon asset \(key.assetName)")
            }
        }
        for time in IconTimeOfDay.allCases {
            let fogKey = AppIconKey.dynamic(kind: .fog, timeOfDay: time)
            let cloudyKey = AppIconKey.dynamic(kind: .cloudy, timeOfDay: time)
            XCTAssertEqual(fogKey.assetName, cloudyKey.assetName)
            XCTAssertEqual(fogKey.statusTitle, "Fog · \(time.title)")
        }

        XCTAssertEqual(StaticAppIcon.allCases.count, 10)
        for icon in StaticAppIcon.allCases {
            let key = AppIconKey.static(icon)
            testedAssets.insert(key.assetName)
            let image = AppIconController.resolvedAssetImage(named: key.assetName)
            XCTAssertNotNil(image, "Missing static app icon asset \(key.assetName)")
        }
        XCTAssertEqual(testedAssets.count, 25)

        let sample = try XCTUnwrap(AppIconController.resolvedAssetImage(named: StaticAppIcon.partlyCloudy.assetName))
        let framed = AppIconController.dockFramedImage(from: sample, canvasPixels: 512)
        let rep = try XCTUnwrap(framed.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(rep.pixelsWide, 512)
        XCTAssertEqual(rep.pixelsHigh, 512)

        var minX = rep.pixelsWide
        var maxX = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                if let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.6 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                }
            }
        }
        let insetFraction = Double(minX) / Double(rep.pixelsWide)
        XCTAssertEqual(insetFraction, Double(AppIconController.standardDockInsetFraction), accuracy: 0.015)
        XCTAssertGreaterThan(maxX - minX, 380)
    }
}
