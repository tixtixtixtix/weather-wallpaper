import AppKit
import SwiftUI
import WeatherCore

/// A compact horizontal weather capsule for the menu bar; shares the app's cache and refresh schedule.
/// No animated sky, location polling, or additional weather requests while open.
struct WeatherMenuView: View {
    let model: AppModel
    var onOpenMainWindow: () -> Void = {}
    var onCheckForUpdates: () -> Void = {}
    var usesStandaloneSurface: Bool = false
    var snapshotOverride: WeatherSnapshot? = nil
    var upcomingHoursOverride: [HourlyOutlook]? = nil
    var pendingUpdateVersionOverride: String? = nil

    private let outerHeight: CGFloat = 78
    private let outerInset: CGFloat = 11

    private var activeSnapshot: WeatherSnapshot? { snapshotOverride ?? model.snapshot }
    private var activeUpcomingHours: [HourlyOutlook] { upcomingHoursOverride ?? model.upcomingHours }
    private var activePendingUpdateVersion: String? { pendingUpdateVersionOverride ?? model.pendingBackgroundUpdateVersion }

    var body: some View {
        pillContent
            .frame(height: outerHeight)
            .modifier(OuterPillSurfaceModifier(usesStandaloneSurface: usesStandaloneSurface))
            .fixedSize()
    }

