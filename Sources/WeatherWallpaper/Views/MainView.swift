import AppKit
import CoreText
import SwiftUI
import WeatherCore

private enum WallpaperDestination: Hashable {
    case live
    case scene(WeatherKind)
}

struct MainView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var citySheetPresented = false
    @State private var diagnosticsPresented = false
    @State private var inspectorPresented = false

    var body: some View {
        NavigationSplitView {
            MainSidebarView(model: model)
        } detail: {
            MainPreviewDetail(
                model: model,
                citySheetPresented: $citySheetPresented,
                diagnosticsPresented: $diagnosticsPresented
            )
            .navigationTitle(model.isLivePreview ? (model.city?.name ?? "Live Weather") : (model.previewKind?.title ?? "Wallpaper"))
            .toolbar { toolbar }
            .inspector(isPresented: $inspectorPresented) {
                MainInspectorView(model: model)
            }
        }
        .frame(minWidth: 800, minHeight: 560)
        .sheet(isPresented: $citySheetPresented) { CitySearchSheet { model.selectCity($0) } }
        .sheet(isPresented: $diagnosticsPresented) { WeatherDiagnosticsView(model: model) }
        .onAppear {
            let action = openWindow
            model.showMainWindow = { WindowPresenceController.showMainWindow(using: action) }
            model.showSettingsWindow = { SettingsWindowCoordinator.shared.openSettings(using: action) }
            SettingsWindowCoordinator.shared.openWindowHandler = {
                action(id: SettingsWindow.id)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if model.isLivePreview {
                Button(action: model.refresh) { Label("Refresh Weather", systemImage: "arrow.clockwise") }
                    .disabled(model.city == nil || model.isFetching)
                    .help("Refresh Weather")
            }
            Button { model.setAnimations(!model.preferences.animationsEnabled) } label: {
                Label(model.preferences.animationsEnabled ? "Pause Animation" : "Resume Animation",
                      systemImage: model.preferences.animationsEnabled ? "pause" : "play")
            }
            .help(model.preferences.animationsEnabled ? "Pause Animation" : "Resume Animation")
        }
        ToolbarItem(placement: .primaryAction) {
            Button(model.isLivePreview ? "Apply Live Weather" : "Apply Scene", action: model.applyWallpaper)
                .disabled((model.isLivePreview && !model.canApplyLive) || model.rendererError != nil)
                .help("Apply to all displays. Your original wallpaper is not changed.")
        }
        ToolbarItemGroup {
            if let pendingVersion = model.pendingBackgroundUpdateVersion {
                Button(action: model.checkForUpdates) {
                    Label("Update v\(pendingVersion)", systemImage: "arrow.down.circle.fill")
                }
                .disabled(model.updater.isUpdaterActive && !model.updater.canCheckForUpdates)
                .help("Install Weather Wallpaper v\(pendingVersion)…")
            }
            Menu {
                if model.wallpaperActive { Button("Remove Wallpaper", action: model.removeWallpaper) }
                Button(model.desktopWidgetEnabled ? "Hide Desktop Widget" : "Show Desktop Widget") {
                    model.setDesktopWidgetEnabled(!model.desktopWidgetEnabled)
                }
                Divider()
                Button(model.pendingBackgroundUpdateVersion.map { "Install Update (v\($0))…" } ?? "Check for Updates…") {
                    model.checkForUpdates()
                }
                .disabled(model.updater.isUpdaterActive && !model.updater.canCheckForUpdates)
                Button("Weather Diagnostics…") { diagnosticsPresented = true }
                Button("Settings…") { WindowPresenceController.showSettingsWindow(using: openWindow) }
                    .keyboardShortcut(",", modifiers: .command)
            } label: { Label("More", systemImage: "ellipsis") }
            Button { inspectorPresented.toggle() } label: { Label("Details", systemImage: "sidebar.right") }
                .help("Show Details")
        }
    }
}

private struct MainSidebarView: View {
    let model: AppModel

    private var selection: Binding<WallpaperDestination?> {
        Binding(get: { model.previewKind.map(WallpaperDestination.scene) ?? .live }, set: { destination in
            guard let destination else { return }
            switch destination {
            case .live: model.previewKind = nil
            case let .scene(kind): model.previewKind = kind
            }
        })
    }

