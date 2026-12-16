import AppKit
import Observation
import SwiftUI
import WeatherCore

/// Observable state rendered by `WeatherWidgetRootView` without holding a strong reference
/// back to `AppModel`, eliminating retain cycles while keeping live SwiftUI reactivity.
@MainActor
@Observable
final class WeatherWidgetState {
    var data: WeatherWidgetData
    var configuration: DesktopWidgetConfiguration
    var systemAppearance: SystemWidgetAppearanceSnapshot
    var timeFormat: TimeFormatPreference
    var isRefreshing = false
    var isOccluded = false
    var isHovered = false
    var isPeekHoverConfirmed = false
    var isDragging = false
    var isLowPower = false
    var isReduceMotion = false
    var isSuspended = false
    var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    var backdropColor: WidgetRGBColor? = nil

    init(
        data: WeatherWidgetData = .fallback(),
        configuration: DesktopWidgetConfiguration = DesktopWidgetConfiguration(),
        systemAppearance: SystemWidgetAppearanceSnapshot = .defaultDark,
        timeFormat: TimeFormatPreference = .system
    ) {
        self.data = data
        self.configuration = configuration.sanitized
        self.systemAppearance = systemAppearance
        self.timeFormat = timeFormat
    }

    var anonymizeLocation: Bool {
        get { configuration.anonymizeLocation }
        set { configuration.anonymizeLocation = newValue }
    }

    /// True anonymization: returns `false` only when anonymization is off or the user
    /// explicitly enabled Peek on Hover and has dwelled over the widget past intent delay.
    var effectiveAnonymizeLocation: Bool {
        guard configuration.anonymizeLocation else { return false }
        if configuration.revealLocationOnHover && isPeekHoverConfirmed && !isDragging {
            return false
        }
        return true
    }

    var resolvedAppearance: ResolvedWidgetAppearance {
        ResolvedWidgetAppearance.resolve(
            configuration: configuration,
            system: systemAppearance,
            isHovered: isHovered || isDragging,
            backdropColor: backdropColor
        )
    }

    var dustCadence: DustAnimationCadence {
        DustAnimationCadence.resolve(
            isOccluded: isOccluded,
            isLowPowerMode: isLowPower,
            isReduceMotion: isReduceMotion,
            isSuspended: isSuspended,
            thermalState: thermalState
        )
    }
}

/// View data rendered by `WeatherWidgetView`, sourced from the app's live Open-Meteo
/// `WeatherSnapshot` with a clean fallback when no live snapshot has loaded yet.
struct WeatherWidgetData: Equatable, Sendable {
    let locationName: String
    let temperatureCelsius: Double
    let highCelsius: Double
    let lowCelsius: Double
    let conditionDescription: String
    let symbolName: String
    let kind: WeatherKind
    let isDaylight: Bool
    let isPlaceholder: Bool
    let isStale: Bool
    let timeZoneIdentifier: String
    let upcomingHours: [HourlyOutlook]
    let dailyForecast: [DailyOutlook]
    let windMetersPerSecond: Double
    let cloudCover: Double
    let visibilityMeters: Double
    let precipitationMillimetersPerHour: Double
    let observedAt: Date

    var timeZone: TimeZone {
        TimeZone(identifier: timeZoneIdentifier) ?? .gmt
    }

    func formattedTemperature(unit: DesktopWidgetTemperatureUnit = .system) -> String {
        WeatherFormatting.narrowTemperature(temperatureCelsius, unit: unit)
    }

    var formattedTemperature: String {
        formattedTemperature(unit: .system)
    }

    func formattedHighLow(unit: DesktopWidgetTemperatureUnit = .system) -> String {
        let high = WeatherFormatting.narrowTemperature(highCelsius, unit: unit)
        let low = WeatherFormatting.narrowTemperature(lowCelsius, unit: unit)
        return "H:\(high) L:\(low)"
    }

    var formattedHighLow: String {
        formattedHighLow(unit: .system)
    }

