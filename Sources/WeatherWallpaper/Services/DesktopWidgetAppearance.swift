import AppKit
import Foundation
import ImageIO
import SwiftUI
import WeatherCore

// MARK: - Widget Customization Models

/// Standard macOS Sonoma+ desktop widget card sizes in logical screen points.
enum DesktopWidgetSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: Self { self }

    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }

    /// Exact Apple macOS desktop widget logical card dimensions (inside 180/360 pt grid cells).
    var cardSize: CGSize {
        switch self {
        case .small: CGSize(width: 164, height: 164)
        case .medium: CGSize(width: 344, height: 164)
        case .large: CGSize(width: 344, height: 344)
        }
    }

    /// Continuous squircle radius matching Apple's macOS Tahoe desktop widgets.
    var cornerRadius: CGFloat { 28 }

    var dimensionLabel: String {
        "\(Int(cardSize.width)) × \(Int(cardSize.height))"
    }
}

enum DesktopWidgetThemePreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case matchSystem
    case weather
    case dark
    case clear
    case darkClear
    case tinted

    var id: Self { self }

    var title: String {
        switch self {
        case .matchSystem: "Match macOS"
        case .weather: "Default"
        case .dark: "Dark"
        case .clear: "Clear"
        case .darkClear: "Dark Clear"
        case .tinted: "Tinted"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if raw == "darkTinted" {
            self = .darkClear
        } else if let value = Self(rawValue: raw) {
            self = value
        } else {
            self = .matchSystem
        }
    }
}

enum DesktopWidgetClearTone: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case light
    case dark

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

enum DesktopWidgetDimmingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case never
    case always

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .never: "Never"
        case .always: "Always"
        }
    }
}

enum DesktopWidgetIconStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic
    case multicolor
    case monochrome

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "Auto"
        case .multicolor: "Multicolor"
        case .monochrome: "Monochrome"
        }
    }
}

enum DesktopWidgetTemperatureUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case celsius
    case fahrenheit

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "System"
        case .celsius: "°C"
        case .fahrenheit: "°F"
        }
    }
}

enum DesktopWidgetDoubleClickAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case openApp
    case refresh
    case toggleLocation
    case none

    var id: Self { self }

    var title: String {
        switch self {
        case .openApp: "Open Weather Wallpaper"
        case .refresh: "Refresh Weather"
        case .toggleLocation: "Toggle Location"
        case .none: "Do Nothing"
        }
    }
}

enum DesktopWidgetDustDensity: String, Codable, CaseIterable, Identifiable, Sendable {
    case low
    case medium
    case high

    var id: Self { self }

    var title: String {
        switch self {
        case .low: "Subtle"
        case .medium: "Balanced"
        case .high: "Dense"
        }
    }

    var particleCount: Int {
        switch self {
        case .low: 155
        case .medium: 210
        case .high: 250
        }
    }
}

enum DesktopWidgetDustSpeed: String, Codable, CaseIterable, Identifiable, Sendable {
    case calm
    case normal

    var id: Self { self }

    var title: String {
        switch self {
        case .calm: "Calm"
        case .normal: "Normal"
        }
    }

    var speedMultiplier: Double {
        switch self {
        case .calm: 0.62
        case .normal: 1.0
        }
    }
}

/// Codable sRGB color value for custom or macOS-matched widget tinting.
struct WidgetRGBColor: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    static let defaultAccent = WidgetRGBColor(red: 0.24, green: 0.56, blue: 0.98)

    var sanitized: WidgetRGBColor {
        func clamp(_ value: Double, fallback: Double) -> Double {
            value.isFinite ? min(1, max(0, value)) : fallback
        }
        return WidgetRGBColor(
            red: clamp(red, fallback: Self.defaultAccent.red),
            green: clamp(green, fallback: Self.defaultAccent.green),
            blue: clamp(blue, fallback: Self.defaultAccent.blue)
        )
    }

    var swiftUIColor: Color {
        let s = sanitized
        return Color(red: s.red, green: s.green, blue: s.blue)
    }

    var nsColor: NSColor {
        let s = sanitized
        return NSColor(srgbRed: s.red, green: s.green, blue: s.blue, alpha: 1)
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init?(nsColor: NSColor) {
        guard let rgb = nsColor.usingColorSpace(.sRGB) else { return nil }
        self.red = Double(rgb.redComponent)
        self.green = Double(rgb.greenComponent)
        self.blue = Double(rgb.blueComponent)
    }
}

