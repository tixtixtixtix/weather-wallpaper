import AppKit
import ServiceManagement
import SwiftUI
import WeatherCore

struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var history = SettingsNavigationHistory(initial: .general)
    @State private var citySheetPresented = false
    @State private var diagnosticsPresented = false
    @FocusState private var isSidebarFocused: Bool

    private var sidebarSelection: Binding<SettingsPane?> {
        Binding(
            get: { history.current },
            set: { destination in
                guard let destination else { return }
                history.navigate(to: destination)
            }
        )
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        } detail: {
            detailPane
                .toolbar { navigationToolbar }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 660, idealWidth: 720, minHeight: 480, idealHeight: 580)
        .background(SettingsWindowBridge())
        .sheet(isPresented: $citySheetPresented) {
            CitySearchSheet { model.selectCity($0) }
        }
        .sheet(isPresented: $diagnosticsPresented) {
            WeatherDiagnosticsView(model: model)
        }
        .onAppear {
            let action = openWindow
            SettingsWindowCoordinator.shared.openWindowHandler = {
                action(id: SettingsWindow.id)
            }
            history.reconcile(widgetAreaCount: model.widgetRainAreas.count)
            model.refreshLoginItemStatus()
            focusSidebar()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  SettingsWindowCoordinator.shared.isSettingsWindow(window) else { return }
            model.refreshLoginItemStatus()
        }
        .onChange(of: model.widgetRainAreas.count) { _, newCount in
            history.reconcile(widgetAreaCount: newCount)
        }
        .onDisappear { model.showsWidgetGuide = false }
        .alert("Weather Wallpaper", isPresented: Binding(
            get: { model.generalError != nil },
            set: { if !$0 { model.generalError = nil } }
        )) {
            Button("OK") { model.generalError = nil }
        } message: {
            Text(model.generalError ?? "")
        }
    }

    private func focusSidebar() {
        isSidebarFocused = true
        DispatchQueue.main.async {
            isSidebarFocused = true
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section {
                SettingsSidebarRow(pane: .general).tag(SettingsPane.general)
                SettingsSidebarRow(pane: .weather).tag(SettingsPane.weather)
                SettingsSidebarRow(pane: .playback).tag(SettingsPane.playback)
                SettingsSidebarRow(pane: .sky).tag(SettingsPane.sky)
                SettingsSidebarRow(pane: .notchHaze).tag(SettingsPane.notchHaze)
            }
            Section("Widget Rain") {
                if model.widgetRainAreas.isEmpty {
                    SettingsSidebarRow(pane: .widgetRain, dimmed: true)
                        .tag(SettingsPane.widgetRain)
                } else {
                    ForEach(model.widgetRainAreas.indices, id: \.self) { index in
                        let enabled = model.widgetRainAreas[index].enabled
                        SettingsSidebarRow(pane: .widgetArea(index), dimmed: !enabled)
                            .tag(SettingsPane.widgetArea(index))
                            .contextMenu {
                                Button("Duplicate") { duplicateWidgetArea(at: index) }
                                    .disabled(model.widgetRainAreas.count >= WidgetRainArea.maximumCount)
                                Divider()
                                Button("Remove", role: .destructive) { removeWidgetArea(at: index) }
                            }
                    }
                }
            }
            Section {
                SettingsSidebarRow(pane: .about).tag(SettingsPane.about)
            }
        }
        .listStyle(.sidebar)
        .contentMargins(.top, 6, for: .scrollContent)
        .focused($isSidebarFocused)
        .navigationSplitViewColumnWidth(min: 200, ideal: 215, max: 245)
    }

    // MARK: - Navigation Toolbar

    @ToolbarContentBuilder
    private var navigationToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            ControlGroup {
                Button {
                    history.goBack()
                } label: {
                    Label("Back", systemImage: "chevron.backward")
                }
                .disabled(!history.canGoBack)
                .keyboardShortcut("[", modifiers: .command)
                .help("Back")

                Button {
                    history.goForward()
                } label: {
                    Label("Forward", systemImage: "chevron.forward")
                }
                .disabled(!history.canGoForward)
                .keyboardShortcut("]", modifiers: .command)
                .help("Forward")
            }
            .controlGroupStyle(.navigation)
        }
    }

    // MARK: - Detail Panes

    private var detailPane: some View {
        Form {
            switch history.current {
            case .general:
                generalPane
            case .weather:
                weatherPane
            case .playback:
                playbackPane
            case .sky:
                skyPane
            case .notchHaze:
                notchHazePane
            case .widgetRain:
                widgetRainEmptyPane
            case let .widgetArea(index):
                if model.widgetRainAreas.indices.contains(index) {
                    widgetAreaPane(index: index)
                } else {
                    widgetRainEmptyPane
                }
            case .about:
                aboutPane
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .buttonBorderShape(.capsule)
        .contentMargins(.top, 8, for: .scrollContent)
        .id(history.current)
    }

    @ViewBuilder
    private var generalPane: some View {
        SettingsPageHeader(pane: .general)

        Section("Startup & Behavior") {
            Toggle(isOn: Binding(get: { model.loginEnabled }, set: model.setLoginEnabled)) {
                SettingsRowLabel(title: "Open at login", systemImage: "arrow.up.forward.app")
            }
            .help("Launch Weather Wallpaper automatically when you log in. No helper process is installed.")

            if model.loginItemStatus == .requiresApproval {
                LabeledContent {
                    Button("Open Login Items…") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                    .pillButton()
                    .controlSize(.small)
                } label: {
                    SettingsRowLabel(title: "Approval Required", systemImage: "exclamationmark.triangle", tint: .orange)
                }
                .help("Allow Weather Wallpaper in System Settings → General → Login Items.")
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let error = model.loginItemError {
                LabeledContent {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                } label: {
                    SettingsRowLabel(title: "Login Item Error", systemImage: "xmark.octagon", tint: .red)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Toggle(isOn: Binding(get: { model.openOnHover }, set: model.setOpenOnHover)) {
                SettingsRowLabel(title: "Open on Hover", systemImage: "cursorarrow.motionlines")
            }
            .help("Open the menu-bar weather capsule when moving the pointer over the weather item.")

            if model.openOnHover {
                LabeledContent {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(get: { model.hoverOpenDelay }, set: model.setHoverOpenDelay),
                            in: HoverOpenDelay.minimum...HoverOpenDelay.maximum,
                            step: HoverOpenDelay.step
                        )
                        .frame(maxWidth: 180)
                        SettingsValueText(HoverOpenDelay.formatted(model.hoverOpenDelay), width: 56)
                    }
                } label: {
                    SettingsRowLabel(title: "Hover Delay", systemImage: "timer")
                }
                .padding(.leading, 18)
                .help("Delay before opening the menu-bar weather capsule on hover.")
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Toggle(isOn: Binding(get: { model.showInDock }, set: model.setShowInDock)) {
                SettingsRowLabel(title: "Show in Dock", systemImage: "dock.rectangle")
            }
            .help("Keep Weather Wallpaper in the Dock even after closing the main window. When off, closing the main window hides the Dock icon and keeps the app running in the menu bar.")
        }
        .animation(.easeInOut(duration: 0.18), value: model.openOnHover)
        .animation(.easeInOut(duration: 0.18), value: model.loginItemStatus)
        .animation(.easeInOut(duration: 0.18), value: model.loginItemError != nil)

        Section("Desktop") {
            LabeledContent {
                Text(model.isLivePreview ? "Live Weather" : "Scene Preview")
                    .foregroundStyle(.secondary)
            } label: {
                SettingsRowLabel(title: "Source", systemImage: "square.stack")
            }
            .help("Active wallpaper source currently selected in Weather Wallpaper.")

            LabeledContent {
                Text("All connected displays (\(model.displayCount))")
                    .foregroundStyle(.secondary)
            } label: {
                SettingsRowLabel(
                    title: "Displays",
                    systemImage: model.displayCount > 1 ? "display.2" : "display"
                )
            }
            .help("Weather is shared across displays. Your macOS wallpaper settings, Lock Screen, and screen saver are never modified.")

            LabeledContent {
                HStack(spacing: 10) {
                    Text(model.wallpaperActive ? (model.isPreviewWallpaper ? "Scene active" : "Live weather") : "Inactive")
                        .foregroundStyle(.secondary)
                    if model.wallpaperActive {
                        Button("Remove", role: .destructive, action: model.removeWallpaper)
                            .pillButton()
                            .help("Remove the live wallpaper and reveal your original macOS desktop.")
                    }
                }
            } label: {
                SettingsRowLabel(title: "Live wallpaper", systemImage: "desktopcomputer")
            }
            .help("Apply live weather or a preview scene from the Weather Wallpaper window or menu bar.")
        }

        Section("Time") {
            LabeledContent {
                Picker("Time format", selection: Binding(
                    get: { model.timeFormat },
                    set: model.setTimeFormat
                )) {
                    ForEach(TimeFormatPreference.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .nativeLiquidGlassTabs()
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Time format", systemImage: "clock")
            }
            .help("Choose System, 12-hour (AM/PM), or 24-hour formatting for forecast hours and local time.")
        }
    }

    @ViewBuilder
    private var weatherPane: some View {
        SettingsPageHeader(pane: .weather)

        Section("City") {
            if let city = model.city {
                LabeledContent {
                    Button("Change City…") { citySheetPresented = true }
                        .pillButton()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, alignment: .center)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(city.name)
                                .foregroundStyle(.primary)
                            if !city.region.isEmpty {
                                Text(city.region)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                LabeledContent {
                    Text(WeatherFormatting.time(model.now, zone: city.timeZone, format: model.timeFormat))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Local time", systemImage: "clock")
                }
            } else {
                LabeledContent {
                    Button("Choose City…") { citySheetPresented = true }
                        .pillButton()
                } label: {
                    SettingsRowLabel(title: "No city selected", systemImage: "globe")
                }
                .help("Use a city's current weather for your desktop. Your location is never tracked.")
            }
        }

        if let snapshot = model.snapshot {
            Section {
                LabeledContent {
                    Text(snapshot.conditionDescription)
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Conditions", systemImage: "cloud.sun")
                }

                LabeledContent {
                    Text(WeatherFormatting.temperature(snapshot.temperatureCelsius))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Temperature", systemImage: "thermometer.medium")
                }

                LabeledContent {
                    Text(WeatherFormatting.time(snapshot.observedAt, zone: model.city?.timeZone ?? .gmt, format: model.timeFormat))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Valid at", systemImage: "clock.arrow.circlepath")
                }

                if let warning = model.cacheWarning {
                    LabeledContent {
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        SettingsRowLabel(title: "Cache warning", systemImage: "exclamationmark.triangle", tint: .orange)
                    }
                }
            } header: {
                Text(model.isStale ? "Cached Weather" : "Current Weather")
            } footer: {
                Text(snapshot.effectiveProvider == .openMeteo ? "Model-derived conditions from Open-Meteo." : "Saved conditions from the previous provider.")
            }

            Section {
                if let layers = snapshot.cloudLayers, layers.isUsable(at: model.now) {
                    LabeledContent {
                        Text(layers.low.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Unknown")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        SettingsRowLabel(title: "Low", systemImage: "cloud")
                    }

                    LabeledContent {
                        Text(layers.middle.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Unknown")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        SettingsRowLabel(title: "Middle", systemImage: "cloud.fill")
                    }

                    LabeledContent {
                        Text(layers.high.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Unknown")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        SettingsRowLabel(title: "High", systemImage: "cloud.fog")
                    }
                } else {
                    Text("Layer information is unavailable or stale. Using a conservative sky without invented high clouds.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Cloud Layers")
            } footer: {
                if let layers = snapshot.cloudLayers, layers.isUsable(at: model.now) {
                    Text("Modeled layer fractions overlap. Shapes illustrate plausible conditions, not observed cloud genera.")
                }
            }
        } else if model.city != nil {
            Section("Current Weather") {
                LabeledContent {
                    HStack(spacing: 10) {
                        Text(model.isFetching ? "Updating Weather…" : (model.weatherIssue?.title ?? "Weather Unavailable"))
                            .foregroundStyle(.secondary)
                        Button("Refresh", action: model.refresh)
                            .pillButton()
                            .disabled(model.isFetching)
                    }
                } label: {
                    SettingsRowLabel(title: "Conditions", systemImage: "cloud.sun")
                }
            }
        }

        if let city = model.city {
            let solar = model.isLivePreview
                ? model.previewEnvironment.scene(at: ProcessInfo.processInfo.systemUptime).solar
                : SolarCalculator.state(at: model.now, latitude: city.latitude, longitude: city.longitude)
            Section {
                LabeledContent {
                    Text(Double(solar.moonIllumination).formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Illuminated", systemImage: "moonphase.waxing.gibbous")
                }

                LabeledContent {
                    Text("\(Int(solar.moon.altitudeDegrees.rounded()))°")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Altitude", systemImage: "arrow.up.right")
                }

                LabeledContent {
                    Text("\(Int(solar.moon.azimuthDegrees.rounded()))°")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Azimuth", systemImage: "safari")
                }
            } header: {
                Text("Moon")
            } footer: {
                Text(solar.moon.altitudeDegrees < 0 ? "Below the horizon in \(city.name)." : "Calculated for \(city.name); azimuth is measured clockwise from north.")
            }
        }

        if !model.upcomingHours.isEmpty {
            Section(model.isStale ? "Cached Forecast" : "Hourly Forecast") {
                ForEach(model.upcomingHours, id: \.date) { hour in
                    HStack(spacing: 10) {
                        Text(WeatherFormatting.time(hour.date, zone: model.city?.timeZone ?? .gmt, format: model.timeFormat))
                            .monospacedDigit()
                        Spacer()
                        Image(systemName: hour.symbolName ?? hour.kind.symbol)
                            .symbolRenderingMode(.multicolor)
                            .frame(width: 20, alignment: .center)
                            .accessibilityLabel(hour.kind.title)
                        Text(WeatherFormatting.temperature(hour.temperatureCelsius))
                            .monospacedDigit()
                            .frame(minWidth: 38, alignment: .trailing)
                        if hour.precipitationChance >= 0.1 {
                            Text(hour.precipitationChance, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .font(.caption)
                                .frame(minWidth: 32, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var playbackPane: some View {
        SettingsPageHeader(pane: .playback)

        Section("Animation & Power") {
            Toggle(isOn: Binding(
                get: { model.preferences.animationsEnabled },
                set: model.setAnimations
            )) {
                SettingsRowLabel(title: "Animate wallpapers", systemImage: "play.circle")
            }
            .help("Reduce Motion displays a still frame. Animation pauses automatically when displays sleep, your session is inactive, or a rendering window is fully occluded.")

            Toggle(isOn: Binding(
                get: { model.preferences.efficientRendering },
                set: model.setEfficientRendering
            )) {
                SettingsRowLabel(title: "Energy saver", systemImage: "leaf")
            }
            .help("Uses 15 fps, fewer particles, and lower render resolution. Battery power and Low Power Mode enable it automatically.")

            LabeledContent {
                Text(model.powerDescription)
                    .foregroundStyle(.secondary)
            } label: {
                SettingsRowLabel(title: "Rendering", systemImage: "gauge.with.needle")
            }
            .help("Current frame rate and rendering quality mode.")
        }

        Section("Visual Effects") {
            Toggle(isOn: Binding(
                get: { model.preferences.lightningEnabled ?? true },
                set: model.setLightning
            )) {
                SettingsRowLabel(title: "Lightning flashes", systemImage: "bolt")
            }
            .help("Automatically disabled with Reduce Motion, Dim Flashing Lights, or energy saving.")

            Toggle(isOn: Binding(
                get: { model.preferences.bloomEnabled ?? true },
                set: model.setBloom
            )) {
                SettingsRowLabel(title: "Bloom and lens effects", systemImage: "sun.max")
            }
            .help("Sun bloom uses a smaller eighth-resolution pass on battery instead of turning off.")
        }
    }

    @ViewBuilder
    private var skyPane: some View {
        let previewKind = model.previewKind ?? model.preferences.appliedKind
        let developmentOptions = CloudDevelopment.eligiblePreviews(for: previewKind)
        SettingsPageHeader(pane: .sky)

        Section {
            LabeledContent {
                Picker("Cloud shape", selection: $model.previewCloudGenus) {
                    Text("Automatic").tag(Optional<CloudGenus>.none)
                    ForEach(CloudGenus.eligiblePreviews(for: previewKind)) { genus in
                        Text(genus.title).tag(Optional(genus))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 210)
            } label: {
                SettingsRowLabel(title: "Cloud shape", systemImage: "cloud.sun")
            }
            .help("Compatible shapes are offered for each scene. Raised Stratocumulus replaces the former cumulus look, keeping its thickness at a higher altitude. Named shapes are illustrative previews.")

            if !developmentOptions.isEmpty {
                LabeledContent {
                    Picker("Cloud development", selection: $model.previewCloudDevelopment) {
                        Text("Standard").tag(Optional<CloudDevelopment>.none)
                        ForEach(developmentOptions) { Text($0.title).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 210)
                } label: {
                    SettingsRowLabel(title: "Cloud development", systemImage: "cloud.bolt")
                }
                .help("Adds illustrative developing towers behind the scene’s ordinary clouds. Selecting a named cloud shape returns to standard development.")
            }

            LabeledContent {
                Picker("Moon phase", selection: $model.previewMoonPhase) {
                    ForEach(PreviewMoonPhase.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 210)
            } label: {
                SettingsRowLabel(title: "Moon phase", systemImage: "moon.stars")
            }
            .help("Live weather calculates the phase automatically. This control affects previews only.")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: $model.cloudCoverageBias, in: -0.3...0.3, step: 0.01)
                        .frame(maxWidth: 190)
                    SettingsValueText(formattedSignedPercent(model.cloudCoverageBias))
                }
            } label: {
                SettingsRowLabel(title: "Coverage", systemImage: "cloud")
            }
            .help("Preview looks only — live weather uses its own data.")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: $model.cloudShade, in: 0...1, step: 0.01)
                        .frame(maxWidth: 190)
                    SettingsValueText(formattedPercent(model.cloudShade))
                }
            } label: {
                SettingsRowLabel(title: "Ceiling shading", systemImage: "shadow")
            }
            .help("Preview looks only — live weather uses its own data.")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: $model.highCloudBias, in: -1...1, step: 0.01)
                        .frame(maxWidth: 190)
                    SettingsValueText(formattedSignedPercent(model.highCloudBias))
                }
            } label: {
                SettingsRowLabel(title: "High veil", systemImage: "cloud.fog")
            }
            .help("Preview looks only — live weather uses its own data. High veils stay hidden behind opaque low clouds and fog.")
        } header: {
            Text("Preview Clouds")
        } footer: {
            Text("Preview looks only — live weather uses modeled low/mid/high layers with generic compatible shapes and calculates moon phase automatically.")
        }

        Section("Shooting Stars") {
            let meteorsEnabled = model.preferences.meteorsEnabled ?? true
            Toggle(isOn: Binding(get: { meteorsEnabled }, set: model.setMeteors)) {
                SettingsRowLabel(title: "Shooting stars", systemImage: "sparkles")
            }
            .help("Occasional meteors on clear night skies. Respects daylight, cloud cover, pause, and Reduce Motion.")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: $model.meteorSpeed, in: 0.25...2.5, step: 0.05)
                        .frame(maxWidth: 190)
                    SettingsValueText(formattedSpeed(model.meteorSpeed))
                }
            } label: {
                SettingsRowLabel(title: "Meteor speed", systemImage: "gauge.medium")
            }
            .disabled(!meteorsEnabled)
            .help("Fall speed multiplier for shooting stars.")
        }

        Section("Preview Effects") {
            Toggle(isOn: $model.previewMeteors) {
                SettingsRowLabel(title: "Meteor shower", systemImage: "wand.and.stars")
            }
            .help("Preview-only demo that switches the preview to a thin night sky. Live weather is never altered.")
        }
    }

    @ViewBuilder
    private var notchHazePane: some View {
        SettingsPageHeader(pane: .notchHaze)

        Section {
            Toggle(isOn: Binding(
                get: { model.notchHaze.enabled },
                set: { enabled in
                    var configuration = model.notchHaze
                    configuration.enabled = enabled
                    model.setNotchHaze(configuration)
                }
            )) {
                SettingsRowLabel(title: "Nighttime notch haze", systemImage: "moon.haze")
            }
            .help("Soft moonlit mist behind notch apps at night. Movement freezes with pause or Reduce Motion.")

            LabeledContent {
                Picker("Notch layout", selection: Binding(
                    get: { model.notchHaze.layout },
                    set: { layout in
                        var configuration = model.notchHaze
                        configuration.layout = layout
                        model.setNotchHaze(configuration)
                    }
                )) {
                    ForEach(NotchHazeLayout.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .nativeLiquidGlassTabs()
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Notch layout", systemImage: "macbook")
            }
            .disabled(!model.notchHaze.enabled)
            .help("Layout sizing is manual and not linked to another app's expansion state.")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: Binding(
                        get: { Double(model.notchHaze.intensity) },
                        set: { intensity in
                            var configuration = model.notchHaze
                            configuration.intensity = Float(intensity)
                            model.setNotchHaze(configuration)
                        }
                    ), in: 0...1, step: 0.05)
                    .frame(maxWidth: 190)
                    SettingsValueText(formattedPercent(Double(model.notchHaze.intensity)))
                }
            } label: {
                SettingsRowLabel(title: "Intensity", systemImage: "circle.lefthalf.filled")
            }
            .disabled(!model.notchHaze.enabled)
            .help("Controls brightness of the nighttime moonlit mist.")
        }
    }

    @ViewBuilder
    private var widgetRainEmptyPane: some View {
        SettingsPageHeader(pane: .widgetRain, dimmed: true)

        Section {
            LabeledContent {
                Button("Add Widget Area", action: addWidgetArea)
                    .pillButton()
                    .disabled(model.widgetRainAreas.count >= WidgetRainArea.maximumCount)
            } label: {
                SettingsRowLabel(title: "Widget areas", systemImage: "square.dashed")
            }
            .help("Configure up to \(WidgetRainArea.maximumCount) manual rounded areas where raindrops bounce off the top edge. No automatic detection; rain stays behind desktop widgets.")

            LabeledContent {
                Text(widgetReferenceSummary)
                    .foregroundStyle(.secondary)
            } label: {
                SettingsRowLabel(title: "Reference display", systemImage: "display")
            }
            .help("X increases rightward and Y increases downward from the top-left. Positions and sizes scale proportionally on other displays.")
        }
    }

    @ViewBuilder
    private func widgetAreaPane(index: Int) -> some View {
        let area = model.widgetRainAreas[index]
        let canAdd = model.widgetRainAreas.count < WidgetRainArea.maximumCount
        SettingsPageHeader(pane: .widgetArea(index), dimmed: !area.enabled)

        Section("Behavior") {
            Toggle(isOn: Binding(
                get: { model.widgetRainAreas.indices.contains(index) ? model.widgetRainAreas[index].enabled : false },
                set: { enabled in
                    var areas = model.widgetRainAreas
                    guard areas.indices.contains(index) else { return }
                    areas[index].enabled = enabled
                    model.setWidgetRainAreas(areas)
                }
            )) {
                SettingsRowLabel(title: "Bounce rain on this area", systemImage: "drop")
            }
            .help("Middle and foreground raindrops splash on the rounded top edge. Rain effects remain behind desktop widgets.")

            Toggle(isOn: $model.showsWidgetGuide) {
                SettingsRowLabel(title: "Show placement outline", systemImage: "viewfinder")
            }
            .help("Apply a wallpaper and use outlines to align each area. Outlines hide automatically when Settings closes.")
        }

        Section("Position & Size") {
            widgetNumberInput(
                "X (px)",
                systemImage: "arrow.right.to.line",
                index: index,
                \.x,
                range: 0...widgetPixelWidth,
                scale: widgetPixelWidth,
                help: "Horizontal offset from the left edge of \(widgetReferenceScreenName). X increases rightward."
            )
            widgetNumberInput(
                "Y (px)",
                systemImage: "arrow.down.to.line",
                index: index,
                \.y,
                range: 0...widgetPixelHeight,
                scale: widgetPixelHeight,
                help: "Vertical offset from the top edge of \(widgetReferenceScreenName). Y increases downward."
            )
            widgetNumberInput(
                "Width (px)",
                systemImage: "arrow.left.and.right",
                index: index,
                \.width,
                range: (widgetPixelWidth * 0.02)...widgetPixelWidth,
                scale: widgetPixelWidth,
                help: "Area width in backing pixels on \(widgetReferenceScreenName). Scales proportionally on other displays."
            )
            widgetNumberInput(
                "Height (px)",
                systemImage: "arrow.up.and.down",
                index: index,
                \.height,
                range: (widgetPixelHeight * 0.02)...widgetPixelHeight,
                scale: widgetPixelHeight,
                help: "Area height in backing pixels on \(widgetReferenceScreenName). Scales proportionally on other displays."
            )
            widgetNumberInput(
                "Corner radius (px)",
                systemImage: "rectangle.roundedtop",
                index: index,
                \.cornerRadius,
                range: 0...(100 * widgetPixelScale),
                scale: widgetPixelScale,
                help: "Rounded top-edge corner radius, stored in logical screen points."
            )

            LabeledContent {
                Text(widgetReferenceSummary)
                    .foregroundStyle(.secondary)
            } label: {
                SettingsRowLabel(title: "Reference display", systemImage: "display")
            }
            .help("Up to \(WidgetRainArea.maximumCount) manual areas shared across displays. Layouts scale proportionally on other displays.")
        }

        Section("Widget Areas") {
            LabeledContent {
                Button("Add Widget Area", action: addWidgetArea)
                    .pillButton()
                    .disabled(!canAdd)
            } label: {
                SettingsRowLabel(title: "New area", systemImage: "plus.square")
            }
            .help("Add another widget rain area (up to \(WidgetRainArea.maximumCount)).")

            LabeledContent {
                Button("Duplicate") { duplicateWidgetArea(at: index) }
                    .pillButton()
                    .disabled(!canAdd)
            } label: {
                SettingsRowLabel(title: "Duplicate area", systemImage: "plus.square.on.square")
            }
            .help("Create a slightly offset copy of Widget \(index + 1).")

            LabeledContent {
                Button("Remove Widget \(index + 1)", role: .destructive) {
                    removeWidgetArea(at: index)
                }
                .pillButton()
            } label: {
                SettingsRowLabel(title: "Remove area", systemImage: "trash")
            }

            if model.widgetRainAreas.count > 1 {
                LabeledContent {
                    Button("Remove All", role: .destructive, action: removeAllWidgetAreas)
                        .pillButton()
                } label: {
                    SettingsRowLabel(title: "Remove all areas", systemImage: "trash.slash")
                }
            }
        }
    }

    @ViewBuilder
    private var aboutPane: some View {
        SettingsPageHeader(pane: .about)

        Section {
            HStack(spacing: 12) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 36, height: 36)
                        .accessibilityHidden(true)
                }
                Text("Weather Wallpaper")
                    .font(.headline)
                Spacer()
                Text(appVersionDescription)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }

        Section {
            let provider = model.snapshot?.effectiveProvider ?? .openMeteo
            LabeledContent {
                HStack(spacing: 6) {
                    Link(provider.name, destination: provider.attributionURL)
                    Text("·").foregroundStyle(.tertiary)
                    Link(
                        provider == .openMeteo ? "CC BY 4.0" : "Data Sources",
                        destination: provider == .openMeteo
                            ? URL(string: "https://creativecommons.org/licenses/by/4.0/")!
                            : provider.attributionURL
                    )
                }
            } label: {
                SettingsRowLabel(title: "Weather data", systemImage: "cloud")
            }

            LabeledContent {
                Link("NASA / LROC", destination: URL(string: "https://svs.gsfc.nasa.gov/4720/")!)
            } label: {
                SettingsRowLabel(title: "Moon imagery", systemImage: "moon.circle")
            }
        } header: {
            Text("Sources")
        } footer: {
            Text("Lunar phase, orientation and position are calculated for the selected city. Preview scenes are illustrative.")
        }

        Section {
            LabeledContent {
                Button("Open Diagnostics…") {
                    diagnosticsPresented = true
                }
                .pillButton()
            } label: {
                SettingsRowLabel(title: "Weather Diagnostics", systemImage: "doc.text.magnifyingglass")
            }
            .help("Inspect weather provider details and copy diagnostic information.")

            LabeledContent {
                Button("Quit Weather Wallpaper", role: .destructive) {
                    NSApp.terminate(nil)
                }
                .pillButton()
            } label: {
                SettingsRowLabel(title: "Quit", systemImage: "power")
            }
            .help("Stop Weather Wallpaper and restore your original macOS desktop.")
        }
    }

    private func widgetNumberInput(
        _ title: String,
        systemImage: String,
        index: Int,
        _ key: WritableKeyPath<WidgetRainArea, Float>,
        range: ClosedRange<Double>,
        scale: Double,
        help: String
    ) -> some View {
        // Capture the area index so a pending text-field commit cannot edit another
        // widget when selection changes. Recreate field state on selection or scale changes.
        let value = Binding<Double>(
            get: {
                let areas = model.widgetRainAreas
                return areas.indices.contains(index) ? Double(areas[index][keyPath: key]) * scale : range.lowerBound
            },
            set: { newValue in
                var areas = model.widgetRainAreas
                guard newValue.isFinite, areas.indices.contains(index) else { return }
                areas[index][keyPath: key] = Float(min(range.upperBound, max(range.lowerBound, newValue)) / scale)
                model.setWidgetRainAreas(areas)
            }
        )
        return LabeledContent {
            HStack(spacing: 6) {
                TextField(title, value: value, format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                Stepper(title, value: value, in: range, step: 1)
                    .labelsHidden()
                    .fixedSize()
            }
        } label: {
            SettingsRowLabel(title: title, systemImage: systemImage)
        }
        .help(help)
        .id("\(index)-\(title)-\(scale)")
    }

    // MARK: - Widget Actions

    private func addWidgetArea() {
        var areas = model.widgetRainAreas
        guard areas.count < WidgetRainArea.maximumCount else { return }
        let previousCount = areas.count
        var area = WidgetRainArea()
        area.enabled = true
        areas.append(area)
        model.setWidgetRainAreas(areas)
        model.showsWidgetGuide = true
        history.didAddWidgetArea(at: areas.count - 1, previousCount: previousCount)
    }

    private func duplicateWidgetArea(at index: Int) {
        var areas = model.widgetRainAreas
        guard areas.indices.contains(index), areas.count < WidgetRainArea.maximumCount else { return }
        let previousCount = areas.count
        var copy = areas[index]
        copy.x += 0.03
        copy.y += 0.03
        areas.append(copy.sanitized)
        model.setWidgetRainAreas(areas)
        history.didAddWidgetArea(at: areas.count - 1, previousCount: previousCount)
    }

    private func removeWidgetArea(at index: Int) {
        var areas = model.widgetRainAreas
        guard areas.indices.contains(index) else { return }
        areas.remove(at: index)
        model.setWidgetRainAreas(areas)
        if areas.isEmpty { model.showsWidgetGuide = false }
        history.didRemoveWidgetArea(at: index, remainingCount: areas.count)
    }

    private func removeAllWidgetAreas() {
        guard !model.widgetRainAreas.isEmpty else { return }
        model.setWidgetRainAreas([])
        model.showsWidgetGuide = false
        history.didRemoveAllWidgetAreas()
    }

    // MARK: - Formatting & Display Helpers

    private var appVersionDescription: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    private func formattedPercent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func formattedSignedPercent(_ value: Double) -> String {
        let rounded = Int((value * 100).rounded())
        return rounded > 0 ? "+\(rounded)%" : "\(rounded)%"
    }

    private func formattedSpeed(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(2))))×"
    }

    // Use one stable reference display, not whichever screen currently hosts
    // Settings. Storage stays normalized, and radius stays in logical points.
    private var widgetReferenceScreen: NSScreen? { NSScreen.screens.first }
    private var widgetReferenceScreenName: String { widgetReferenceScreen?.localizedName ?? "the primary display" }
    private var widgetPixelScale: Double { Double(widgetReferenceScreen?.backingScaleFactor ?? 1) }
    private var widgetPixelWidth: Double { Double(widgetReferenceScreen?.frame.width ?? 1920) * widgetPixelScale }
    private var widgetPixelHeight: Double { Double(widgetReferenceScreen?.frame.height ?? 1080) * widgetPixelScale }
    private var widgetReferenceSummary: String {
        "\(widgetReferenceScreen?.localizedName ?? "Primary display") (\(Int(widgetPixelWidth)) × \(Int(widgetPixelHeight)) px)"
    }
}
