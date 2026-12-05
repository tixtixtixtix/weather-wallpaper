import Foundation
import WeatherCore

/// Discrete time-of-day buckets used to choose a static dynamic-icon variant without live animation.
enum IconTimeOfDay: String, Codable, CaseIterable, Identifiable, Sendable {
    case day
    case twilight
    case night

    var id: Self { self }

    var title: String {
        switch self {
        case .day: "Day"
        case .twilight: "Twilight"
        case .night: "Night"
        }
    }

    /// Maps continuous solar elevation metrics (`daylight`, `twilight`) into three crisp buckets:
    /// - `night`: sun well below the horizon (`daylight <= 0.02` and `twilight < 0.55`)
    /// - `twilight`: sunrise/sunset & golden/blue hour (`twilight >= 0.55`)
    /// - `day`: daylight above twilight
    static func from(solar: SolarState) -> IconTimeOfDay {
        if solar.daylight <= 0.02 && solar.twilight < 0.55 {
            return .night
        }
        if solar.twilight >= 0.55 {
            return .twilight
        }
        return .day
    }

    static func from(previewTime: PreviewTime) -> IconTimeOfDay {
        switch previewTime {
        case .day: .day
        case .dawn, .dusk: .twilight
        case .night: .night
        }
    }
}

/// Curated static app icons selectable when Dynamic icon is turned off.
enum StaticAppIcon: String, Codable, CaseIterable, Identifiable, Sendable {
    case sunny
    case partlyCloudy
    case overcast
    case rain
    case storm
    case snow
    case windy
    case goldenHour
    case midnight
    case obsidian

    var id: Self { self }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if raw == "classic" {
            self = .partlyCloudy
            return
        }
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown StaticAppIcon: \(raw)")
        }
        self = value
    }

    var title: String {
        switch self {
        case .sunny: "Sunny"
        case .partlyCloudy: "Partly Cloudy"
        case .overcast: "Overcast"
        case .rain: "Rain"
        case .storm: "Storm"
        case .snow: "Snow"
        case .windy: "Windy"
        case .goldenHour: "Golden Hour"
        case .midnight: "Midnight"
        case .obsidian: "Obsidian"
        }
    }

    var assetName: String {
        switch self {
        case .sunny: "AppIcon_clear_day"
        case .partlyCloudy: "AppIcon_partlyCloudy_day"
        case .overcast: "AppIcon_cloudy_day"
        case .rain: "AppIcon_rain_day"
        case .storm: "AppIcon_thunderstorm_night"
        case .snow: "AppIcon_snow_day"
        case .windy: "AppIcon_windy_day"
        case .goldenHour: "AppIcon_partlyCloudy_twilight"
        case .midnight: "AppIcon_clear_night"
        case .obsidian: "AppIcon_static_obsidian"
        }
    }
}

/// Identifies the exact static icon asset to display in the Dock, app switcher, and Settings.
enum AppIconKey: Hashable, Sendable {
    case `static`(StaticAppIcon)
    case dynamic(kind: WeatherKind, timeOfDay: IconTimeOfDay)

    var assetName: String {
        switch self {
        case let .static(icon):
            return icon.assetName
        case let .dynamic(kind, timeOfDay):
            let visualKind: WeatherKind = kind == .fog ? .cloudy : kind
            return "AppIcon_\(visualKind.rawValue)_\(timeOfDay.rawValue)"
        }
    }

    var statusTitle: String {
        switch self {
        case let .static(icon):
            icon.title
        case let .dynamic(kind, timeOfDay):
            "\(kind.title) · \(timeOfDay.title)"
        }
    }

    var isDynamicWeather: Bool {
        if case .dynamic = self { return true }
        return false
    }
}

/// Pure, deterministic resolver that picks a discrete icon key from current preferences and weather state.
enum AppIconResolver {
    static func resolve(
        preferences: Preferences,
        snapshot: WeatherSnapshot?,
        city: City?,
        now: Date,
        solarOverride: SolarState? = nil
    ) -> AppIconKey {
        guard preferences.effectiveDynamicIconEnabled else {
            return .static(preferences.resolvedStaticAppIcon)
        }
        guard let city else {
            return .static(.partlyCloudy)
        }
        let solar = solarOverride ?? SolarCalculator.state(at: now, latitude: city.latitude, longitude: city.longitude)
        let timeOfDay = IconTimeOfDay.from(solar: solar)
        let matchingSnapshot = snapshot?.cityID == city.id ? snapshot : nil
        let kind = matchingSnapshot?.kind ?? .partlyCloudy
        return .dynamic(kind: kind, timeOfDay: timeOfDay)
    }
}