/// Complete, backward-compatible configuration for the floating desktop weather widget.
struct DesktopWidgetConfiguration: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var size: DesktopWidgetSize = .small
    var theme: DesktopWidgetThemePreference = .matchSystem
    var clearTone: DesktopWidgetClearTone = .automatic
    var useSystemTintColor: Bool = true
    var customTintColor: WidgetRGBColor = .defaultAccent
    var dimmingMode: DesktopWidgetDimmingMode = .never
    var iconStyle: DesktopWidgetIconStyle = .automatic
    var tintIntensity: Double = 0.85
    var floatOnTop: Bool = false
    var lockPosition: Bool = false
    var snapToGrid: Bool = true
    var includeInWidgetRain: Bool = false
    var anonymizeLocation: Bool = true
    var revealLocationOnHover: Bool = false
    var dustDensity: DesktopWidgetDustDensity = .medium
    /// Retained as optional for backward-compatible decoding of older preferences; dust always uses calm motion.
    var dustSpeed: DesktopWidgetDustSpeed? = nil
    var hideFromScreenCapture: Bool = false
    var temperatureUnit: DesktopWidgetTemperatureUnit = .system
    var doubleClickAction: DesktopWidgetDoubleClickAction = .openApp

    var sanitized: DesktopWidgetConfiguration {
        var copy = self
        copy.customTintColor = customTintColor.sanitized
        copy.tintIntensity = tintIntensity.isFinite ? min(1.0, max(0.25, tintIntensity)) : 0.85
        return copy
    }
}

// MARK: - Live macOS System Appearance & Widget Style Detection

enum SystemDetectedWidgetStyle: Equatable, Sendable {
    case standard(isDark: Bool)
    case dark
    case clear(isDark: Bool)
    case tinted(isDark: Bool)

    var summaryTitle: String {
        switch self {
        case let .standard(isDark): isDark ? "Default (Dark)" : "Default (Light)"
        case .dark: "Dark"
        case let .clear(isDark): isDark ? "Clear (Dark)" : "Clear (Light)"
        case let .tinted(isDark): isDark ? "Tinted (Dark)" : "Tinted (Light)"
        }
    }
}

struct SystemWidgetAppearanceSnapshot: Equatable, Sendable {
    let isSystemDark: Bool
    let detectedStyle: SystemDetectedWidgetStyle
    let systemTintColor: WidgetRGBColor
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let isDesktopFrontmost: Bool

    static let defaultLight = SystemWidgetAppearanceSnapshot(
        isSystemDark: false,
        detectedStyle: .standard(isDark: false),
        systemTintColor: .defaultAccent,
        reduceTransparency: false,
        increaseContrast: false,
        isDesktopFrontmost: true
    )

    static let defaultDark = SystemWidgetAppearanceSnapshot(
        isSystemDark: true,
        detectedStyle: .dark,
        systemTintColor: .defaultAccent,
        reduceTransparency: false,
        increaseContrast: false,
        isDesktopFrontmost: true
    )

    @MainActor
    static func current() -> SystemWidgetAppearanceSnapshot {
        let interfaceStyle = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String
        let iconTheme = CFPreferencesCopyAppValue("AppleIconAppearanceTheme" as CFString, kCFPreferencesAnyApplication) as? String
        let tintName = CFPreferencesCopyAppValue("AppleIconAppearanceTintColor" as CFString, kCFPreferencesAnyApplication) as? String
        let customTint = CFPreferencesCopyAppValue("AppleIconAppearanceCustomTintColor" as CFString, kCFPreferencesAnyApplication) as? String

        let accentRGB = WidgetRGBColor(nsColor: NSColor.controlAccentColor) ?? .defaultAccent
        let workspace = NSWorkspace.shared
        let frontBundleID = workspace.frontmostApplication?.bundleIdentifier
        let desktopFrontmost = frontBundleID == nil
            || frontBundleID == "com.apple.finder"
            || frontBundleID == "com.apple.notificationcenterui"
            || frontBundleID == Bundle.main.bundleIdentifier

        return parse(
            interfaceStyle: interfaceStyle,
            iconAppearanceTheme: iconTheme,
            iconTintName: tintName,
            customTintString: customTint,
            accentColor: accentRGB,
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            isDesktopFrontmost: desktopFrontmost
        )
    }

    /// Pure parser for macOS `NSGlobalDomain` icon & widget style preferences so appearance
    /// resolution is fully deterministic and unit-testable.
    static func parse(
        interfaceStyle: String?,
        iconAppearanceTheme: String?,
        iconTintName: String?,
        customTintString: String?,
        accentColor: WidgetRGBColor,
        reduceTransparency: Bool,
        increaseContrast: Bool,
        isDesktopFrontmost: Bool
    ) -> SystemWidgetAppearanceSnapshot {
        let isDark = interfaceStyle?.caseInsensitiveCompare("Dark") == .orderedSame
        let normalizedTheme = iconAppearanceTheme?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let style: SystemDetectedWidgetStyle
        switch normalizedTheme {
        case "ClearLight":
            style = .clear(isDark: false)
        case "ClearDark":
            style = .clear(isDark: true)
        case "ClearAutomatic", "Clear":
            style = .clear(isDark: isDark)
        case "TintedLight":
            style = .tinted(isDark: false)
        case "TintedDark":
            style = .tinted(isDark: true)
        case "TintedAutomatic", "Tinted":
            style = .tinted(isDark: isDark)
        case "RegularDark", "Dark":
            style = .dark
        case "RegularLight", "Light":
            style = .standard(isDark: false)
        case "RegularAutomatic":
            style = .standard(isDark: isDark)
        default:
            style = .standard(isDark: isDark)
        }

        let resolvedTint = parseTintColor(
            tintName: iconTintName,
            customTintString: customTintString,
            fallback: accentColor
        )

        return SystemWidgetAppearanceSnapshot(
            isSystemDark: isDark,
            detectedStyle: style,
            systemTintColor: resolvedTint,
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast,
            isDesktopFrontmost: isDesktopFrontmost
        )
    }