    var formattedWind: String {
        Measurement(value: max(0, windMetersPerSecond), unit: UnitSpeed.metersPerSecond)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                    numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    var formattedCloudCover: String {
        max(0, min(1, cloudCover)).formatted(.percent.precision(.fractionLength(0)))
    }

    var formattedVisibility: String {
        let km = max(0, visibilityMeters) / 1000.0
        return Measurement(value: km, unit: UnitLength.kilometers)
            .formatted(.measurement(width: .abbreviated, usage: .road,
                                    numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    func accessibilitySummary(
        anonymized: Bool,
        unit: DesktopWidgetTemperatureUnit = .system
    ) -> String {
        let location = anonymized ? "Location hidden" : locationName
        let temp = formattedTemperature(unit: unit)
        let high = WeatherFormatting.narrowTemperature(highCelsius, unit: unit)
        let low = WeatherFormatting.narrowTemperature(lowCelsius, unit: unit)
        return "\(location), \(temp), \(conditionDescription), High \(high), Low \(low)"
    }

    static func from(
        snapshot: WeatherSnapshot?,
        city: City?,
        upcomingHours: [HourlyOutlook] = [],
        isStale: Bool = false
    ) -> WeatherWidgetData {
        if let snapshot {
            let range = snapshot.resolvedDailyRangeCelsius
            let isDaylight = !snapshot.symbolName.contains("moon")
            let hours = upcomingHours.isEmpty ? snapshot.hourly : upcomingHours
            let daily = Self.resolvedDailyForecast(from: snapshot, fallbackRange: range)
            return WeatherWidgetData(
                locationName: city?.name ?? "Weather",
                temperatureCelsius: snapshot.temperatureCelsius,
                highCelsius: range.high,
                lowCelsius: range.low,
                conditionDescription: snapshot.conditionDescription,
                symbolName: snapshot.symbolName,
                kind: snapshot.kind,
                isDaylight: isDaylight,
                isPlaceholder: false,
                isStale: isStale,
                timeZoneIdentifier: city?.timeZoneIdentifier ?? TimeZone.current.identifier,
                upcomingHours: Array(hours.prefix(6)),
                dailyForecast: daily,
                windMetersPerSecond: snapshot.windMetersPerSecond,
                cloudCover: snapshot.cloudCover,
                visibilityMeters: snapshot.visibilityMeters,
                precipitationMillimetersPerHour: snapshot.precipitationMillimetersPerHour,
                observedAt: snapshot.observedAt
            )
        }
        return fallback(cityName: city?.name, timeZoneIdentifier: city?.timeZoneIdentifier)
    }

    private static func resolvedDailyForecast(
        from snapshot: WeatherSnapshot,
        fallbackRange: (high: Double, low: Double)
    ) -> [DailyOutlook] {
        if let daily = snapshot.daily, !daily.isEmpty {
            return Array(daily.prefix(5))
        }
        // Clean fallback for older cached snapshots before 5-day daily fields were fetched.
        return [
            DailyOutlook(
                date: snapshot.observedAt,
                kind: snapshot.kind,
                symbolName: snapshot.symbolName,
                highCelsius: fallbackRange.high,
                lowCelsius: fallbackRange.low,
                precipitationChance: snapshot.hourly.first?.precipitationChance ?? 0
            )
        ]
    }

    /// Clean fallback weather presentation used before a city or live forecast is available.
    static func fallback(
        cityName: String? = nil,
        timeZoneIdentifier: String? = nil
    ) -> WeatherWidgetData {
        let base = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let sampleHours: [HourlyOutlook] = [
            HourlyOutlook(date: base.addingTimeInterval(3600 * 1), kind: .cloudy, symbolName: "cloud.fill", temperatureCelsius: 21, precipitationChance: 0.1),
            HourlyOutlook(date: base.addingTimeInterval(3600 * 2), kind: .partlyCloudy, symbolName: "cloud.sun.fill", temperatureCelsius: 22, precipitationChance: 0.05),
            HourlyOutlook(date: base.addingTimeInterval(3600 * 3), kind: .partlyCloudy, symbolName: "cloud.sun.fill", temperatureCelsius: 20, precipitationChance: 0.0),
            HourlyOutlook(date: base.addingTimeInterval(3600 * 4), kind: .clear, symbolName: "sun.max.fill", temperatureCelsius: 18, precipitationChance: 0.0),
            HourlyOutlook(date: base.addingTimeInterval(3600 * 5), kind: .partlyCloudy, symbolName: "cloud.moon.fill", temperatureCelsius: 16, precipitationChance: 0.0),
            HourlyOutlook(date: base.addingTimeInterval(3600 * 6), kind: .clear, symbolName: "moon.stars.fill", temperatureCelsius: 14, precipitationChance: 0.0)
        ]
        let sampleDaily: [DailyOutlook] = [
            DailyOutlook(date: base, kind: .cloudy, symbolName: "cloud.fill", highCelsius: 22, lowCelsius: 13, precipitationChance: 0.1),
            DailyOutlook(date: base.addingTimeInterval(86_400 * 1), kind: .partlyCloudy, symbolName: "cloud.sun.fill", highCelsius: 24, lowCelsius: 14, precipitationChance: 0.05),
            DailyOutlook(date: base.addingTimeInterval(86_400 * 2), kind: .clear, symbolName: "sun.max.fill", highCelsius: 26, lowCelsius: 15, precipitationChance: 0.0),
            DailyOutlook(date: base.addingTimeInterval(86_400 * 3), kind: .rain, symbolName: "cloud.rain.fill", highCelsius: 19, lowCelsius: 12, precipitationChance: 0.65),
            DailyOutlook(date: base.addingTimeInterval(86_400 * 4), kind: .partlyCloudy, symbolName: "cloud.sun.fill", highCelsius: 21, lowCelsius: 11, precipitationChance: 0.15)
        ]
        return WeatherWidgetData(
            locationName: cityName ?? "Cupertino",
            temperatureCelsius: 21,
            highCelsius: 22,
            lowCelsius: 13,
            conditionDescription: "Mostly Cloudy",
            symbolName: "cloud.fill",
            kind: .cloudy,
            isDaylight: true,
            isPlaceholder: true,
            isStale: false,
            timeZoneIdentifier: timeZoneIdentifier ?? TimeZone.current.identifier,
            upcomingHours: sampleHours,
            dailyForecast: sampleDaily,
            windMetersPerSecond: 3.6,
            cloudCover: 0.68,
            visibilityMeters: 16_000,
            precipitationMillimetersPerHour: 0,
            observedAt: base
        )
    }
}

/// Apple Weather-calibrated atmospheric sky gradients and Liquid Glass tint colors.
struct WeatherWidgetTheme: Equatable, Sendable {
    let topRGB: WidgetRGBColor
    let midRGB: WidgetRGBColor
    let bottomRGB: WidgetRGBColor
    let darkTopRGB: WidgetRGBColor
    let darkBottomRGB: WidgetRGBColor

    var topTint: Color { topRGB.swiftUIColor }
    var midTint: Color { midRGB.swiftUIColor }
    var bottomTint: Color { bottomRGB.swiftUIColor }
    var darkTopTint: Color { darkTopRGB.swiftUIColor }
    var darkBottomTint: Color { darkBottomRGB.swiftUIColor }

    func glassTintNSColor(for mode: ResolvedWidgetAppearance.SurfaceMode, intensity: Double) -> NSColor? {
        let clampedIntensity = min(1.0, max(0.25, intensity))
        switch mode {
        case .weather:
            return midRGB.nsColor.withAlphaComponent(0.48 + 0.34 * clampedIntensity)
        case .dark:
            let mid = WidgetRGBColor(
                red: (darkTopRGB.red + darkBottomRGB.red) * 0.5,
                green: (darkTopRGB.green + darkBottomRGB.green) * 0.5,
                blue: (darkTopRGB.blue + darkBottomRGB.blue) * 0.5
            )
            return mid.nsColor.withAlphaComponent(0.58 + 0.30 * clampedIntensity)
        case .clear:
            return nil
        case let .tinted(isDark, color):
            if isDark {
                // Dark Tinted uses `.clear` native glass with our deep obsidian velvet glaze
                // inside SwiftUI so the card stays pitch obsidian-black rather than mid-gray.
                return nil
            }
            // Light Tinted uses rich chromatic frosted `.regular` glass.
            let alpha = 0.38 + 0.34 * clampedIntensity
            return color.nsColor.withAlphaComponent(min(0.86, alpha))
        }
    }

    static func theme(for kind: WeatherKind, isDaylight: Bool) -> WeatherWidgetTheme {
        switch (kind, isDaylight) {
        case (.clear, true):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.11, green: 0.40, blue: 0.79),
                midRGB: WidgetRGBColor(red: 0.22, green: 0.55, blue: 0.89),
                bottomRGB: WidgetRGBColor(red: 0.36, green: 0.70, blue: 0.95),
                darkTopRGB: WidgetRGBColor(red: 0.08, green: 0.12, blue: 0.20),
                darkBottomRGB: WidgetRGBColor(red: 0.12, green: 0.18, blue: 0.29)
            )
        case (.clear, false):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.04, green: 0.07, blue: 0.17),
                midRGB: WidgetRGBColor(red: 0.08, green: 0.13, blue: 0.26),
                bottomRGB: WidgetRGBColor(red: 0.13, green: 0.21, blue: 0.36),
                darkTopRGB: WidgetRGBColor(red: 0.05, green: 0.07, blue: 0.13),
                darkBottomRGB: WidgetRGBColor(red: 0.09, green: 0.12, blue: 0.20)
            )
        case (.partlyCloudy, true):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.15, green: 0.40, blue: 0.65),
                midRGB: WidgetRGBColor(red: 0.28, green: 0.51, blue: 0.72),
                bottomRGB: WidgetRGBColor(red: 0.41, green: 0.62, blue: 0.79),
                darkTopRGB: WidgetRGBColor(red: 0.09, green: 0.13, blue: 0.19),
                darkBottomRGB: WidgetRGBColor(red: 0.14, green: 0.19, blue: 0.27)
            )
        case (.partlyCloudy, false):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.08, green: 0.13, blue: 0.21),
                midRGB: WidgetRGBColor(red: 0.13, green: 0.19, blue: 0.29),
                bottomRGB: WidgetRGBColor(red: 0.19, green: 0.26, blue: 0.36),
                darkTopRGB: WidgetRGBColor(red: 0.07, green: 0.09, blue: 0.15),
                darkBottomRGB: WidgetRGBColor(red: 0.12, green: 0.15, blue: 0.22)
            )
        case (.cloudy, true):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.35, green: 0.41, blue: 0.48),
                midRGB: WidgetRGBColor(red: 0.28, green: 0.35, blue: 0.41),
                bottomRGB: WidgetRGBColor(red: 0.23, green: 0.29, blue: 0.35),
                darkTopRGB: WidgetRGBColor(red: 0.11, green: 0.13, blue: 0.17),
                darkBottomRGB: WidgetRGBColor(red: 0.16, green: 0.19, blue: 0.24)
            )
        case (.cloudy, false):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.26, green: 0.32, blue: 0.38),
                midRGB: WidgetRGBColor(red: 0.19, green: 0.24, blue: 0.30),
                bottomRGB: WidgetRGBColor(red: 0.14, green: 0.18, blue: 0.24),
                darkTopRGB: WidgetRGBColor(red: 0.08, green: 0.10, blue: 0.14),
                darkBottomRGB: WidgetRGBColor(red: 0.13, green: 0.15, blue: 0.20)
            )
        case (.rain, true):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.24, green: 0.32, blue: 0.40),
                midRGB: WidgetRGBColor(red: 0.18, green: 0.26, blue: 0.33),
                bottomRGB: WidgetRGBColor(red: 0.14, green: 0.20, blue: 0.27),
                darkTopRGB: WidgetRGBColor(red: 0.08, green: 0.11, blue: 0.16),
                darkBottomRGB: WidgetRGBColor(red: 0.13, green: 0.17, blue: 0.23)
            )
        case (.rain, false):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.21, green: 0.28, blue: 0.35),
                midRGB: WidgetRGBColor(red: 0.15, green: 0.21, blue: 0.27),
                bottomRGB: WidgetRGBColor(red: 0.11, green: 0.16, blue: 0.22),
                darkTopRGB: WidgetRGBColor(red: 0.07, green: 0.10, blue: 0.15),
                darkBottomRGB: WidgetRGBColor(red: 0.12, green: 0.15, blue: 0.21)
            )
        case (.thunderstorm, true):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.30, green: 0.35, blue: 0.41),
                midRGB: WidgetRGBColor(red: 0.22, green: 0.27, blue: 0.32),
                bottomRGB: WidgetRGBColor(red: 0.17, green: 0.21, blue: 0.26),
                darkTopRGB: WidgetRGBColor(red: 0.08, green: 0.09, blue: 0.14),
                darkBottomRGB: WidgetRGBColor(red: 0.13, green: 0.15, blue: 0.21)
            )
        case (.thunderstorm, false):
            // Sampled directly from Apple's native macOS Tahoe nighttime thunderstorm widget.
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.384, green: 0.431, blue: 0.490),
                midRGB: WidgetRGBColor(red: 0.247, green: 0.306, blue: 0.341),
                bottomRGB: WidgetRGBColor(red: 0.208, green: 0.251, blue: 0.302),
                darkTopRGB: WidgetRGBColor(red: 0.08, green: 0.09, blue: 0.14),
                darkBottomRGB: WidgetRGBColor(red: 0.13, green: 0.15, blue: 0.21)
            )
        case (.snow, true), (.sleet, true):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.36, green: 0.47, blue: 0.58),
                midRGB: WidgetRGBColor(red: 0.45, green: 0.56, blue: 0.66),
                bottomRGB: WidgetRGBColor(red: 0.55, green: 0.64, blue: 0.73),
                darkTopRGB: WidgetRGBColor(red: 0.12, green: 0.15, blue: 0.20),
                darkBottomRGB: WidgetRGBColor(red: 0.17, green: 0.21, blue: 0.27)
            )
        case (.snow, false), (.sleet, false):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.15, green: 0.20, blue: 0.28),
                midRGB: WidgetRGBColor(red: 0.20, green: 0.27, blue: 0.36),
                bottomRGB: WidgetRGBColor(red: 0.26, green: 0.34, blue: 0.43),
                darkTopRGB: WidgetRGBColor(red: 0.10, green: 0.13, blue: 0.18),
                darkBottomRGB: WidgetRGBColor(red: 0.15, green: 0.19, blue: 0.25)
            )
        case (.fog, _):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.42, green: 0.47, blue: 0.51),
                midRGB: WidgetRGBColor(red: 0.34, green: 0.39, blue: 0.43),
                bottomRGB: WidgetRGBColor(red: 0.27, green: 0.32, blue: 0.36),
                darkTopRGB: WidgetRGBColor(red: 0.12, green: 0.13, blue: 0.15),
                darkBottomRGB: WidgetRGBColor(red: 0.17, green: 0.19, blue: 0.21)
            )
        case (.windy, _):
            return WeatherWidgetTheme(
                topRGB: WidgetRGBColor(red: 0.18, green: 0.42, blue: 0.58),
                midRGB: WidgetRGBColor(red: 0.28, green: 0.51, blue: 0.67),
                bottomRGB: WidgetRGBColor(red: 0.38, green: 0.61, blue: 0.75),
                darkTopRGB: WidgetRGBColor(red: 0.10, green: 0.14, blue: 0.19),
                darkBottomRGB: WidgetRGBColor(red: 0.15, green: 0.20, blue: 0.26)
            )
        }
    }
}

