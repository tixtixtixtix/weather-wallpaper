import Darwin
import Foundation
import WeatherCore

enum WallpaperSource: String, Codable {
    case live, preview
}

enum NotchHazeLayout: String, Codable, CaseIterable, Identifiable {
    case compact, expanded
    var id: Self { self }
    var title: String { self == .compact ? "Compact" : "Expanded" }
}

enum TimeFormatPreference: String, Codable, CaseIterable, Identifiable {
    case system, twelveHour, twentyFourHour
    var id: Self { self }
    var title: String {
        switch self {
        case .system: "System"
        case .twelveHour: "AM/PM"
        case .twentyFourHour: "24-Hour"
        }
    }
}

enum MenuBarStylePreference: String, Codable, CaseIterable, Identifiable {
    case capsule, popover
    var id: Self { self }
    var title: String {
        switch self {
        case .capsule: "Capsule"
        case .popover: "Popover"
        }
    }
}

struct NotchHazeConfiguration: Codable, Equatable {
    var enabled = true
    var layout = NotchHazeLayout.expanded
    var intensity: Float = 0.75

    var sanitized: Self {
        var value = self
        value.intensity = intensity.isFinite ? min(1,max(0,intensity)) : 0.75
        return value
    }
}

/// Screen-relative manual layout, shared across displays.
struct WidgetRainArea: Codable, Equatable {
    static let maximumCount = 24
    var enabled = false
    var x: Float = 0.05
    var y: Float = 0.12
    var width: Float = 0.22
    var height: Float = 0.22
    var cornerRadius: Float = 24 // Logical screen points, not render pixels.

    var sanitized: WidgetRainArea {
        func clamp(_ value: Float,_ low: Float,_ high: Float,_ fallback: Float) -> Float {
            value.isFinite ? min(high,max(low,value)) : fallback
        }
        var area = self
        area.width = clamp(width,0.02,1,0.22); area.height = clamp(height,0.02,1,0.22)
        area.x = clamp(x,0,1-area.width,0); area.y = clamp(y,0,1-area.height,0)
        area.cornerRadius = clamp(cornerRadius,0,100,24)
        return area
    }
}

struct Preferences: Codable {
    var city: City?
    var wallpaperEnabled = false
    var wallpaperSource = WallpaperSource.live
    var appliedKind = WeatherKind.partlyCloudy
    var appliedTime = PreviewTime.day
    var efficientRendering = false
    var animationsEnabled = true
    // Optional storage keeps preferences written by the first version decodable.
    var lightningEnabled: Bool?
    var bloomEnabled: Bool?
    var appliedMoonPhase: PreviewMoonPhase?
    var appliedCloudGenus: CloudGenus?
    var appliedCloudDevelopment: CloudDevelopment?
    // Optional cloud tuning keeps older preferences decodable. Nil means default.
    var cloudCoverageBias: Float?
    var cloudShade: Float?
    var highCloudBias: Float?
    // Preview-only meteor demo. Nil means off. Live weather is never altered by it.
    var previewMeteors: Bool?
    // Global meteor fall speed multiplier. Nil means 1x.
    var meteorSpeed: Float?
    var meteorsEnabled: Bool?
    var widgetRainArea: WidgetRainArea?
    var widgetRainAreas: [WidgetRainArea]?
    // Missing on older preferences; use the default moonlit desktop haze.
    var notchHaze: NotchHazeConfiguration?
    // Missing on older preferences; follow the system time format.
    var timeFormat: TimeFormatPreference?
    // Optional menu-bar and Dock behavior preferences; nil keeps defaults.
    var menuBarStyle: MenuBarStylePreference?
    var openOnHover: Bool?
    var hoverOpenDelay: Double?
    var showInDock: Bool?
    // Optional app icon preferences; nil defaults to dynamic icon enabled and Partly Cloudy static icon.
    var dynamicIconEnabled: Bool?
    var staticAppIcon: StaticAppIcon?
    // Optional software update preferences; nil keeps defaults. Never stores update URLs or trust overrides.
    // `automaticUpdateChecks` is retained only for one-time migration into Sparkle's own UserDefaults.
    var automaticUpdateChecks: Bool?
    var includePrereleaseUpdates: Bool?
    // Optional floating desktop weather widget preferences; nil keeps defaults.
    var desktopWidget: DesktopWidgetConfiguration?
    var desktopWidgetEnabled: Bool?
    var desktopWidgetAnonymizeLocation: Bool?
    var desktopWidgetFloatOnTop: Bool?