    static func parseTintColor(
        tintName: String?,
        customTintString: String?,
        fallback: WidgetRGBColor
    ) -> WidgetRGBColor {
        let normalizedName = tintName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Prefer explicit named preset colors first so a stale `AppleIconAppearanceCustomTintColor`
        // left over from an earlier custom pick never overrides switching back to a preset (e.g. Blue).
        if let name = normalizedName, !name.isEmpty, name != "other" {
            switch name {
            case "blue": return WidgetRGBColor(red: 0.04, green: 0.44, blue: 0.94)
            case "purple": return WidgetRGBColor(red: 0.62, green: 0.34, blue: 0.92)
            case "pink": return WidgetRGBColor(red: 0.95, green: 0.30, blue: 0.58)
            case "red": return WidgetRGBColor(red: 0.92, green: 0.25, blue: 0.24)
            case "orange": return WidgetRGBColor(red: 0.96, green: 0.52, blue: 0.14)
            case "yellow": return WidgetRGBColor(red: 0.94, green: 0.74, blue: 0.12)
            case "green": return WidgetRGBColor(red: 0.20, green: 0.74, blue: 0.38)
            case "graphite", "gray", "grey": return WidgetRGBColor(red: 0.52, green: 0.55, blue: 0.60)
            case "automatic", "multicolor", "wallpaper":
                return fallback.sanitized
            default:
                break
            }
        }

        if let customTintString {
            let parts = customTintString
                .split(whereSeparator: { $0.isWhitespace })
                .compactMap { Double($0) }
            if parts.count >= 3, parts[0].isFinite, parts[1].isFinite, parts[2].isFinite {
                return WidgetRGBColor(red: parts[0], green: parts[1], blue: parts[2]).sanitized
            }
        }

        return fallback.sanitized
    }
}

/// Calibrated Apple macOS Tahoe Liquid Glass optical parameters derived from a live
/// backdrop sRGB sample (interior saturation boost, chromatic top/bottom prism rim,
/// and subtle backdrop-harmonized ink).
struct LiquidGlassOptics: Equatable, Sendable {
    let interiorGlaze: WidgetRGBColor
    let interiorGlazeOpacity: Double
    let rimColor: WidgetRGBColor
    let titleInk: WidgetRGBColor
    let primaryInk: WidgetRGBColor
    let dustTint: WidgetRGBColor

    /// Pure chromatic color-dodge rim highlight used for top/bottom Liquid Glass specular arcs.
    static func chromaticRimTint(from rgb: WidgetRGBColor) -> WidgetRGBColor {
        let s = rgb.sanitized
        let dodgeDivisor = 0.52
        return WidgetRGBColor(
            red: min(1.0, (s.red / dodgeDivisor) * 0.88 + 0.15),
            green: min(1.0, (s.green / dodgeDivisor) * 0.88 + 0.15),
            blue: min(1.0, (s.blue / dodgeDivisor) * 0.88 + 0.15)
        )
    }