/// Behind-window frosted surface (`NSVisualEffectView`) masked to a continuous rounded
/// rectangle, used as fallback on macOS 14–15 when `NSGlassEffectView` is unavailable.
struct WeatherWidgetVisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var cornerRadius: CGFloat = WeatherWidgetView.cornerRadius
    var prefersDark: Bool = true

    func makeNSView(context: Context) -> ContinuousMaskedVisualEffectView {
        let view = ContinuousMaskedVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.cornerRadius = cornerRadius
        view.appearance = NSAppearance(named: prefersDark ? .darkAqua : .aqua)
        return view
    }

    func updateNSView(_ nsView: ContinuousMaskedVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.cornerRadius != cornerRadius { nsView.cornerRadius = cornerRadius }
        let targetName: NSAppearance.Name = prefersDark ? .darkAqua : .aqua
        if nsView.appearance?.name != targetName {
            nsView.appearance = NSAppearance(named: targetName)
        }
    }
}

/// Custom `NSVisualEffectView` that passes all mouse events straight to the widget drag/menu
/// container while masking its backdrop to a SwiftUI continuous rounded rectangle.
@MainActor
final class ContinuousMaskedVisualEffectView: NSVisualEffectView {
    var cornerRadius: CGFloat = WeatherWidgetView.cornerRadius {
        didSet {
            guard cornerRadius != oldValue else { return }
            lastMaskSize = .zero
            updateContinuousMask()
        }
    }