    var body: some View {
        List(selection: selection) {
            Section {
                Label("Live Weather", systemImage: "cloud.sun")
                    .tag(WallpaperDestination.live)
            }
            Section("Scenes") {
                ForEach(WeatherKind.allCases) { kind in
                    Label(kind.title, systemImage: kind.symbol).tag(WallpaperDestination.scene(kind))
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 270)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.wallpaperActive ? (model.isPreviewWallpaper ? "Scene on Desktop" : "Live Weather on Desktop") : "Wallpaper Not Applied")
                    .font(.callout)
                Text("\(model.displayCount) \(model.displayCount == 1 ? "display" : "displays")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
    }
}

private struct MainPreviewDetail: View {
    let model: AppModel
    @Binding var citySheetPresented: Bool
    @Binding var diagnosticsPresented: Bool

    var body: some View {
        ZStack {
            SkyView(environment: model.previewEnvironment, onError: model.reportRendererError)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            MainPreviewOverlay(model: model, citySheetPresented: $citySheetPresented)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MainBottomBar(
                model: model,
                citySheetPresented: $citySheetPresented,
                diagnosticsPresented: $diagnosticsPresented
            )
        }
    }
}

private struct MainPreviewOverlay: View {
    let model: AppModel
    @Binding var citySheetPresented: Bool

    var body: some View {
        if model.isLivePreview && model.city == nil {
            ContentUnavailableView {
                Label("Choose a City", systemImage: "globe")
            } description: {
                Text("Use a city's current weather for your desktop. Your location is never tracked.")
            } actions: {
                Button("Choose City…") { citySheetPresented = true }
                    .buttonStyle(.borderedProminent)
                    .pillButton()
            }
            .foregroundStyle(.white)
        } else {
            VStack(spacing: 6) {
                Text(model.isLivePreview ? (model.city?.name ?? "") : (model.previewKind?.title ?? ""))
                    .modifier(LockScreenStatusTextStyle(size: 26, opacity: 0.90))
                    .accessibilityAddTraits(.isHeader)
                if model.isLivePreview, let snapshot = model.snapshot {
                    LiquidGlassTemperatureText(
                        text: WeatherFormatting.temperature(snapshot.temperatureCelsius),
                        fontSize: 84
                    )
                    Text(snapshot.conditionDescription)
                        .modifier(LockScreenStatusTextStyle(size: 21, opacity: 0.88))
                    if model.isStale {
                        Label("Last Known Weather", systemImage: "clock")
                            .modifier(LockScreenStatusTextStyle(size: 15, opacity: 0.80))
                    }
                } else if model.isLivePreview {
                    Text(model.isFetching ? "Updating Weather…" : "Weather Unavailable")
                        .modifier(LockScreenStatusTextStyle(size: 20, opacity: 0.86))
                } else {
                    Text("\(model.previewTime.title) · Scene Preview")
                        .modifier(LockScreenStatusTextStyle(size: 20, opacity: 0.86))
                }
                Spacer()
            }
            .padding(.top, 40).padding(.horizontal)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct MainBottomBar: View {
    @Bindable var model: AppModel
    @Binding var citySheetPresented: Bool
    @Binding var diagnosticsPresented: Bool

    var body: some View {
        VStack(spacing: 12) {
            if !model.isLivePreview {
                Picker("Time of Day", selection: $model.previewTime) {
                    ForEach(PreviewTime.allCases) { Text($0.title).tag($0) }
                }
                .nativeLiquidGlassTabs()
                .frame(maxWidth: 360)
                .help("Scene previews use illustrative sun and moon positions, not live ephemerides")
                Picker("Cloud Shape", selection: $model.previewCloudGenus) {
                    Text("Automatic").tag(Optional<CloudGenus>.none)
                    ForEach(CloudGenus.eligiblePreviews(for: model.previewKind ?? .partlyCloudy)) { genus in
                        Text(genus.title).tag(Optional(genus))
                    }
                }
                .frame(maxWidth: 360)
                .help("All ten researched families are available; only kinds compatible with this scene are listed")
                CloudDevelopmentPicker(model: model).frame(maxWidth: 360)
            }
            if model.isLivePreview, let issue = model.weatherIssue {
                HStack(alignment: .center, spacing: 12) {
                    Label(issue.title, systemImage: issue == .offline ? "network.slash" : "exclamationmark.triangle")
                        .font(.callout)
                    Spacer()
                    Button("Details…") { diagnosticsPresented = true }
                        .pillButton()
                    Button("Retry", action: model.refresh)
                        .pillButton()
                        .disabled(model.isFetching)
                }
            }
            if let error = model.rendererError {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout)
            }
            HStack {
                if model.isLivePreview {
                    Button(model.city == nil ? "Choose City…" : "Change City…") {
                        citySheetPresented = true
                    }
                    .pillButton()
                } else {
                    Text("Preview scenes don't represent current weather.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.isFetching { ProgressView().controlSize(.small) }
                Label(model.powerDescription, systemImage: "leaf").font(.caption).foregroundStyle(.secondary)
            }
            if model.isLivePreview && model.snapshot != nil { WeatherAttributionView(model: model) }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

private struct CloudDevelopmentPicker: View {
    @Bindable var model: AppModel

    var body: some View {
        let options = CloudDevelopment.eligiblePreviews(for: model.previewKind ?? .clear)
        if !options.isEmpty {
            Picker("Cloud Development", selection: $model.previewCloudDevelopment) {
                Text("Standard").tag(Optional<CloudDevelopment>.none)
                ForEach(options) { Text($0.title).tag(Optional($0)) }
            }
            .help("Adds illustrative developing towers behind the scene’s ordinary clouds. Selecting a named cloud shape returns to standard development.")
        }
    }
}

private struct MainInspectorView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section("Clouds") {
                if !model.isLivePreview {
                    Picker("Cloud Shape", selection: $model.previewCloudGenus) {
                        Text("Automatic").tag(Optional<CloudGenus>.none)
                        ForEach(CloudGenus.eligiblePreviews(for: model.previewKind ?? .partlyCloudy)) { genus in
                            Text(genus.title).tag(Optional(genus))
                        }
                    }
                    CloudDevelopmentPicker(model: model)
                    Picker("Moon Phase", selection: $model.previewMoonPhase) {
                        ForEach(PreviewMoonPhase.allCases) { Text($0.title).tag($0) }
                    }
                    LabeledContent("Coverage") {
                        Slider(value: $model.cloudCoverageBias, in: -0.3...0.3, step: 0.01)
                            .frame(maxWidth: 160)
                    }
                    LabeledContent("Ceiling shading") {
                        Slider(value: $model.cloudShade, in: 0...1, step: 0.01)
                            .frame(maxWidth: 160)
                    }
                    LabeledContent("High veil") {
                        Slider(value: $model.highCloudBias, in: -1...1, step: 0.01)
                            .frame(maxWidth: 160)
                    }
                }
                LabeledContent("Meteor speed") {
                    Slider(value: $model.meteorSpeed, in: 0.25...2.5, step: 0.05)
                        .frame(maxWidth: 160)
                }
                Toggle("Shooting stars", isOn: Binding(get: { model.preferences.meteorsEnabled ?? true }, set: model.setMeteors))
            }
            if !model.isLivePreview {
                Section("Preview Effects") {
                    Toggle("Meteor shower", isOn: $model.previewMeteors)
                }
            }
            if model.city != nil, model.isLivePreview {
                Section("Moon") {
                    let solar = model.previewEnvironment.scene(at: ProcessInfo.processInfo.systemUptime).solar
                    LabeledContent("Illuminated", value: Double(solar.moonIllumination).formatted(.percent.precision(.fractionLength(0))))
                    LabeledContent("Altitude", value: "\(Int(solar.moon.altitudeDegrees.rounded()))°")
                    LabeledContent("Azimuth", value: "\(Int(solar.moon.azimuthDegrees.rounded()))°")
                }
            }
            if let snapshot = model.snapshot {
                let zone = model.city?.timeZone ?? .gmt
                Section(model.isStale ? "Cached Weather" : "Current Weather") {
                    LabeledContent("Conditions", value: snapshot.conditionDescription)
                    LabeledContent("Temperature", value: WeatherFormatting.temperature(snapshot.temperatureCelsius))
                    LabeledContent("Valid At", value: WeatherFormatting.time(snapshot.observedAt, zone: zone, format: model.timeFormat))
                    if let warning = model.cacheWarning { Text(warning).font(.caption).foregroundStyle(.secondary) }
                }
                if model.isLivePreview {
                    Section("Cloud Layers") {
                        if let layers = snapshot.cloudLayers, layers.isUsable(at: model.now) {
                            LabeledContent("Low", value: layers.low.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Unknown")
                            LabeledContent("Middle", value: layers.middle.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Unknown")
                            LabeledContent("High", value: layers.high.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Unknown")
                        } else {
                            Text("Unavailable")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                let hours = model.upcomingHours
                if !hours.isEmpty {
                    Section(model.isStale ? "Cached Forecast" : "Hourly Forecast") {
                        ForEach(hours, id: \.date) { hour in
                            HStack {
                                Text(WeatherFormatting.time(hour.date, zone: zone, format: model.timeFormat))
                                Spacer()
                                Image(systemName: hour.symbolName ?? hour.kind.symbol).symbolRenderingMode(.multicolor)
                                    .accessibilityLabel(hour.kind.title)
                                Text(WeatherFormatting.temperature(hour.temperatureCelsius)).monospacedDigit()
                                if hour.precipitationChance >= 0.1 {
                                    Text(hour.precipitationChance, format: .percent.precision(.fractionLength(0)))
                                        .foregroundStyle(.secondary).font(.caption)
                                }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .buttonBorderShape(.capsule)
        .inspectorColumnWidth(min: 270, ideal: 310, max: 380)
    }
}

enum WeatherFormatting {
    private static let gregorian = Calendar(identifier: .gregorian)
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    static func temperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .abbreviated, usage: .weather,
                                    numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    static func narrowTemperature(_ celsius: Double, unit: DesktopWidgetTemperatureUnit = .system) -> String {
        switch unit {
        case .system:
            return Measurement(value: celsius, unit: UnitTemperature.celsius)
                .formatted(.measurement(width: .narrow, usage: .weather, hidesScaleName: true,
                                        numberFormatStyle: .number.precision(.fractionLength(0))))
        case .celsius:
            return "\(Int(celsius.rounded()))°"
        case .fahrenheit:
            let f = celsius * 9.0 / 5.0 + 32.0
            return "\(Int(f.rounded()))°"
        }
    }

    static func time(_ date: Date, zone: TimeZone, format: TimeFormatPreference = .system) -> String {
        switch format {
        case .system:
            var style = Date.FormatStyle.dateTime.hour().minute()
            style.timeZone = zone
            return date.formatted(style)
        case .twelveHour:
            return Date.VerbatimFormatStyle(
                format: "\(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits) \(dayPeriod: .standard(.abbreviated))",
                locale: posixLocale,
                timeZone: zone,
                calendar: gregorian
            ).format(date)
        case .twentyFourHour:
            return Date.VerbatimFormatStyle(
                format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                locale: posixLocale,
                timeZone: zone,
                calendar: gregorian
            ).format(date)
        }
    }

    static func hour(_ date: Date, zone: TimeZone, format: TimeFormatPreference = .system) -> String {
        switch format {
        case .system:
            var style = Date.FormatStyle.dateTime.hour()
            style.timeZone = zone
            return date.formatted(style)
        case .twelveHour:
            return Date.VerbatimFormatStyle(
                format: "\(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)) \(dayPeriod: .standard(.abbreviated))",
                locale: posixLocale,
                timeZone: zone,
                calendar: gregorian
            ).format(date)
        case .twentyFourHour:
            return Date.VerbatimFormatStyle(
                format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):00",
                locale: posixLocale,
                timeZone: zone,
                calendar: gregorian
            ).format(date)
        }
    }

    /// Compact Apple Weather widget hourly label (`1PM`, `14`) matching macOS Weather's Medium/Large columns.
    static func widgetHour(_ date: Date, zone: TimeZone, format: TimeFormatPreference = .system) -> String {
        switch format {
        case .system:
            var style = Date.FormatStyle.dateTime.hour()
            style.timeZone = zone
            return date.formatted(style).replacingOccurrences(of: " ", with: "")
        case .twelveHour:
            return Date.VerbatimFormatStyle(
                format: "\(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased))\(dayPeriod: .standard(.abbreviated))",
                locale: posixLocale,
                timeZone: zone,
                calendar: gregorian
            ).format(date)
        case .twentyFourHour:
            return Date.VerbatimFormatStyle(
                format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))",
                locale: posixLocale,
                timeZone: zone,
                calendar: gregorian
            ).format(date)
        }
    }

    /// Short Apple Weather daily label (`Today` for index 0, otherwise localized abbreviated weekday like `Tue`).
    static func widgetWeekday(_ date: Date, zone: TimeZone, isToday: Bool) -> String {
        if isToday { return "Today" }
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated)
        style.timeZone = zone
        return date.formatted(style)
    }
}

struct WeatherAttributionView: View {
    let model: AppModel
    var body: some View {
        HStack {
            let provider = model.snapshot?.effectiveProvider ?? .openMeteo
            Link("Weather: \(provider.name)", destination: provider.attributionURL)
            Spacer()
            Link(provider == .openMeteo ? "CC BY 4.0" : "Data Sources", destination: provider == .openMeteo
                 ? URL(string: "https://creativecommons.org/licenses/by/4.0/")! : provider.attributionURL)
        }.font(.caption)
    }
}

// MARK: - Lock Screen Liquid Glass Temperature & Status Typography

private struct LockScreenStatusTextStyle: ViewModifier {
    let size: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .font(.system(size: size, weight: .semibold))
            .tracking(-0.2)
            .foregroundStyle(.white.opacity(opacity))
            .shadow(color: .black.opacity(0.22), radius: 5, y: 1)
    }
}

struct LiquidGlassGlyphOutline {
    let path: CGPath
    let size: CGSize

    init(text: String, fontSize: CGFloat, weight: NSFont.Weight = .bold, kern: CGFloat = -1.5) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let attributed = NSAttributedString(
            string: text,
            attributes: [.font: font, .kern: kern]
        )
        let line = CTLineCreateWithAttributedString(attributed)
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        let combined = CGMutablePath()

        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRangeMake(0, 0), &glyphs)
            CTRunGetPositions(run, CFRangeMake(0, 0), &positions)

            let runAttributes = CTRunGetAttributes(run) as NSDictionary
            let runFont: CTFont = (runAttributes[kCTFontAttributeName as String] as? NSFont).map { $0 as CTFont } ?? (font as CTFont)

            for index in 0..<count {
                if let glyphPath = CTFontCreatePathForGlyph(runFont, glyphs[index], nil) {
                    let translation = CGAffineTransform(translationX: positions[index].x, y: positions[index].y)
                    combined.addPath(glyphPath, transform: translation)
                }
            }
        }

        let bounds = combined.boundingBoxOfPath
        guard !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else {
            self.path = CGPath(rect: .zero, transform: nil)
            self.size = .zero
            return
        }

        // Flip CoreText Y-up coordinates into SwiftUI Y-down coordinates, normalized to (0, 0).
        var normalize = CGAffineTransform(scaleX: 1, y: -1)
            .translatedBy(x: -bounds.minX, y: -bounds.maxY)
        self.path = combined.copy(using: &normalize) ?? combined
        self.size = bounds.size
    }
}

private struct LiquidGlassGlyphShape: Shape {
    let outline: LiquidGlassGlyphOutline

    func path(in rect: CGRect) -> Path {
        guard outline.size.width > 0, outline.size.height > 0 else { return Path() }
        let dx = (rect.width - outline.size.width) / 2
        let dy = (rect.height - outline.size.height) / 2
        var center = CGAffineTransform(translationX: dx, y: dy)
        return Path(outline.path.copy(using: &center) ?? outline.path)
    }
}

private struct LiquidGlassTemperatureText: View {
    let text: String
    let fontSize: CGFloat

    var body: some View {
        if #available(macOS 26.0, *) {
            let outline = LiquidGlassGlyphOutline(text: text, fontSize: fontSize, weight: .bold, kern: -1.5)
            let shape = LiquidGlassGlyphShape(outline: outline)
            Color.clear
                .frame(
                    width: ceil(outline.size.width) + 8,
                    height: ceil(outline.size.height) + 4
                )
                .glassEffect(.clear.tint(.white.opacity(0.18)), in: shape)
                .accessibilityLabel(text)
        } else {
            Text(text)
                .font(.system(size: fontSize, weight: .bold))
                .tracking(-1.5)
                .foregroundStyle(.white.opacity(0.86))
                .shadow(color: .black.opacity(0.24), radius: 6, y: 2)
        }
    }
}