    static func derive(from backdrop: WidgetRGBColor, isDark: Bool) -> LiquidGlassOptics {
        let bg = backdrop.sanitized
        let y = 0.2126 * bg.red + 0.7152 * bg.green + 0.0722 * bg.blue
        let maxC = max(bg.red, max(bg.green, bg.blue))
        let minC = min(bg.red, min(bg.green, bg.blue))
        let chroma = maxC - minC

        let glaze: WidgetRGBColor
        let glazeOpacity: Double
        let rim: WidgetRGBColor
        let titleInk: WidgetRGBColor
        let primaryInk: WidgetRGBColor
        let dustTint: WidgetRGBColor

        if isDark {
            // Calibrated to Apple macOS Tahoe Dark Clear (`ClearDark`) widgets:
            // deeply smoked, jewel-saturated glass tinted by the live wallpaper behind it
            // (e.g., day blue sky (35,100,162) -> deep midnight navy ~(5,37,77);
            // night sky (11,17,31) -> obsidian midnight ~(2,5,14)).
            let satBoost = 2.05
            let vividR = min(1.0, max(0.0, y + (bg.red - y) * satBoost))
            let vividG = min(1.0, max(0.0, y + (bg.green - y) * satBoost))
            let vividB = min(1.0, max(0.0, y + (bg.blue - y) * satBoost))
            let gamma = 1.24
            let scale = 0.39 / (1.0 + 0.78 * y)
            glaze = WidgetRGBColor(
                red: min(0.25, pow(vividR, gamma) * scale),
                green: min(0.25, pow(vividG, gamma) * scale),
                blue: min(0.25, pow(vividB, gamma) * scale)
            )
            glazeOpacity = 0.87

            // Top/bottom prismatic edge refraction: luminous sky-tinted on bright skies
            // and cool silver-tinted on very dark night skies.
            let rimR = min(1.0, max(0.0, y + (bg.red - y) * 1.35))
            let rimG = min(1.0, max(0.0, y + (bg.green - y) * 1.35))
            let rimB = min(1.0, max(0.0, y + (bg.blue - y) * 1.35))
            let darkLift = 0.50 * max(0.0, 1.0 - maxC * 1.45)
            rim = WidgetRGBColor(
                red: min(1.0, rimR * 1.55 + darkLift + 0.14),
                green: min(1.0, rimG * 1.55 + darkLift + 0.14),
                blue: min(1.0, rimB * 1.55 + darkLift + 0.14)
            )

            titleInk = WidgetRGBColor(
                red: min(1.0, 0.72 + rim.red * 0.22),
                green: min(1.0, 0.72 + rim.green * 0.22),
                blue: min(1.0, 0.72 + rim.blue * 0.22)
            )
            primaryInk = WidgetRGBColor(
                red: min(1.0, 0.68 + rim.red * 0.24),
                green: min(1.0, 0.68 + rim.green * 0.24),
                blue: min(1.0, 0.68 + rim.blue * 0.24)
            )
            dustTint = WidgetRGBColor(
                red: min(1.0, 0.70 + rim.red * 0.24),
                green: min(1.0, 0.70 + rim.green * 0.24),
                blue: min(1.0, 0.70 + rim.blue * 0.24)
            )
        } else {
            // Calibrated to Apple macOS Tahoe Light Clear (`ClearLight`) widgets:
            // luminous jewel-saturated transparent glass with backdrop-adaptive foreground ink.
            let satBoost = 1.78
            let brightBlend = min(1.0, max(0.0, (y - 0.55) / 0.35))
            let lumScale = 0.90 + 0.10 * brightBlend
            glaze = WidgetRGBColor(
                red: min(1.0, max(0.0, (y + (bg.red - y) * satBoost) * lumScale)),
                green: min(1.0, max(0.0, (y + (bg.green - y) * satBoost) * lumScale)),
                blue: min(1.0, max(0.0, (y + (bg.blue - y) * satBoost) * lumScale))
            )
            glazeOpacity = min(0.72, max(0.0, chroma * 1.48))
            rim = chromaticRimTint(from: glaze)

            if y < 0.56 {
                titleInk = WidgetRGBColor(
                    red: min(1.0, 0.80 + rim.red * 0.20),
                    green: min(1.0, 0.80 + rim.green * 0.20),
                    blue: min(1.0, 0.80 + rim.blue * 0.20)
                )
                primaryInk = WidgetRGBColor(
                    red: min(1.0, 0.76 + rim.red * 0.24),
                    green: min(1.0, 0.76 + rim.green * 0.24),
                    blue: min(1.0, 0.76 + rim.blue * 0.24)
                )
                dustTint = WidgetRGBColor(
                    red: min(1.0, 0.78 + rim.red * 0.22),
                    green: min(1.0, 0.78 + rim.green * 0.22),
                    blue: min(1.0, 0.78 + rim.blue * 0.22)
                )
            } else {
                titleInk = WidgetRGBColor(
                    red: min(1.0, 0.05 + glaze.red * 0.16),
                    green: min(1.0, 0.06 + glaze.green * 0.16),
                    blue: min(1.0, 0.08 + glaze.blue * 0.16)
                )
                primaryInk = WidgetRGBColor(
                    red: min(1.0, 0.07 + glaze.red * 0.18),
                    green: min(1.0, 0.08 + glaze.green * 0.18),
                    blue: min(1.0, 0.10 + glaze.blue * 0.18)
                )
                dustTint = WidgetRGBColor(
                    red: min(1.0, 0.10 + glaze.red * 0.18),
                    green: min(1.0, 0.12 + glaze.green * 0.18),
                    blue: min(1.0, 0.16 + glaze.blue * 0.18)
                )
            }
        }

        return LiquidGlassOptics(
            interiorGlaze: glaze,
            interiorGlazeOpacity: glazeOpacity,
            rimColor: rim,
            titleInk: titleInk,
            primaryInk: primaryInk,
            dustTint: dustTint
        )
    }
}