    var resolvedMenuBarStyle: MenuBarStylePreference { menuBarStyle ?? .capsule }
    var resolvedOpenOnHover: Bool { openOnHover ?? false }
    var resolvedHoverOpenDelay: Double { HoverOpenDelay.clamped(hoverOpenDelay ?? HoverOpenDelay.defaultDelay) }
    var resolvedShowInDock: Bool { showInDock ?? false }
    var resolvedDynamicIconEnabled: Bool { dynamicIconEnabled ?? true }
    var resolvedStaticAppIcon: StaticAppIcon { staticAppIcon ?? .partlyCloudy }
    var resolvedIncludePrereleaseUpdates: Bool { includePrereleaseUpdates ?? false }
    var resolvedDesktopWidget: DesktopWidgetConfiguration {
        if let desktopWidget {
            return desktopWidget.sanitized
        }
        var config = DesktopWidgetConfiguration()
        if let desktopWidgetEnabled { config.enabled = desktopWidgetEnabled }
        if let desktopWidgetAnonymizeLocation { config.anonymizeLocation = desktopWidgetAnonymizeLocation }
        if let desktopWidgetFloatOnTop { config.floatOnTop = desktopWidgetFloatOnTop }
        return config.sanitized
    }
    var resolvedDesktopWidgetEnabled: Bool { resolvedDesktopWidget.enabled }
    var resolvedDesktopWidgetAnonymizeLocation: Bool { resolvedDesktopWidget.anonymizeLocation }
    var resolvedDesktopWidgetFloatOnTop: Bool { resolvedDesktopWidget.floatOnTop }
    var isPreviewWallpaperApplied: Bool { wallpaperEnabled && wallpaperSource == .preview }
    /// Dynamic app icons are overridden off while a manual preview scene is applied as wallpaper.
    var effectiveDynamicIconEnabled: Bool { !isPreviewWallpaperApplied && resolvedDynamicIconEnabled }

    mutating func applyPreviewWallpaper(
        kind: WeatherKind,
        time: PreviewTime,
        moonPhase: PreviewMoonPhase,
        cloudGenus: CloudGenus?,
        cloudDevelopment: CloudDevelopment?
    ) {
        wallpaperSource = .preview
        appliedKind = kind
        appliedTime = time
        appliedMoonPhase = moonPhase
        appliedCloudGenus = cloudGenus
        appliedCloudDevelopment = cloudDevelopment
        wallpaperEnabled = true
        // Applying a manual preview scene overrides and turns off dynamic icons.
        dynamicIconEnabled = false
    }

    mutating func resumeWallpaperState() {
        wallpaperEnabled = true
        if wallpaperSource == .preview {
            dynamicIconEnabled = false
        }
    }

    // Read the original single-area preference without rewriting user settings.
    var resolvedWidgetRainAreas: [WidgetRainArea] {
        Array((widgetRainAreas ?? widgetRainArea.map { [$0] } ?? []).prefix(WidgetRainArea.maximumCount))
            .map(\.sanitized)
    }
}

enum Persistence {
    private static let preferencesKey = "WeatherWallpaper.preferences.v1"
    static let maxCachedSnapshotBytes = 256 * 1024

    static func loadPreferences() -> Preferences {
        guard let data = UserDefaults.standard.data(forKey: preferencesKey),
              let preferences = try? JSONDecoder().decode(Preferences.self, from: data) else { return Preferences() }
        return preferences
    }

    static func save(_ preferences: Preferences) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        UserDefaults.standard.set(data, forKey: preferencesKey)
    }

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.weatherwallpaper.mac", isDirectory: true)
            .appendingPathComponent("weather-v1.json")
    }

    static func loadSnapshot(for city: City?) -> WeatherSnapshot? {
        guard let url = cacheURL else { return nil }
        return loadSnapshot(for: city, from: url)
    }

    static func loadSnapshot(for city: City?, from url: URL) -> WeatherSnapshot? {
        guard let city else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= Int64(maxCachedSnapshotBytes) else {
            return nil
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: maxCachedSnapshotBytes + 1),
              data.count <= maxCachedSnapshotBytes,
              let snapshot = try? JSONDecoder().decode(WeatherSnapshot.self, from: data),
              snapshot.cityID == city.id else {
            return nil
        }
        return snapshot
    }

    static func save(_ snapshot: WeatherSnapshot) throws {
        guard let url = cacheURL else { return }
        try save(snapshot, to: url)
    }

    static func save(_ snapshot: WeatherSnapshot, to url: URL) throws {
        let dirURL = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        var dirStat = stat()
        guard lstat(dirURL.path, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw CocoaError(.fileWriteNoPermission)
        }
        _ = chmod(dirURL.path, 0o700)

        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= maxCachedSnapshotBytes else {
            throw CocoaError(.fileWriteOutOfSpace)
        }

        let tempURL = dirURL.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
        }

        var succeeded = false
        defer {
            close(fd)
            if !succeeded {
                _ = unlink(tempURL.path)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let n = write(fd, base.advanced(by: written), rawBuffer.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if n == 0 {
                    throw POSIXError(.EIO)
                }
                written += n
            }
        }
        _ = fchmod(fd, 0o600)
        _ = fsync(fd)

        guard rename(tempURL.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        succeeded = true
    }
}