    @ViewBuilder
    private var pillContent: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 12) {
                coreBody
            }
        } else {
            coreBody
        }
    }

    @ViewBuilder
    private var coreBody: some View {
        if let snapshot = activeSnapshot {
            populatedPill(snapshot)
        } else {
            emptyStatePill
        }
    }

    // MARK: - Populated Weather Pill

    private func populatedPill(_ snapshot: WeatherSnapshot) -> some View {
        let hours = Array(activeUpcomingHours.prefix(5))
        let pendingUpdateVersion = activePendingUpdateVersion
        return HStack(spacing: 0) {
            currentConditionsPill(snapshot)
                .padding(.leading, outerInset)
                .padding(.vertical, outerInset)

            if !hours.isEmpty {
                HStack(spacing: 18) {
                    ForEach(hours, id: \.date) { hour in
                        hourlyColumn(hour)
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, pendingUpdateVersion == nil ? 24 : 16)
            } else {
                unavailableHoursTrailing
                    .padding(.leading, 18)
                    .padding(.trailing, pendingUpdateVersion == nil ? 22 : 14)
            }

            if let pendingUpdateVersion {
                pendingUpdateButton(pendingUpdateVersion)
                    .padding(.trailing, 14)
            }
        }
    }

    private func currentConditionsPill(_ snapshot: WeatherSnapshot) -> some View {
        Button(action: onOpenMainWindow) {
            HStack(spacing: 8) {
                weatherIcon(snapshot.symbolName, size: 21, frameWidth: 26, frameHeight: 24)
                Text(WeatherFormatting.narrowTemperature(snapshot.temperatureCelsius))
                    .font(.system(size: 22, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize()
                if model.isStale {
                    Image(systemName: "clock")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxHeight: .infinity)
            .modifier(InnerGlassPillModifier())
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Open Settings")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(currentPillAccessibilityLabel(snapshot))
        .accessibilityHint("Opens Weather Wallpaper")
    }

    private func hourlyColumn(_ hour: HourlyOutlook) -> some View {
        let zone = model.city?.timeZone ?? .gmt
        let hourText = WeatherFormatting.hour(hour.date, zone: zone, format: model.timeFormat)
        let tempText = WeatherFormatting.narrowTemperature(hour.temperatureCelsius)
        return VStack(spacing: 5) {
            Text(hourText)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()

            HStack(spacing: 4) {
                weatherIcon(hour.symbolName ?? hour.kind.symbol, size: 14.5, frameWidth: 20, frameHeight: 18)
                Text(tempText)
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(minWidth: 52)
        .help(hourlyTooltip(hour, hourText: hourText))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hourlyAccessibilityLabel(hour, hourText: hourText))
    }

    private var unavailableHoursTrailing: some View {
        HStack(spacing: 10) {
            Text(model.weatherIssue?.title ?? "Forecast unavailable")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if model.city != nil {
                Button(action: model.refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 16, height: 16)
                }
                .modifier(CompactGlassCircleButtonModifier())
                .disabled(model.isFetching)
                .help(model.isFetching ? "Updating Weather…" : "Refresh Weather")
                .accessibilityLabel("Refresh Weather")
            }
        }
    }

    // MARK: - Empty / Loading / Error Pill

    private var emptyStatePill: some View {
        let pendingUpdateVersion = activePendingUpdateVersion
        let hasPrimaryTrailingAction = model.city == nil || !model.isFetching
        return HStack(spacing: 12) {
            Button(action: onOpenMainWindow) {
                HStack(spacing: 8) {
                    if model.city != nil && model.isFetching {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 22, height: 22)
                    } else {
                        weatherIcon(model.weatherIssue == .offline ? "wifi.slash" : "cloud.sun.fill",
                                    size: 20, frameWidth: 24, frameHeight: 22)
                    }
                    Text(emptyStateTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .frame(maxHeight: .infinity)
                .modifier(InnerGlassPillModifier())
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Open Settings")
            .padding(.leading, outerInset)
            .padding(.vertical, outerInset)
            .padding(.trailing, !hasPrimaryTrailingAction && pendingUpdateVersion == nil ? outerInset : 0)

            if model.city == nil {
                Button("Choose City…", action: onOpenMainWindow)
                    .font(.system(size: 12.5, weight: .semibold))
                    .modifier(CompactGlassCapsuleButtonModifier())
                    .padding(.trailing, pendingUpdateVersion == nil ? 16 : 0)
                    .help("Open Weather Wallpaper to choose a city")
            } else if !model.isFetching {
                Button("Retry", action: model.refresh)
                    .font(.system(size: 12.5, weight: .semibold))
                    .modifier(CompactGlassCapsuleButtonModifier())
                    .padding(.trailing, pendingUpdateVersion == nil ? 16 : 0)
                    .help("Retry fetching weather")
            }

            if let pendingUpdateVersion {
                pendingUpdateButton(pendingUpdateVersion)
                    .padding(.trailing, 16)
            }
        }
    }

    private func pendingUpdateButton(_ version: String) -> some View {
        Button(action: onCheckForUpdates) {
            Label("v\(version)", systemImage: "arrow.down.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .modifier(CompactGlassCapsuleButtonModifier())
        .disabled(model.updater.isUpdaterActive && !model.updater.canCheckForUpdates)
        .help("Install Weather Wallpaper v\(version)…")
        .accessibilityLabel("Install Update v\(version)")
    }

    private var emptyStateTitle: String {
        if model.city == nil { return "No City Selected" }
        if model.isFetching { return "Updating Weather…" }
        return model.weatherIssue?.title ?? "Weather Unavailable"
    }

    // MARK: - Icons & Tooltips

    private func weatherIcon(_ symbolName: String, size: CGFloat, frameWidth: CGFloat, frameHeight: CGFloat) -> some View {
        Image(systemName: symbolName)
            .symbolRenderingMode(.multicolor)
            .font(.system(size: size, weight: .medium))
            .frame(width: frameWidth, height: frameHeight)
            .accessibilityHidden(true)
    }

    private func currentPillAccessibilityLabel(_ snapshot: WeatherSnapshot) -> String {
        let cityName = model.city?.name ?? "Weather"
        let temp = WeatherFormatting.temperature(snapshot.temperatureCelsius)
        let cached = model.isStale ? ", cached" : ""
        return "\(cityName), \(temp), \(snapshot.conditionDescription)\(cached)"
    }

    private func hourlyTooltip(_ hour: HourlyOutlook, hourText: String) -> String {
        let temp = WeatherFormatting.temperature(hour.temperatureCelsius)
        if hour.precipitationChance >= 0.05 {
            let precip = hour.precipitationChance.formatted(.percent.precision(.fractionLength(0)))
            return "\(hourText) · \(hour.kind.title) · \(temp) · \(precip) chance of precipitation"
        }
        return "\(hourText) · \(hour.kind.title) · \(temp)"
    }

    private func hourlyAccessibilityLabel(_ hour: HourlyOutlook, hourText: String) -> String {
        let temp = WeatherFormatting.temperature(hour.temperatureCelsius)
        if hour.precipitationChance >= 0.05 {
            let precip = hour.precipitationChance.formatted(.percent.precision(.fractionLength(0)))
            return "\(hourText), \(hour.kind.title), \(temp), \(precip) chance of precipitation"
        }
        return "\(hourText), \(hour.kind.title), \(temp)"
    }
}

// MARK: - Native Liquid Glass Modifiers (Zero Custom Strokes)

private struct OuterPillSurfaceModifier: ViewModifier {
    let usesStandaloneSurface: Bool

    func body(content: Content) -> some View {
        if usesStandaloneSurface {
            if #available(macOS 26.0, *) {
                content.glassEffect(.regular, in: Capsule(style: .continuous))
            } else {
                content.background(.ultraThinMaterial, in: Capsule(style: .continuous))
            }
        } else {
            content
        }
    }
}

private struct InnerGlassPillModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
        } else {
            content.background(.regularMaterial, in: Capsule(style: .continuous))
        }
    }
}

private struct CompactGlassCapsuleButtonModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
        } else {
            content
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
        }
    }
}

private struct CompactGlassCircleButtonModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.regular)
        } else {
            content
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.regular)
        }
    }
}