/// Resolves the live backdrop sRGB color behind the desktop widget using strictly public
/// AppKit APIs and the app's own live `SceneState` (never Screen Recording or private APIs).
enum DesktopBackdropColorResolver {
    /// Evaluates the live sky sRGB color rendered by `Atmosphere.metal` at normalized vertical
    /// coordinate `normalizedY` (`0` = top of display, `1` = bottom of display).
    static func liveSkyColor(for scene: SceneState, normalizedY: Double) -> WidgetRGBColor {
        let uvY = min(1.0, max(0.0, normalizedY))
        let day = Double(min(1, max(0, scene.solar.daylight)))
        let twilight = Double(min(1, max(0, scene.solar.twilight)))
        let cloud = Double(min(1, max(0, scene.cloud)))
        let overcast = smoothstep(0.50, 1.0, cloud)

        var zenith = mix3((0.0012, 0.0028, 0.010), (0.008, 0.13, 0.46), day)
        var horizon = mix3((0.012, 0.021, 0.048), (0.25, 0.53, 0.83), day)

        zenith = mix3(zenith, mix3((0.008, 0.013, 0.025), (0.13, 0.20, 0.29), day), overcast)
        horizon = mix3(horizon, mix3((0.023, 0.032, 0.049), (0.39, 0.47, 0.55), day), overcast)

        zenith = mix3(zenith, (0.055, 0.041, 0.13), twilight * 0.80)
        horizon = mix3(horizon, (1.05, 0.29, 0.11), twilight * (1.0 - overcast * 0.65))

        let golden = min(1.0, max(0.0, day * (1.0 - day) * 4.0)) * (1.0 - twilight * 0.3)
        let goldenBoost = golden * (1.0 - overcast * 0.6) * day
        horizon = (
            horizon.0 + 0.30 * goldenBoost,
            horizon.1 + 0.10 * goldenBoost,
            horizon.2 + 0.015 * goldenBoost
        )

        let blue = (1.0 - day) * twilight
        zenith = mix3(zenith, (0.020, 0.050, 0.120), blue * 0.45 * (1.0 - overcast * 0.5))

        let horizonWeight = pow(uvY, 1.6)
        let wet = Double(min(1, max(0, scene.rain)))
        let storm = Double(min(1, max(0, scene.storm)))
        let shade = max(0.25, 1.0 - wet * 0.16 - storm * 0.24)

        var sky = mix3(zenith, horizon, horizonWeight)
        sky = (sky.0 * shade, sky.1 * shade, sky.2 * shade)

        let fog = Double(min(1, max(0, scene.fog)))
        if fog > 0.001 {
            let fogColor = mix3((0.035, 0.045, 0.065), (0.38, 0.45, 0.50), day)
            let fogBlend = min(1.0, fog * (0.35 + 0.58 * pow(uvY, 0.8)))
            sky = mix3(sky, fogColor, fogBlend)
        }

        // Photographic shoulder `1 - exp(-sky)` + linear-to-sRGB transfer matching Atmosphere.metal.
        let r = linearToSRGB(1.0 - exp(-max(0.0, sky.0)))
        let g = linearToSRGB(1.0 - exp(-max(0.0, sky.1)))
        let b = linearToSRGB(1.0 - exp(-max(0.0, sky.2)))
        return WidgetRGBColor(red: r, green: g, blue: b).sanitized
    }

    /// Computes normalized top-down `[0, 1]` UV rectangle for `cardFrame` inside `screenFrame`
    /// (converting from AppKit bottom-left coordinates to image top-left coordinates).
    static func normalizedTopLeftRect(cardFrame: CGRect, in screenFrame: CGRect) -> CGRect {
        guard screenFrame.width > 0, screenFrame.height > 0 else {
            return CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.2)
        }
        let u0 = min(1, max(0, (cardFrame.minX - screenFrame.minX) / screenFrame.width))
        let u1 = min(1, max(u0, (cardFrame.maxX - screenFrame.minX) / screenFrame.width))
        let v0 = min(1, max(0, (screenFrame.maxY - cardFrame.maxY) / screenFrame.height))
        let v1 = min(1, max(v0, (screenFrame.maxY - cardFrame.minY) / screenFrame.height))
        return CGRect(x: u0, y: v0, width: max(0.01, u1 - u0), height: max(0.01, v1 - v0))
    }

    /// Samples a static user desktop picture or solid fill color via public `NSWorkspace` APIs.
    /// Returns `nil` for macOS default/aerial placeholders where the true wallpaper cannot be
    /// determined reliably through public APIs, ensuring we never apply a mismatched hue.
    @MainActor
    static func sampleSystemDesktopColor(
        cardFrame: CGRect,
        screen: NSScreen
    ) async -> WidgetRGBColor? {
        let workspace = NSWorkspace.shared
        let options = workspace.desktopImageOptions(for: screen) ?? [:]
        let imageURL = workspace.desktopImageURL(for: screen)
        let fillColor = (options[.fillColor] as? NSColor).flatMap { WidgetRGBColor(nsColor: $0) }
        let normalizedRect = normalizedTopLeftRect(cardFrame: cardFrame, in: screen.frame)

        guard let imageURL else {
            return fillColor
        }

        let name = imageURL.lastPathComponent.lowercased()
        if name == "transparent.tiff" {
            return fillColor
        }
        let resolvedPath = imageURL.resolvingSymlinksInPath().path.lowercased()
        if resolvedPath.hasSuffix("defaultdesktop.heic") || resolvedPath.hasSuffix("defaultaerial.heic") {
            return nil
        }

        return await Task.detached(priority: .utility) {
            Self.averageColor(ofImageAt: imageURL, normalizedTopLeftRect: normalizedRect) ?? fillColor
        }.value
    }

    private static func averageColor(
        ofImageAt url: URL,
        normalizedTopLeftRect rect: CGRect
    ) -> WidgetRGBColor? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &pixels,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let x0 = min(width - 1, max(0, Int(floor(rect.minX * CGFloat(width)))))
        let x1 = min(width, max(x0 + 1, Int(ceil(rect.maxX * CGFloat(width)))))
        let y0 = min(height - 1, max(0, Int(floor(rect.minY * CGFloat(height)))))
        let y1 = min(height, max(y0 + 1, Int(ceil(rect.maxY * CGFloat(height)))))

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var count = 0.0

        for y in y0..<y1 {
            let rowStart = y * bytesPerRow
            for x in x0..<x1 {
                let offset = rowStart + x * 4
                let a = Double(pixels[offset + 3]) / 255.0
                guard a > 0.05 else { continue }
                sumR += min(1.0, (Double(pixels[offset]) / 255.0) / a)
                sumG += min(1.0, (Double(pixels[offset + 1]) / 255.0) / a)
                sumB += min(1.0, (Double(pixels[offset + 2]) / 255.0) / a)
                count += 1.0
            }
        }

        guard count > 0 else { return nil }
        return WidgetRGBColor(red: sumR / count, green: sumG / count, blue: sumB / count).sanitized
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }

    private static func mix3(
        _ a: (Double, Double, Double),
        _ b: (Double, Double, Double),
        _ t: Double
    ) -> (Double, Double, Double) {
        (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
    }

    private static func linearToSRGB(_ linear: Double) -> Double {
        let clamped = min(1.0, max(0.0, linear))
        if clamped <= 0.0031308 {
            return clamped * 12.92
        }
        return 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
    }
}