    private var lastMaskSize: NSSize = .zero

    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        updateContinuousMask()
    }

    private func updateContinuousMask() {
        let size = bounds.size
        guard size.width > 0, size.height > 0, size != lastMaskSize else { return }
        lastMaskSize = size
        maskImage = Self.continuousMaskImage(size: size, cornerRadius: cornerRadius)
    }

    static func continuousMaskImage(size: NSSize, cornerRadius: CGFloat) -> NSImage {
        let clampedRadius = min(cornerRadius, min(size.width, size.height) * 0.5)
        let cgPath = RoundedRectangle(cornerRadius: clampedRadius, style: .continuous)
            .path(in: CGRect(origin: .zero, size: size))
            .cgPath
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(cgPath)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Native macOS Tahoe Weather-inspired desktop widget supporting Small (`164×164`),
/// Medium (`344×164`), and Large (`344×344`) sizes, true Liquid Glass (`NSGlassEffectView`
/// on desktop / `.glassEffect` in standalone preview), zero artificial borders/strokes,
/// and LTR/RTL animated dust location redaction.
struct WeatherWidgetView: View {
    nonisolated static let widgetSize = DesktopWidgetSize.small.cardSize
    nonisolated static let cornerRadius: CGFloat = DesktopWidgetSize.small.cornerRadius
    nonisolated static let locationRowHeight: CGFloat = 18.5
    nonisolated static let smallDustBoxWidth: CGFloat = 124
    nonisolated static let wideDustBoxWidth: CGFloat = 158

    let data: WeatherWidgetData
    let anonymizeLocation: Bool
    let dustCadence: DustAnimationCadence
    var size: DesktopWidgetSize = .small
    var appearance: ResolvedWidgetAppearance = ResolvedWidgetAppearance.resolve(
        configuration: DesktopWidgetConfiguration(),
        system: .defaultDark
    )
    var dustDensity: DesktopWidgetDustDensity = .medium
    var temperatureUnit: DesktopWidgetTemperatureUnit = .system
    var timeFormat: TimeFormatPreference = .system
    var isRefreshing: Bool = false
    var reduceMotion: Bool = false
    /// When `true`, the outer panel already hosts this view inside a native `NSGlassEffectView`,
    /// avoiding double-glass nesting and letting Liquid Glass edge lensing shine through cleanly.
    var hostedInNativeGlass: Bool = false

    private var cardSize: CGSize { size.cardSize }
    private var widgetShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
    }

    private var weatherPalette: WeatherWidgetTheme {
        WeatherWidgetTheme.theme(for: data.kind, isDaylight: data.isDaylight)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            surfaceBackground

            Group {
                switch size {
                case .small:
                    smallLayout
                case .medium:
                    mediumLayout
                case .large:
                    largeLayout
                }
            }
            .saturation(appearance.isDimmed ? 0.08 : 1.0)

            if !appearance.reduceTransparency {
                liquidGlassBevel
            }

            if isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 12)
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .clipShape(widgetShape)
        .contentShape(widgetShape)
        .environment(\.colorScheme, appearance.prefersDarkAppearance ? .dark : .light)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(data.accessibilitySummary(anonymized: anonymizeLocation, unit: temperatureUnit))
    }

    // MARK: - Native Liquid Glass Surface (Zero Artificial Strokes/Outlines)

    private func weatherSkyGradient(opacity: Double) -> some View {
        LinearGradient(
            stops: [
                .init(color: weatherPalette.topTint.opacity(opacity), location: 0.0),
                .init(color: weatherPalette.midTint.opacity(opacity), location: 0.50),
                .init(color: weatherPalette.bottomTint.opacity(min(1.0, opacity + 0.04)), location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private var surfaceBackground: some View {
        switch appearance.surfaceMode {
        case .weather:
            if appearance.reduceTransparency {
                weatherSkyGradient(opacity: 1.0)
            } else if hostedInNativeGlass {
                // Rich atmospheric sky gradient matching Apple's native Weather widget interior
                // while NSGlassEffectView(.regular) provides native Liquid Glass optics & bezel.
                weatherSkyGradient(opacity: 0.62 + 0.32 * appearance.tintIntensity)
                    .saturation(appearance.isDimmed ? 0.06 : 1.0)
            } else if #available(macOS 26.0, *) {
                weatherSkyGradient(opacity: 0.68 + 0.28 * appearance.tintIntensity)
                    .saturation(appearance.isDimmed ? 0.06 : 1.0)
                    .glassEffect(.regular, in: widgetShape)
            } else {
                WeatherWidgetVisualEffectView(
                    material: .hudWindow,
                    cornerRadius: size.cornerRadius,
                    prefersDark: true
                )
                weatherSkyGradient(opacity: 0.64 + 0.30 * appearance.tintIntensity)
                    .saturation(appearance.isDimmed ? 0.06 : 1.0)
            }

        case .dark:
            if appearance.reduceTransparency {
                LinearGradient(
                    colors: [weatherPalette.darkTopTint, weatherPalette.darkBottomTint],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else if hostedInNativeGlass {
                LinearGradient(
                    colors: [
                        weatherPalette.darkTopTint.opacity(0.62 + 0.26 * appearance.tintIntensity),
                        weatherPalette.darkBottomTint.opacity(0.68 + 0.24 * appearance.tintIntensity)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .saturation(appearance.isDimmed ? 0.05 : 1.0)
            } else if #available(macOS 26.0, *) {
                LinearGradient(
                    colors: [
                        weatherPalette.darkTopTint.opacity(0.68 + 0.24 * appearance.tintIntensity),
                        weatherPalette.darkBottomTint.opacity(0.74 + 0.22 * appearance.tintIntensity)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .glassEffect(.regular, in: widgetShape)
            } else {
                WeatherWidgetVisualEffectView(
                    material: .hudWindow,
                    cornerRadius: size.cornerRadius,
                    prefersDark: true
                )
                LinearGradient(
                    colors: [
                        weatherPalette.darkTopTint.opacity(0.68 + 0.24 * appearance.tintIntensity),
                        weatherPalette.darkBottomTint.opacity(0.74 + 0.22 * appearance.tintIntensity)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

        case let .clear(isDark):
            if appearance.reduceTransparency {
                Color(white: isDark ? 0.16 : 0.90)
            } else if hostedInNativeGlass {
                clearInteriorGlaze(isDark: isDark)
            } else if #available(macOS 26.0, *) {
                ZStack {
                    Color.clear
                        .glassEffect(.clear, in: widgetShape)
                    clearInteriorGlaze(isDark: isDark)
                }
            } else {
                ZStack {
                    WeatherWidgetVisualEffectView(
                        material: isDark ? .hudWindow : .underWindowBackground,
                        cornerRadius: size.cornerRadius,
                        prefersDark: isDark
                    )
                    clearInteriorGlaze(isDark: isDark)
                }
            }

        case let .tinted(isDark, tint):
            let tintColor = tint.swiftUIColor
            let deepObsidianTop = Color(
                red: tint.red * 0.032,
                green: tint.green * 0.036,
                blue: tint.blue * 0.058
            )
            let deepObsidianBottom = Color(
                red: tint.red * 0.016,
                green: tint.green * 0.022,
                blue: tint.blue * 0.044
            )
            if hostedInNativeGlass {
                if isDark {
                    // Deep obsidian-black tinted glass matching macOS Tahoe Dark Tinted widgets
                    // (e.g. Apple Calendar's RGB(0, 4, 16) core with subtle tint undertone).
                    LinearGradient(
                        colors: [
                            deepObsidianTop.opacity(0.82 + 0.12 * appearance.tintIntensity),
                            deepObsidianBottom.opacity(0.88 + 0.09 * appearance.tintIntensity)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .saturation(appearance.isDimmed ? 0.12 : 1.0)
                } else {
                    LinearGradient(
                        colors: [
                            tintColor.opacity(0.12 + 0.16 * appearance.tintIntensity),
                            tintColor.opacity(0.20 + 0.22 * appearance.tintIntensity)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .saturation(appearance.isDimmed ? 0.12 : 1.0)
                }
            } else if appearance.reduceTransparency {
                if isDark {
                    LinearGradient(
                        colors: [deepObsidianTop, deepObsidianBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    LinearGradient(
                        colors: [tintColor.opacity(0.30), tintColor.opacity(0.20)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .background(Color(white: 0.92))
                }
            } else if #available(macOS 26.0, *) {
                if isDark {
                    ZStack {
                        Color.clear
                            .glassEffect(.clear, in: widgetShape)
                        LinearGradient(
                            colors: [
                                deepObsidianTop.opacity(0.82 + 0.12 * appearance.tintIntensity),
                                deepObsidianBottom.opacity(0.88 + 0.09 * appearance.tintIntensity)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                } else {
                    Color.clear
                        .glassEffect(
                            .regular.tint(tintColor.opacity(0.44)),
                            in: widgetShape
                        )
                }
            } else {
                WeatherWidgetVisualEffectView(
                    material: isDark ? .hudWindow : .underWindowBackground,
                    cornerRadius: size.cornerRadius,
                    prefersDark: isDark
                )
                if isDark {
                    LinearGradient(
                        colors: [
                            deepObsidianTop.opacity(0.80 + 0.14 * appearance.tintIntensity),
                            deepObsidianBottom.opacity(0.86 + 0.10 * appearance.tintIntensity)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    tintColor.opacity(0.36 + 0.26 * appearance.tintIntensity)
                }
            }
        }
    }

    @ViewBuilder
    private func clearInteriorGlaze(isDark: Bool) -> some View {
        if isDark {
            if let optics = appearance.clearBackdropOptics, optics.interiorGlazeOpacity > 0.005 {
                // Dark Clear stays deeply smoked even when inactive so the bright desktop
                // behind it never bleeds through and washes out the card.
                optics.interiorGlaze.swiftUIColor
                    .opacity(optics.interiorGlazeOpacity)
                    .saturation(appearance.isDimmed ? 0.78 : 1.0)
            } else {
                Color(red: 0.05, green: 0.06, blue: 0.09)
                    .opacity(0.80)
            }
        } else if let optics = appearance.clearBackdropOptics, optics.interiorGlazeOpacity > 0.005 {
            optics.interiorGlaze.swiftUIColor
                .opacity(optics.interiorGlazeOpacity * (appearance.isDimmed ? 0.50 : 1.0))
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var liquidGlassBevel: some View {
        let dimFactor = appearance.isDimmed ? 0.65 : 1.0
        let contrastBoost = appearance.increaseContrast ? 1.18 : 1.0
        switch appearance.surfaceMode {
        case let .clear(isDark):
            if let optics = appearance.clearBackdropOptics {
                let rim = optics.rimColor
                LiquidGlassBevelOverlay(
                    cornerRadius: size.cornerRadius,
                    cardSize: cardSize,
                    topTint: rim,
                    bottomTint: rim,
                    crestStrength: min(0.85, (isDark ? 0.52 : 0.62) * dimFactor * contrastBoost),
                    bloomStrength: min(0.55, (isDark ? 0.26 : 0.30) * dimFactor * contrastBoost)
                )
            } else {
                let fallbackRim = isDark
                    ? WidgetRGBColor(red: 0.74, green: 0.78, blue: 0.84)
                    : WidgetRGBColor(red: 1, green: 1, blue: 1)
                LiquidGlassBevelOverlay(
                    cornerRadius: size.cornerRadius,
                    cardSize: cardSize,
                    topTint: fallbackRim,
                    bottomTint: fallbackRim,
                    crestStrength: min(0.78, (isDark ? 0.44 : 0.54) * dimFactor * contrastBoost),
                    bloomStrength: min(0.42, (isDark ? 0.22 : 0.24) * dimFactor * contrastBoost)
                )
            }
        case let .tinted(isDark, tint):
            if isDark {
                let darkRim = WidgetRGBColor(
                    red: min(1.0, 0.24 + tint.red * 0.42),
                    green: min(1.0, 0.26 + tint.green * 0.42),
                    blue: min(1.0, 0.30 + tint.blue * 0.44)
                )
                LiquidGlassBevelOverlay(
                    cornerRadius: size.cornerRadius,
                    cardSize: cardSize,
                    topTint: darkRim,
                    bottomTint: darkRim,
                    crestStrength: min(0.72, 0.44 * dimFactor * contrastBoost),
                    bloomStrength: min(0.34, 0.18 * dimFactor * contrastBoost)
                )
            } else {
                let rim = LiquidGlassOptics.chromaticRimTint(from: tint)
                LiquidGlassBevelOverlay(
                    cornerRadius: size.cornerRadius,
                    cardSize: cardSize,
                    topTint: rim,
                    bottomTint: rim,
                    crestStrength: min(0.82, 0.58 * dimFactor * contrastBoost),
                    bloomStrength: min(0.48, 0.28 * dimFactor * contrastBoost)
                )
            }
        case .weather:
            let topRim = LiquidGlassOptics.chromaticRimTint(from: weatherPalette.topRGB)
            let bottomRim = LiquidGlassOptics.chromaticRimTint(from: weatherPalette.bottomRGB)
            LiquidGlassBevelOverlay(
                cornerRadius: size.cornerRadius,
                cardSize: cardSize,
                topTint: topRim,
                bottomTint: bottomRim,
                crestStrength: min(0.78, 0.48 * dimFactor * contrastBoost),
                bloomStrength: min(0.42, 0.28 * dimFactor * contrastBoost)
            )
        case .dark:
            let topRim = LiquidGlassOptics.chromaticRimTint(from: weatherPalette.darkTopRGB)
            let bottomRim = LiquidGlassOptics.chromaticRimTint(from: weatherPalette.darkBottomRGB)
            LiquidGlassBevelOverlay(
                cornerRadius: size.cornerRadius,
                cardSize: cardSize,
                topTint: topRim,
                bottomTint: bottomRim,
                crestStrength: min(0.72, 0.40 * dimFactor * contrastBoost),
                bloomStrength: min(0.36, 0.22 * dimFactor * contrastBoost)
            )
        }
    }

    // MARK: - Small Layout (164 × 164 — 1:1 Pixel-Calibrated to Apple macOS Tahoe Weather Widget)

    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            locationRow(width: Self.smallDustBoxWidth)
                .frame(height: Self.locationRowHeight, alignment: .leading)

            Text(data.formattedTemperature(unit: temperatureUnit))
                .font(.system(size: 45, weight: .light, design: .default))
                .foregroundStyle(appearance.primaryForeground)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .padding(.top, -5.5)
                .padding(.bottom, -10)

            Spacer(minLength: 2)

            VStack(alignment: .leading, spacing: 0) {
                weatherSymbol(data.symbolName, size: 14.5)
                    .frame(height: 19, alignment: .leading)
                    .padding(.bottom, 4.5)

                Text(data.conditionDescription)
                    .font(.system(size: 13, weight: .medium))
                    .lineSpacing(0)
                    .foregroundStyle(appearance.primaryForeground)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .truncationMode(.tail)

                Text(data.formattedHighLow(unit: temperatureUnit))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(appearance.primaryForeground)
                    .lineLimit(1)
                    .padding(.top, 1.0)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 15.5)
    }

    // MARK: - Medium Layout (344 × 164 — Apple Weather Header + 6-Hour Strip)

    private var mediumLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            wideHeader
            Spacer(minLength: 4)
            hourlyForecastRow
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 15)
    }

    // MARK: - Large Layout (344 × 344 — Apple Weather Header + 6-Hour Strip + 5-Day Forecast)

    private var largeLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            wideHeader
                .padding(.bottom, 10)

            hairlineDivider
                .padding(.bottom, 10)

            hourlyForecastRow
                .padding(.bottom, 10)

            hairlineDivider
                .padding(.bottom, 8)

            dailyForecastList

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 14)
    }

    private var wideHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                locationRow(width: Self.wideDustBoxWidth)
                    .frame(height: Self.locationRowHeight, alignment: .leading)

                Text(data.formattedTemperature(unit: temperatureUnit))
                    .font(.system(size: 42, weight: .light, design: .default))
                    .foregroundStyle(appearance.primaryForeground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.top, -5)
                    .padding(.bottom, -9)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 0) {
                weatherSymbol(data.symbolName, size: 15)
                    .frame(height: 19, alignment: .trailing)
                    .padding(.bottom, 3)

                Text(data.conditionDescription)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(appearance.primaryForeground)
                    .lineLimit(1)

                Text(data.formattedHighLow(unit: temperatureUnit))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(appearance.primaryForeground)
                    .lineLimit(1)
                    .padding(.top, 1)
            }
        }
    }

    private var hourlyForecastRow: some View {
        let hours = Array(data.upcomingHours.prefix(6))
        return HStack(spacing: 0) {
            if hours.isEmpty {
                Text("Hourly forecast unavailable")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(appearance.secondaryForeground)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(hours, id: \.date) { hour in
                    let precipText = Self.formattedPrecipChance(hour.precipitationChance, kind: hour.kind)
                    VStack(spacing: 3) {
                        Text(WeatherFormatting.widgetHour(hour.date, zone: data.timeZone, format: timeFormat))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(appearance.secondaryForeground)
                            .lineLimit(1)

                        VStack(spacing: 1) {
                            weatherSymbol(hour.symbolName ?? hour.kind.symbol, size: 14.5)
                                .frame(height: 16)

                            if let precipText {
                                Text(precipText)
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(precipAccentColor)
                                    .lineLimit(1)
                            }
                        }
                        .frame(height: 27, alignment: .center)

                        Text(WeatherFormatting.narrowTemperature(hour.temperatureCelsius, unit: temperatureUnit))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(appearance.primaryForeground)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var dailyForecastList: some View {
        let days = Array(data.dailyForecast.prefix(5))
        let allLows = days.map(\.lowCelsius) + [data.lowCelsius, data.temperatureCelsius]
        let allHighs = days.map(\.highCelsius) + [data.highCelsius, data.temperatureCelsius]
        let weekMin = allLows.min() ?? data.lowCelsius
        let weekMax = max(weekMin + 1, allHighs.max() ?? data.highCelsius)

        return VStack(spacing: 0) {
            ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                let isToday = index == 0
                let precipText = Self.formattedPrecipChance(day.precipitationChance, kind: day.kind, threshold: 0.30)

                HStack(spacing: 8) {
                    Text(WeatherFormatting.widgetWeekday(day.date, zone: data.timeZone, isToday: isToday))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(appearance.primaryForeground)
                        .lineLimit(1)
                        .frame(width: 44, alignment: .leading)

                    VStack(spacing: 0.5) {
                        weatherSymbol(day.symbolName ?? day.kind.symbol, size: 14)
                            .frame(height: 15)
                        if let precipText {
                            Text(precipText)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(precipAccentColor)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: 28, alignment: .center)

                    Text(WeatherFormatting.narrowTemperature(day.lowCelsius, unit: temperatureUnit))
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(appearance.secondaryForeground)
                        .lineLimit(1)
                        .frame(width: 28, alignment: .trailing)

                    WeatherTemperatureRangeBar(
                        dayLowCelsius: day.lowCelsius,
                        dayHighCelsius: day.highCelsius,
                        weekMinCelsius: weekMin,
                        weekMaxCelsius: weekMax,
                        currentCelsius: isToday ? data.temperatureCelsius : nil,
                        usesFullColorThermalScale: appearance.usesMulticolorSymbols,
                        monochromeTint: appearance.primaryForeground,
                        prefersDarkAppearance: appearance.prefersDarkAppearance
                    )

                    Text(WeatherFormatting.narrowTemperature(day.highCelsius, unit: temperatureUnit))
                        .font(.system(size: 13.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(appearance.primaryForeground)
                        .lineLimit(1)
                        .frame(width: 28, alignment: .trailing)
                }
                .frame(height: 31)

                if index < days.count - 1 {
                    hairlineDivider
                        .opacity(0.65)
                }
            }
        }
    }

    private var precipAccentColor: Color {
        if appearance.usesMulticolorSymbols {
            return Color(red: 0.39, green: 0.82, blue: 1.0)
        }
        return appearance.primaryForeground.opacity(0.84)
    }

    private static func formattedPrecipChance(
        _ chance: Double,
        kind: WeatherKind,
        threshold: Double = 0.25
    ) -> String? {
        guard chance >= threshold else { return nil }
        switch kind {
        case .rain, .snow, .sleet, .thunderstorm:
            let rounded = max(10, min(100, Int((chance * 10).rounded()) * 10))
            return "\(rounded)%"
        default:
            return nil
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(appearance.primaryForeground.opacity(0.20))
            .frame(height: 0.5)
    }

    // MARK: - Shared Typography & Symbols

    @ViewBuilder
    private func weatherSymbol(_ name: String, size: CGFloat) -> some View {
        if appearance.usesMulticolorSymbols {
            Image(systemName: name)
                .symbolRenderingMode(.multicolor)
                .foregroundStyle(appearance.primaryForeground)
                .font(.system(size: size, weight: .medium))
                .accessibilityHidden(true)
        } else {
            Image(systemName: name)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(appearance.symbolTintColor)
                .font(.system(size: size, weight: .medium))
                .accessibilityHidden(true)
        }
    }

    /// True anonymization: when anonymized, the actual location string is NEVER inserted
    /// into the view tree. Switching off reassembles letters in reading order (LTR/RTL);
    /// switching back on reverses the animation and disintegrates letters back into dust.
    private func locationRow(width: CGFloat) -> some View {
        LocationReassemblyRow(
            locationName: data.locationName,
            isAnonymized: anonymizeLocation,
            dustWidth: width,
            rowHeight: Self.locationRowHeight,
            cadence: dustCadence,
            particleCount: dustDensity.particleCount,
            particleTint: appearance.dustParticleTint,
            textColor: appearance.titleForeground,
            reduceMotion: reduceMotion
        )
    }
}

/// Apple Weather's horizontal multi-day temperature range bar: shows each day's low-to-high
/// span positioned within the 5-day global temperature bounds, shaded along Apple's Celsius
/// meteorological thermal scale, with a live current-temperature white dot on Today's bar.
struct WeatherTemperatureRangeBar: View {
    let dayLowCelsius: Double
    let dayHighCelsius: Double
    let weekMinCelsius: Double
    let weekMaxCelsius: Double
    let currentCelsius: Double?
    let usesFullColorThermalScale: Bool
    let monochromeTint: Color
    let prefersDarkAppearance: Bool

    private static let barHeight: CGFloat = 4.5

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let span = max(1.0, weekMaxCelsius - weekMinCelsius)
            let startFrac = min(1.0, max(0.0, (dayLowCelsius - weekMinCelsius) / span))
            let endFrac = min(1.0, max(startFrac, (dayHighCelsius - weekMinCelsius) / span))

            let fillX = width * startFrac
            let fillW = max(Self.barHeight, width * (endFrac - startFrac))
            let clampedFillX = min(fillX, max(0, width - fillW))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(prefersDarkAppearance ? Color.black.opacity(0.24) : monochromeTint.opacity(0.16))
                    .frame(height: Self.barHeight)

                Capsule()
                    .fill(barFillStyle)
                    .frame(width: fillW, height: Self.barHeight)
                    .offset(x: clampedFillX)

                if let currentCelsius {
                    let dotFrac = min(1.0, max(0.0, (currentCelsius - weekMinCelsius) / span))
                    let dotSize: CGFloat = 5.0
                    let dotX = min(max(0, width * dotFrac - dotSize * 0.5), max(0, width - dotSize))
                    Circle()
                        .fill(usesFullColorThermalScale ? Color.white : monochromeTint)
                        .frame(width: dotSize, height: dotSize)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.black.opacity(0.32), lineWidth: 0.75)
                        )
                        .offset(x: dotX)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 10)
    }

    private var barFillStyle: LinearGradient {
        if !usesFullColorThermalScale {
            return LinearGradient(
                colors: [monochromeTint.opacity(0.55), monochromeTint.opacity(0.90)],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        let lowColor = Self.thermalColor(forCelsius: dayLowCelsius)
        let midColor = Self.thermalColor(forCelsius: (dayLowCelsius + dayHighCelsius) * 0.5)
        let highColor = Self.thermalColor(forCelsius: dayHighCelsius)
        return LinearGradient(
            colors: [lowColor, midColor, highColor],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    /// Apple Weather's absolute Celsius temperature color curve (freezing deep blue ->
    /// chilly cyan -> mild mint-green -> warm yellow -> hot orange -> extreme red).
    static func thermalColor(forCelsius celsius: Double) -> Color {
        let stops: [(temp: Double, r: Double, g: Double, b: Double)] = [
            (-10, 0.14, 0.42, 0.92),
            (0,   0.22, 0.62, 0.98),
            (10,  0.32, 0.82, 0.95),
            (16,  0.42, 0.84, 0.56),
            (22,  0.96, 0.85, 0.28),
            (28,  1.00, 0.58, 0.18),
            (36,  0.96, 0.26, 0.22)
        ]
        if celsius <= stops[0].temp {
            return Color(red: stops[0].r, green: stops[0].g, blue: stops[0].b)
        }
        for idx in 0..<(stops.count - 1) {
            let a = stops[idx]
            let b = stops[idx + 1]
            if celsius <= b.temp {
                let t = (celsius - a.temp) / (b.temp - a.temp)
                return Color(
                    red: a.r + (b.r - a.r) * t,
                    green: a.g + (b.g - a.g) * t,
                    blue: a.b + (b.b - a.b) * t
                )
            }
        }
        let last = stops[stops.count - 1]
        return Color(red: last.r, green: last.g, blue: last.b)
    }
}

/// Bounded cache of pre-rendered `LiquidGlassBevelOverlay` raster images so the 3-pass
/// blurred refractive bevel renders once per (size, theme, tint) instead of re-running
/// live CoreImage/Metal blur filters on every composite.
@MainActor
private enum LiquidGlassBevelCache {
    struct Key: Hashable {
        let width: Int
        let height: Int
        let cornerRadius: Int
        let topR: UInt8
        let topG: UInt8
        let topB: UInt8
        let botR: UInt8
        let botG: UInt8
        let botB: UInt8
        let crest: UInt8
        let bloom: UInt8
        let scaleTenths: Int
    }

    private static var entries: [Key: NSImage] = [:]
    private static var order: [Key] = []
    private static let maxEntries = 8

    static func image(
        cornerRadius: CGFloat,
        cardSize: CGSize,
        topTint: WidgetRGBColor,
        bottomTint: WidgetRGBColor,
        crestStrength: Double,
        bloomStrength: Double,
        scale: CGFloat
    ) -> NSImage? {
        let t = topTint.sanitized
        let b = bottomTint.sanitized
        let resolvedScale = max(1.0, min(3.0, scale))
        let key = Key(
            width: Int(cardSize.width.rounded()),
            height: Int(cardSize.height.rounded()),
            cornerRadius: Int(cornerRadius.rounded()),
            topR: UInt8((t.red * 255).rounded()),
            topG: UInt8((t.green * 255).rounded()),
            topB: UInt8((t.blue * 255).rounded()),
            botR: UInt8((b.red * 255).rounded()),
            botG: UInt8((b.green * 255).rounded()),
            botB: UInt8((b.blue * 255).rounded()),
            crest: UInt8((min(1, max(0, crestStrength)) * 200).rounded()),
            bloom: UInt8((min(1, max(0, bloomStrength)) * 200).rounded()),
            scaleTenths: Int((resolvedScale * 10).rounded())
        )
        if let cached = entries[key] {
            return cached
        }

        let content = LiquidGlassBevelVector(
            cornerRadius: cornerRadius,
            cardSize: cardSize,
            topTint: t.swiftUIColor,
            bottomTint: b.swiftUIColor,
            crestStrength: crestStrength,
            bloomStrength: bloomStrength
        )
        .frame(width: cardSize.width, height: cardSize.height)

        let renderer = ImageRenderer(content: content)
        renderer.scale = resolvedScale
        guard let cgImage = renderer.cgImage else { return nil }
        let image = NSImage(cgImage: cgImage, size: cardSize)

        if entries.count >= maxEntries, let evicted = order.first {
            order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        entries[key] = image
        order.append(key)
        return image
    }
}

private struct LiquidGlassBevelVector: View {
    let cornerRadius: CGFloat
    let cardSize: CGSize
    let topTint: Color
    let bottomTint: Color
    let crestStrength: Double
    let bloomStrength: Double

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private func edgeMask(power: Double) -> LinearGradient {
        let stops = LiquidGlassBevelOverlay.edgeMaskStopOpacities(
            cornerRadius: cornerRadius,
            cardHeight: cardSize.height,
            power: power
        ).map { Gradient.Stop(color: .white.opacity($0.opacity), location: $0.location) }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    private var tintGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: topTint, location: 0.0),
                .init(color: topTint, location: 0.42),
                .init(color: bottomTint, location: 0.58),
                .init(color: bottomTint, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        ZStack {
            // 1. Soft internal caustic refraction tail (dy = 1.0..4.0 pt)
            shape
                .inset(by: 1.0)
                .stroke(tintGradient.opacity(bloomStrength), lineWidth: 2.8)
                .blur(radius: 1.7)
                .mask(edgeMask(power: 2.6))

            // 2. Crisp prismatic specular catchlight (dy = 0.5..1.5 pt)
            shape
                .inset(by: 0.48)
                .stroke(tintGradient.opacity(crestStrength), lineWidth: 1.15)
                .blur(radius: 0.42)
                .mask(edgeMask(power: 2.75))

            // 3. Razor crown glint right along the flat top/bottom arc (dy = 0.5 pt)
            shape
                .inset(by: 0.42)
                .stroke(Color.white.opacity(crestStrength * 0.36), lineWidth: 0.60)
                .blur(radius: 0.18)
                .mask(edgeMask(power: 3.6))
        }
        .clipShape(shape)
    }
}

/// Apple macOS Tahoe Liquid Glass top & bottom refractive prism bevel.
/// Pre-rendered once into a bounded static raster cache (`LiquidGlassBevelCache`) so
/// steady-state widget compositing incurs zero live blur/mask passes.
struct LiquidGlassBevelOverlay: View {
    let cornerRadius: CGFloat
    let cardSize: CGSize
    let topTint: WidgetRGBColor
    let bottomTint: WidgetRGBColor
    let crestStrength: Double
    let bloomStrength: Double

    @Environment(\.displayScale) private var displayScale

    /// Computes normalized vertical mask stops in `[0, 1]` from exact corner radius points.
    static func edgeMaskStopOpacities(
        cornerRadius: CGFloat,
        cardHeight: CGFloat,
        power: Double
    ) -> [(location: CGFloat, opacity: Double)] {
        let h = max(1, cardHeight)
        let r = min(cornerRadius, h * 0.45)
        let fractions: [CGFloat] = [0.0, 0.12, 0.26, 0.44, 0.64, 0.84, 0.96]
        var result: [(location: CGFloat, opacity: Double)] = []
        result.reserveCapacity(fractions.count * 2)
        for f in fractions {
            let loc = (f * r) / h
            let ny = max(0.0, 1.0 - Double(f))
            let alpha = f >= 0.95 ? 0.0 : pow(ny, power)
            result.append((loc, alpha))
        }
        for f in fractions.reversed() {
            let loc = 1.0 - (f * r) / h
            let ny = max(0.0, 1.0 - Double(f))
            let alpha = f >= 0.95 ? 0.0 : pow(ny, power)
            result.append((loc, alpha))
        }
        return result
    }

    var body: some View {
        if let cached = LiquidGlassBevelCache.image(
            cornerRadius: cornerRadius,
            cardSize: cardSize,
            topTint: topTint,
            bottomTint: bottomTint,
            crestStrength: crestStrength,
            bloomStrength: bloomStrength,
            scale: displayScale
        ) {
            Image(nsImage: cached)
                .resizable()
                .frame(width: cardSize.width, height: cardSize.height)
                .allowsHitTesting(false)
        } else {
            LiquidGlassBevelVector(
                cornerRadius: cornerRadius,
                cardSize: cardSize,
                topTint: topTint.swiftUIColor,
                bottomTint: bottomTint.swiftUIColor,
                crestStrength: crestStrength,
                bloomStrength: bloomStrength
            )
            .allowsHitTesting(false)
        }
    }
}

/// Live-bound root SwiftUI view hosted inside `WeatherWidgetPanel`.
struct WeatherWidgetRootView: View {
    let state: WeatherWidgetState
    let hostedInNativeGlass: Bool

    var body: some View {
        let appearance = state.resolvedAppearance
        WeatherWidgetView(
            data: state.data,
            anonymizeLocation: state.effectiveAnonymizeLocation,
            dustCadence: state.dustCadence,
            size: state.configuration.size,
            appearance: appearance,
            dustDensity: state.configuration.dustDensity,
            temperatureUnit: state.configuration.temperatureUnit,
            timeFormat: state.timeFormat,
            isRefreshing: state.isRefreshing,
            reduceMotion: state.isReduceMotion,
            hostedInNativeGlass: hostedInNativeGlass
        )
        .animation(.easeInOut(duration: 0.22), value: appearance.isDimmed)
    }
}
