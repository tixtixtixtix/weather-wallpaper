import SwiftUI
import WeatherCore

/// Menu-bar weather quick peek supporting both the compact horizontal Capsule (default)
/// and the macOS Control Center-style Popover card. Uses a single native Apple Liquid Glass
/// surface (no glass-on-glass nesting, no custom strokes or blur layers).
struct WeatherMenuView: View {
    let model: AppModel
    var onOpenMainWindow: () -> Void = {}
    var onCheckForUpdates: () -> Void = {}
    var usesStandaloneSurface: Bool = false
    var styleOverride: MenuBarStylePreference? = nil
    var snapshotOverride: WeatherSnapshot? = nil
    var upcomingHoursOverride: [HourlyOutlook]? = nil
    var pendingUpdateVersionOverride: String? = nil

    static let capsuleHeight: CGFloat = 74
    static let popoverWidth: CGFloat = 300
    static let popoverCornerRadius: CGFloat = 24

    @State private var isCurrentHovered = false

    private var activeStyle: MenuBarStylePreference { styleOverride ?? model.menuBarStyle }
    private var activeSnapshot: WeatherSnapshot? { snapshotOverride ?? model.snapshot }
    private var activeUpcomingHours: [HourlyOutlook] { upcomingHoursOverride ?? model.upcomingHours }
    private var activePendingUpdateVersion: String? { pendingUpdateVersionOverride ?? model.pendingBackgroundUpdateVersion }

    var body: some View {
        Group {
            switch activeStyle {
            case .capsule:
                capsuleBody
                    .frame(height: Self.capsuleHeight)
                    .modifier(
                        StandaloneGlassSurfaceModifier(
                            usesStandaloneSurface: usesStandaloneSurface,
                            style: .capsule
                        )
                    )
            case .popover:
                popoverBody
                    .frame(width: Self.popoverWidth)
                    .modifier(
                        StandaloneGlassSurfaceModifier(
                            usesStandaloneSurface: usesStandaloneSurface,
                            style: .popover
                        )
                    )
            }
        }
        .fixedSize()
    }

    // MARK: - Capsule Layout (Default)

    @ViewBuilder
    private var capsuleBody: some View {
        if let snapshot = activeSnapshot {
            populatedCapsule(snapshot)
        } else {
            emptyStateCapsule
        }
    }