/// Resolved visual appearance fed into `WeatherWidgetView` and `WeatherWidgetPanel`.
struct ResolvedWidgetAppearance: Equatable, Sendable {
    enum SurfaceMode: Equatable, Sendable {
        case weather
        case dark
        case clear(isDark: Bool)
        case tinted(isDark: Bool, color: WidgetRGBColor)
    }

    let surfaceMode: SurfaceMode
    let isDimmed: Bool
    let usesNativeLiquidGlass: Bool
    let glassIsClearStyle: Bool
    let prefersDarkAppearance: Bool
    let usesMulticolorSymbols: Bool
    let tintIntensity: Double
    let reduceTransparency: Bool
    let increaseContrast: Bool
    let activeTintColor: WidgetRGBColor?
    let clearBackdropOptics: LiquidGlassOptics?

    /// City title foreground — matches Apple's Tahoe Clear (slightly brighter header,
    /// softly harmonized with the live wallpaper), Tinted (pastel/deep tint ink), and Weather/Dark (crisp white).
    var titleForeground: Color {
        switch surfaceMode {
        case let .clear(isDark):
            if let optics = clearBackdropOptics, !reduceTransparency {
                return optics.titleInk.swiftUIColor.opacity(isDimmed ? (isDark ? 0.84 : 0.80) : (isDark ? 0.94 : 0.88))
            }
            if isDark {
                return Color.white.opacity(isDimmed ? 0.80 : 0.90)
            }
            return Color.black.opacity(isDimmed ? 0.72 : 0.86)
        case let .tinted(isDark, tint):
            if isDark {
                return Color(
                    red: min(1, tint.red * 0.30 + 0.70),
                    green: min(1, tint.green * 0.30 + 0.70),
                    blue: min(1, tint.blue * 0.30 + 0.70)
                ).opacity(isDimmed ? 0.72 : 0.84)
            }
            return Color(
                red: min(1, tint.red * 0.28 + 0.06),
                green: min(1, tint.green * 0.28 + 0.06),
                blue: min(1, tint.blue * 0.28 + 0.06)
            ).opacity(isDimmed ? 0.78 : 0.94)
        case .weather, .dark:
            return Color.white.opacity(isDimmed ? 0.84 : 1.0)
        }
    }

    var primaryForeground: Color {
        switch surfaceMode {
        case let .clear(isDark):
            if let optics = clearBackdropOptics, !reduceTransparency {
                return optics.primaryInk.swiftUIColor.opacity(isDimmed ? (isDark ? 0.80 : 0.76) : (isDark ? 0.90 : 0.82))
            }
            if isDark {
                return Color.white.opacity(isDimmed ? 0.74 : 0.84)
            }
            return Color.black.opacity(isDimmed ? 0.66 : 0.80)
        case let .tinted(isDark, tint):
            if isDark {
                return Color(
                    red: min(1, tint.red * 0.30 + 0.70),
                    green: min(1, tint.green * 0.30 + 0.70),
                    blue: min(1, tint.blue * 0.30 + 0.70)
                ).opacity(isDimmed ? 0.68 : 0.80)
            }
            return Color(
                red: min(1, tint.red * 0.30 + 0.08),
                green: min(1, tint.green * 0.30 + 0.08),
                blue: min(1, tint.blue * 0.30 + 0.08)
            ).opacity(isDimmed ? 0.74 : 0.92)
        case .weather, .dark:
            return Color.white.opacity(isDimmed ? 0.84 : 1.0)
        }
    }

    var secondaryForeground: Color {
        switch surfaceMode {
        case let .clear(isDark):
            if let optics = clearBackdropOptics, !reduceTransparency {
                return optics.primaryInk.swiftUIColor.opacity(isDimmed ? 0.58 : (isDark ? 0.70 : 0.62))
            }
            if isDark {
                return Color.white.opacity(isDimmed ? 0.56 : 0.68)
            }
            return Color.black.opacity(isDimmed ? 0.48 : 0.60)
        case let .tinted(isDark, tint):
            if isDark {
                return Color(
                    red: min(1, tint.red * 0.32 + 0.68),
                    green: min(1, tint.green * 0.32 + 0.68),
                    blue: min(1, tint.blue * 0.32 + 0.68)
                ).opacity(isDimmed ? 0.48 : 0.60)
            }
            return Color(
                red: min(1, tint.red * 0.34 + 0.14),
                green: min(1, tint.green * 0.34 + 0.14),
                blue: min(1, tint.blue * 0.34 + 0.14)
            ).opacity(isDimmed ? 0.58 : 0.70)
        case .weather, .dark:
            return Color.white.opacity(isDimmed ? 0.62 : 0.72)
        }
    }

    var dustParticleTint: WidgetRGBColor {
        switch surfaceMode {
        case let .clear(isDark):
            if let optics = clearBackdropOptics, !reduceTransparency {
                return optics.dustTint
            }
            if !isDark {
                return WidgetRGBColor(red: 0.14, green: 0.16, blue: 0.20)
            }
            return WidgetRGBColor(red: 0.92, green: 0.94, blue: 0.97)
        case let .tinted(isDark, tint):
            if isDark {
                return WidgetRGBColor(
                    red: min(1, tint.red * 0.32 + 0.68),
                    green: min(1, tint.green * 0.32 + 0.68),
                    blue: min(1, tint.blue * 0.32 + 0.68)
                )
            } else {
                return WidgetRGBColor(
                    red: min(1, tint.red * 0.38 + 0.10),
                    green: min(1, tint.green * 0.38 + 0.10),
                    blue: min(1, tint.blue * 0.38 + 0.10)
                )
            }
        case .weather, .dark:
            return WidgetRGBColor(red: 0.96, green: 0.98, blue: 1.0)
        }
    }

    var symbolTintColor: Color {
        primaryForeground
    }

    /// Native macOS Tahoe widgets rely on crisp typography without fuzzy dark drop shadows.
    var textShadowOpacity: Double { 0.0 }

    var specularTopOpacity: Double {
        let base: Double
        switch surfaceMode {
        case .clear(isDark: false): base = 0.62
        case .clear(isDark: true): base = 0.44
        case .tinted(isDark: false, _): base = 0.56
        case .tinted(isDark: true, _): base = 0.40
        case .dark: base = 0.34
        case .weather: base = 0.46
        }
        return increaseContrast ? min(0.88, base + 0.24) : base
    }

    static func resolve(
        configuration: DesktopWidgetConfiguration,
        system: SystemWidgetAppearanceSnapshot,
        isHovered: Bool = false,
        backdropColor: WidgetRGBColor? = nil
    ) -> ResolvedWidgetAppearance {
        let config = configuration.sanitized
        let chosenTint = config.useSystemTintColor ? system.systemTintColor : config.customTintColor

        let surface: SurfaceMode
        switch config.theme {
        case .matchSystem:
            switch system.detectedStyle {
            case .standard:
                surface = .weather
            case .dark:
                surface = .dark
            case let .clear(systemClearDark):
                let isDark = resolveClearDark(clearTone: config.clearTone, fallbackDark: systemClearDark)
                surface = .clear(isDark: isDark)
            case let .tinted(systemTintDark):
                let isDark = resolveClearDark(clearTone: config.clearTone, fallbackDark: systemTintDark)
                surface = .tinted(isDark: isDark, color: chosenTint)
            }
        case .weather:
            surface = .weather
        case .dark:
            surface = .dark
        case .clear:
            surface = .clear(isDark: false)
        case .darkClear:
            surface = .clear(isDark: true)
        case .tinted:
            let isDark = resolveClearDark(clearTone: config.clearTone, fallbackDark: system.isSystemDark)
            surface = .tinted(isDark: isDark, color: chosenTint)
        }

        let isDimmed: Bool
        switch config.dimmingMode {
        case .never:
            isDimmed = false
        case .always:
            isDimmed = !isHovered
        case .automatic:
            isDimmed = !system.isDesktopFrontmost && !isHovered
        }

        let usesNativeGlass: Bool
        let glassIsClear: Bool
        let prefersDark: Bool
        let activeTint: WidgetRGBColor?

        switch surface {
        case .weather:
            usesNativeGlass = !system.reduceTransparency
            glassIsClear = false
            prefersDark = true
            activeTint = nil
        case .dark:
            usesNativeGlass = !system.reduceTransparency
            glassIsClear = false
            prefersDark = true
            activeTint = nil
        case let .clear(isDark):
            usesNativeGlass = !system.reduceTransparency
            glassIsClear = true
            prefersDark = isDark
            activeTint = nil
        case let .tinted(isDark, color):
            usesNativeGlass = !system.reduceTransparency
            // Dark Tinted uses `.clear` glass beneath a deep obsidian velvet tint so inactive
            // `.regular` glass never lifts the dark obsidian interior into light charcoal gray;
            // Light Tinted keeps `.regular` frosted glass for luminous chromatic depth.
            glassIsClear = isDark
            prefersDark = isDark
            activeTint = color
        }

        let multicolor: Bool
        switch config.iconStyle {
        case .multicolor:
            multicolor = !isDimmed
        case .monochrome:
            multicolor = false
        case .automatic:
            switch surface {
            case .weather, .dark:
                multicolor = !isDimmed
            case .clear, .tinted:
                multicolor = false
            }
        }

        let clearOptics: LiquidGlassOptics?
        if case let .clear(isDark) = surface, !system.reduceTransparency, let backdropColor {
            clearOptics = LiquidGlassOptics.derive(from: backdropColor, isDark: isDark)
        } else {
            clearOptics = nil
        }

        return ResolvedWidgetAppearance(
            surfaceMode: surface,
            isDimmed: isDimmed,
            usesNativeLiquidGlass: usesNativeGlass,
            glassIsClearStyle: glassIsClear,
            prefersDarkAppearance: prefersDark,
            usesMulticolorSymbols: multicolor,
            tintIntensity: config.tintIntensity,
            reduceTransparency: system.reduceTransparency,
            increaseContrast: system.increaseContrast,
            activeTintColor: activeTint,
            clearBackdropOptics: clearOptics
        )
    }