    private func populatedCapsule(_ snapshot: WeatherSnapshot) -> some View {
        let hours = Array(activeUpcomingHours.prefix(5))
        let pendingUpdateVersion = activePendingUpdateVersion
        return HStack(spacing: 0) {
            capsuleCurrentConditionsButton(snapshot)
                .padding(.leading, 8)
                .padding(.vertical, 8)

            Divider()
                .frame(height: 36)
                .padding(.leading, 8)

            if !hours.isEmpty {
                HStack(spacing: 12) {
                    ForEach(hours, id: \.date) { hour in
                        appleWeatherHourlyColumn(hour, showPrecipRow: false)
                            .frame(width: 46)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, pendingUpdateVersion == nil ? 18 : 12)
            } else {
                unavailableHoursTrailing
                    .padding(.leading, 14)
                    .padding(.trailing, pendingUpdateVersion == nil ? 18 : 12)
            }

            if let pendingUpdateVersion {
                capsuleUpdateButton(pendingUpdateVersion)
                    .padding(.trailing, 14)
            }
        }
    }

    private func capsuleCurrentConditionsButton(_ snapshot: WeatherSnapshot) -> some View {
        let subtitle = model.city?.name ?? snapshot.conditionDescription
        return Button(action: onOpenMainWindow) {
            HStack(spacing: 9) {
                weatherIcon(snapshot.symbolName, size: 26, frameWidth: 30, frameHeight: 28)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(WeatherFormatting.narrowTemperature(snapshot.temperatureCelsius))
                            .font(.system(size: 23, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .fixedSize()
                        if model.isStale {
                            Image(systemName: "clock")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 112, alignment: .leading)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
            .background(
                Capsule(style: .continuous)
                    .fill(isCurrentHovered ? Color.primary.opacity(0.09) : Color.clear)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isCurrentHovered = $0 }
        .help("Open Weather Wallpaper")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(currentAccessibilityLabel(snapshot))
        .accessibilityHint("Opens Weather Wallpaper")
    }

    private var emptyStateCapsule: some View {
        let pendingUpdateVersion = activePendingUpdateVersion
        let hasPrimaryTrailingAction = model.city == nil || !model.isFetching
        return HStack(spacing: 0) {
            Button(action: onOpenMainWindow) {
                HStack(spacing: 9) {
                    if model.city != nil && model.isFetching {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 24, height: 24)
                    } else {
                        weatherIcon(
                            model.weatherIssue == .offline ? "wifi.slash" : "cloud.sun.fill",
                            size: 22,
                            frameWidth: 26,
                            frameHeight: 24
                        )
                    }
                    Text(emptyStateTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(isCurrentHovered ? 0.09 : 0.001))
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { isCurrentHovered = $0 }
            .help("Open Weather Wallpaper")
            .padding(.leading, 8)
            .padding(.vertical, 8)
            .padding(.trailing, !hasPrimaryTrailingAction && pendingUpdateVersion == nil ? 8 : 0)

            if hasPrimaryTrailingAction || pendingUpdateVersion != nil {
                Divider()
                    .frame(height: 30)
                    .padding(.horizontal, 10)
            }

            if model.city == nil {
                Button("Choose City…", action: onOpenMainWindow)
                    .font(.system(size: 12.5, weight: .semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .padding(.trailing, pendingUpdateVersion == nil ? 16 : 8)
                    .help("Open Weather Wallpaper to choose a city")
            } else if !model.isFetching {
                Button("Retry", action: model.refresh)
                    .font(.system(size: 12.5, weight: .semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .padding(.trailing, pendingUpdateVersion == nil ? 16 : 8)
                    .help("Retry fetching weather")
            }

            if let pendingUpdateVersion {
                capsuleUpdateButton(pendingUpdateVersion)
                    .padding(.trailing, 14)
            }
        }
    }

    private func capsuleUpdateButton(_ version: String) -> some View {
        Button(action: onCheckForUpdates) {
            Label("v\(version)", systemImage: "arrow.down.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .disabled(model.updater.isUpdaterActive && !model.updater.canCheckForUpdates)
        .help("Install Weather Wallpaper v\(version)…")
        .accessibilityLabel("Install Update v\(version)")
    }

    // MARK: - Popover Card Layout (Control Center Style)

    @ViewBuilder
    private var popoverBody: some View {
        if let snapshot = activeSnapshot {
            populatedPopover(snapshot)
        } else {
            emptyStatePopover
        }
    }

    private func populatedPopover(_ snapshot: WeatherSnapshot) -> some View {
        let zone = model.city?.timeZone ?? .gmt
        let hours = Array(activeUpcomingHours.prefix(5))
        let hasAnyPrecip = hours.contains { $0.precipitationChance >= 0.05 }
        let pendingUpdateVersion = activePendingUpdateVersion
        let timeLabel = WeatherFormatting.time(model.now, zone: zone, format: model.timeFormat)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.city?.name ?? "Weather")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text("\(snapshot.conditionDescription) · \(timeLabel)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                        if model.isStale {
                            Image(systemName: "clock")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    weatherIcon(snapshot.symbolName, size: 28, frameWidth: 32, frameHeight: 30)
                    Text(WeatherFormatting.narrowTemperature(snapshot.temperatureCelsius))
                        .font(.system(size: 28, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(currentAccessibilityLabel(snapshot))

            Divider()
                .padding(.horizontal, 14)

            if !hours.isEmpty {
                HStack(spacing: 0) {
                    ForEach(hours, id: \.date) { hour in
                        appleWeatherHourlyColumn(hour, showPrecipRow: hasAnyPrecip)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 10)
            } else {
                unavailableHoursTrailing
                    .padding(.horizontal, 14)
            }

            Divider()
                .padding(.horizontal, 14)

            popoverFooter(pendingUpdateVersion: pendingUpdateVersion)
        }
    }

    private var emptyStatePopover: some View {
        let pendingUpdateVersion = activePendingUpdateVersion
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                if model.city != nil && model.isFetching {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 28, height: 28)
                } else {
                    weatherIcon(
                        model.weatherIssue == .offline ? "wifi.slash" : "cloud.sun.fill",
                        size: 26,
                        frameWidth: 30,
                        frameHeight: 28
                    )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(emptyStateTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(model.city == nil ? "Pick a city to show live weather." : "Check your connection or retry.")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            if model.city == nil {
                Button("Choose City…", action: onOpenMainWindow)
                    .font(.system(size: 12.5, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .padding(.horizontal, 14)
            } else if !model.isFetching {
                Button("Retry", action: model.refresh)
                    .font(.system(size: 12.5, weight: .semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .padding(.horizontal, 14)
            }

            Divider()
                .padding(.horizontal, 14)

            popoverFooter(pendingUpdateVersion: pendingUpdateVersion)
        }
    }

    private func popoverFooter(pendingUpdateVersion: String?) -> some View {
        VStack(spacing: 2) {
            if let pendingUpdateVersion {
                PopoverActionRow(
                    title: "Install Update (v\(pendingUpdateVersion))…",
                    shortcut: nil,
                    leadingSymbol: "arrow.down.circle.fill",
                    symbolTint: .accentColor,
                    isEnabled: !(model.updater.isUpdaterActive && !model.updater.canCheckForUpdates),
                    action: onCheckForUpdates
                )
            }
            PopoverActionRow(
                title: "Open Weather Wallpaper",
                shortcut: "⌘0",
                leadingSymbol: nil,
                symbolTint: .secondary,
                isEnabled: true,
                action: onOpenMainWindow
            )
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
    }

    // MARK: - Shared Hourly & Empty Helpers

    private func appleWeatherHourlyColumn(_ hour: HourlyOutlook, showPrecipRow: Bool) -> some View {
        let zone = model.city?.timeZone ?? .gmt
        let hourText = WeatherFormatting.hour(hour.date, zone: zone, format: model.timeFormat)
        let tempText = WeatherFormatting.narrowTemperature(hour.temperatureCelsius)
        let showsPrecip = hour.precipitationChance >= 0.05
        return VStack(spacing: showPrecipRow ? 4 : 3) {
            Text(hourText)
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()

            weatherIcon(hour.symbolName ?? hour.kind.symbol, size: 17, frameWidth: 22, frameHeight: 20)

            Text(tempText)
                .font(.system(size: 13.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()

            if showPrecipRow {
                Text(showsPrecip ? hour.precipitationChance.formatted(.percent.precision(.fractionLength(0))) : " ")
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.cyan)
                    .opacity(showsPrecip ? 1 : 0)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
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
            Spacer(minLength: 4)
            if model.city != nil {
                Button(action: model.refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.regular)
                .disabled(model.isFetching)
                .help(model.isFetching ? "Updating Weather…" : "Refresh Weather")
                .accessibilityLabel("Refresh Weather")
            }
        }
    }

    private var emptyStateTitle: String {
        if model.city == nil { return "No City Selected" }
        if model.isFetching { return "Updating Weather…" }
        return model.weatherIssue?.title ?? "Weather Unavailable"
    }

    // MARK: - Icons & Accessibility

    private func weatherIcon(_ symbolName: String, size: CGFloat, frameWidth: CGFloat, frameHeight: CGFloat) -> some View {
        Image(systemName: symbolName)
            .symbolRenderingMode(.multicolor)
            .font(.system(size: size, weight: .medium))
            .frame(width: frameWidth, height: frameHeight)
            .accessibilityHidden(true)
    }

    private func currentAccessibilityLabel(_ snapshot: WeatherSnapshot) -> String {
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

// MARK: - Native Popover Action Row

private struct PopoverActionRow: View {
    let title: String
    let shortcut: String?
    let leadingSymbol: String?
    let symbolTint: Color
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let leadingSymbol {
                    Image(systemName: leadingSymbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isHovered && isEnabled ? .white : symbolTint)
                }
                Text(title)
                    .font(.system(size: 13, weight: .regular))
                    .lineLimit(1)
                Spacer(minLength: 10)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(isHovered && isEnabled ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .foregroundStyle(isEnabled ? (isHovered ? Color.white : Color.primary) : Color.secondary.opacity(0.5))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered && isEnabled ? Color.accentColor : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Apple Default Liquid Glass Surface (Standalone Preview/Test Host)

private struct StandaloneGlassSurfaceModifier: ViewModifier {
    let usesStandaloneSurface: Bool
    let style: MenuBarStylePreference

    func body(content: Content) -> some View {
        if usesStandaloneSurface {
            if #available(macOS 26.0, *) {
                switch style {
                case .capsule:
                    content.glassEffect(.regular, in: Capsule(style: .continuous))
                case .popover:
                    let shape = RoundedRectangle(cornerRadius: WeatherMenuView.popoverCornerRadius, style: .continuous)
                    content.glassEffect(.regular, in: shape)
                }
            } else {
                switch style {
                case .capsule:
                    content.background(.ultraThinMaterial, in: Capsule(style: .continuous))
                case .popover:
                    let shape = RoundedRectangle(cornerRadius: WeatherMenuView.popoverCornerRadius, style: .continuous)
                    content.background(.ultraThinMaterial, in: shape)
                }
            }
        } else {
            content
        }
    }
}