    private static func resolveClearDark(clearTone: DesktopWidgetClearTone, fallbackDark: Bool) -> Bool {
        switch clearTone {
        case .automatic: fallbackDark
        case .light: false
        case .dark: true
        }
    }
}

/// Observes live macOS appearance, accent/widget tint, accessibility, and frontmost-app
/// notifications so the desktop widget adapts immediately to System Settings changes.
@MainActor
final class SystemWidgetAppearanceMonitor {
    private let onChange: @MainActor (SystemWidgetAppearanceSnapshot) -> Void
    private var distributedTokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var appActivationToken: NSObjectProtocol?
    private var observesFrontmostApp = false
    private var started = false

    init(onChange: @escaping @MainActor (SystemWidgetAppearanceSnapshot) -> Void) {
        self.onChange = onChange
    }

    /// Only subscribe to `NSWorkspace.didActivateApplicationNotification` when Automatic
    /// desktop dimming is enabled so ordinary Cmd+Tab switching incurs zero work otherwise.
    func setObservesFrontmostApplication(_ observe: Bool) {
        guard observesFrontmostApp != observe else { return }
        observesFrontmostApp = observe
        guard started else { return }
        syncFrontmostApplicationObserver()
        emitCurrent()
    }

    func start() {
        guard !started else { return }
        started = true

        let distributed = DistributedNotificationCenter.default()
        let distributedNames: [Notification.Name] = [
            Notification.Name("AppleInterfaceThemeChangedNotification"),
            Notification.Name("AppleColorPreferencesChangedNotification"),
            Notification.Name("AppleAquaColorVariantChanged"),
            Notification.Name("AppleIconAppearanceThemeChangedNotification")
        ]
        for name in distributedNames {
            let token = distributed.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.emitCurrent() }
            }
            distributedTokens.append(token)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        let accessToken = workspace.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.emitCurrent() }
        }
        workspaceTokens.append(accessToken)
        syncFrontmostApplicationObserver()

        emitCurrent()
    }

    private func syncFrontmostApplicationObserver() {
        let workspace = NSWorkspace.shared.notificationCenter
        if observesFrontmostApp {
            guard appActivationToken == nil else { return }
            appActivationToken = workspace.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.emitCurrent() }
            }
        } else if let token = appActivationToken {
            workspace.removeObserver(token)
            appActivationToken = nil
        }
    }

    func stop() {
        guard started else { return }
        started = false
        let distributed = DistributedNotificationCenter.default()
        for token in distributedTokens {
            distributed.removeObserver(token)
        }
        distributedTokens.removeAll()

        let workspace = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            workspace.removeObserver(token)
        }
        workspaceTokens.removeAll()
        if let token = appActivationToken {
            workspace.removeObserver(token)
            appActivationToken = nil
        }
    }

    func refreshNow() {
        emitCurrent()
    }

    private func emitCurrent() {
        onChange(SystemWidgetAppearanceSnapshot.current())
    }

    deinit {
        let distributed = DistributedNotificationCenter.default()
        for token in distributedTokens {
            distributed.removeObserver(token)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            workspace.removeObserver(token)
        }
        if let token = appActivationToken {
            workspace.removeObserver(token)
        }
    }
}
