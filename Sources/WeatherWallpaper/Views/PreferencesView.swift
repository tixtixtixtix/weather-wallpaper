import AppKit
import ServiceManagement
import SwiftUI
import WeatherCore

struct PreferencesView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var history = SettingsNavigationHistory(initial: .general)
    @State private var citySheetPresented = false
    @State private var diagnosticsPresented = false
    @State private var widgetDetectionStatus: String?
    @State private var widgetDetectionDismissTask: Task<Void, Never>?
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
            if let requested = SettingsWindowCoordinator.shared.consumeRequestedPane() {
                history.navigate(to: requested)
            }
            model.refreshLoginItemStatus()
            focusSidebar()
        }
        .onChange(of: SettingsWindowCoordinator.shared.requestedPane) { _, requested in
            guard let requested = SettingsWindowCoordinator.shared.consumeRequestedPane() ?? requested else { return }
            history.navigate(to: requested)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  SettingsWindowCoordinator.shared.isSettingsWindow(window) else { return }
            model.refreshLoginItemStatus()
        }
        .onChange(of: model.widgetRainAreas.count) { _, newCount in
            history.reconcile(widgetAreaCount: newCount)
        }
        .onDisappear {
            model.showsWidgetGuide = false
            widgetDetectionDismissTask?.cancel()
            widgetDetectionDismissTask = nil
        }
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
                SettingsSidebarRow(pane: .desktopWidget, dimmed: !model.desktopWidgetEnabled)
                    .tag(SettingsPane.desktopWidget)
            }
            Section("Widget Rain") {
                if model.widgetRainAreas.isEmpty {
                    SettingsSidebarRow(pane: .widgetRain, dimmed: true)
                        .tag(SettingsPane.widgetRain)
                } else {
                    ForEach(Array(model.widgetRainAreas.enumerated()), id: \.offset) { index, area in
                        SettingsSidebarRow(pane: .widgetArea(index), dimmed: !area.enabled)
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
                GeneralSettingsPane(model: model, onOpenDesktopWidget: { history.navigate(to: .desktopWidget) })
            case .weather:
                WeatherSettingsPane(model: model, citySheetPresented: $citySheetPresented)
            case .playback:
                PlaybackSettingsPane(model: model)
            case .sky:
                SkySettingsPane(model: model)
            case .notchHaze:
                NotchHazeSettingsPane(model: model)
            case .desktopWidget:
                DesktopWidgetSettingsPane(model: model)
            case .widgetRain:
                WidgetRainEmptyPane(
                    model: model,
                    detectionStatus: widgetDetectionStatus,
                    onArrangeOnDesktop: { arrangeWidgetsOnDesktop(initialSelection: nil) },
                    onDetectWidgets: detectDesktopWidgets,
                    onAddWidgetPreset: addWidgetPreset,
                    onAddDrawnArea: addDrawnWidgetArea
                )
            case let .widgetArea(index):
                if model.widgetRainAreas.indices.contains(index) {
                    WidgetAreaSettingsPane(
                        model: model,
                        index: index,
                        detectionStatus: widgetDetectionStatus,
                        onSelectWidgetArea: selectWidgetArea,
                        onArrangeOnDesktop: { arrangeWidgetsOnDesktop(initialSelection: index) },
                        onDetectWidgets: detectDesktopWidgets,
                        onAddWidgetPreset: addWidgetPreset,
                        onAddDrawnArea: addDrawnWidgetArea,
                        onAddWidgetArea: addWidgetArea,
                        onDuplicateWidgetArea: duplicateWidgetArea,
                        onRemoveWidgetArea: removeWidgetArea,
                        onRemoveAllWidgetAreas: removeAllWidgetAreas
                    )
                } else {
                    WidgetRainEmptyPane(
                        model: model,
                        detectionStatus: widgetDetectionStatus,
                        onArrangeOnDesktop: { arrangeWidgetsOnDesktop(initialSelection: nil) },
                        onDetectWidgets: detectDesktopWidgets,
                        onAddWidgetPreset: addWidgetPreset,
                        onAddDrawnArea: addDrawnWidgetArea
                    )
                }
            case .about:
                AboutSettingsPane(model: model, diagnosticsPresented: $diagnosticsPresented)
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .buttonBorderShape(.capsule)
        .contentMargins(.top, 8, for: .scrollContent)
        .id(history.current)
    }

    // MARK: - Widget Actions

    private func arrangeWidgetsOnDesktop(initialSelection: Int?) {
        WidgetDesktopOverlayController.shared.present(
            model: model,
            initialSelection: initialSelection
        ) { selectedIndex in
            history.reconcile(widgetAreaCount: model.widgetRainAreas.count)
            if let selectedIndex, model.widgetRainAreas.indices.contains(selectedIndex) {
                history.navigate(to: .widgetArea(selectedIndex))
            }
        }
    }

    private func detectDesktopWidgets(replaceExisting: Bool) {
        let result = model.detectDesktopWidgets()
        guard !result.areas.isEmpty else {
            showWidgetDetectionStatus("No macOS desktop widgets found on \(result.sourceDisplayName). Use Arrange on Desktop to draw areas.")
            return
        }

        let previousCount = model.widgetRainAreas.count
        if previousCount == 0 || replaceExisting {
            model.setWidgetRainAreas(result.areas)
            history.reconcile(widgetAreaCount: result.areas.count)
            if !result.areas.isEmpty {
                history.navigate(to: .widgetArea(0))
            }
            let noun = result.areas.count == 1 ? "widget" : "widgets"
            if result.usedFallbackDisplay {
                showWidgetDetectionStatus("Detected \(result.areas.count) desktop \(noun) from \(result.sourceDisplayName).")
            } else {
                showWidgetDetectionStatus("Detected \(result.areas.count) desktop \(noun).")
            }
            return
        }

        let merged = DesktopWidgetDetector.merging(detected: result.areas, into: model.widgetRainAreas)
        if merged.addedCount > 0 {
            let firstNewIndex = previousCount
            model.setWidgetRainAreas(merged.areas)
            history.didAddWidgetArea(at: min(firstNewIndex, merged.areas.count - 1), previousCount: previousCount)
            let noun = merged.addedCount == 1 ? "widget" : "widgets"
            showWidgetDetectionStatus("Added \(merged.addedCount) new desktop \(noun).")
        } else {
            showWidgetDetectionStatus("All \(result.areas.count) desktop widgets are already mapped.")
        }
    }

    private func showWidgetDetectionStatus(_ message: String) {
        widgetDetectionStatus = message
        widgetDetectionDismissTask?.cancel()
        widgetDetectionDismissTask = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            await MainActor.run { widgetDetectionStatus = nil }
        }
    }

    private func selectWidgetArea(at index: Int) {
        guard model.widgetRainAreas.indices.contains(index) else { return }
        history.navigate(to: .widgetArea(index))
    }

    private func addWidgetPreset(_ preset: WidgetPresetSize) {
        var areas = model.widgetRainAreas
        guard areas.count < WidgetRainArea.maximumCount else { return }
        let previousCount = areas.count
        let area = WidgetAreaEditorGeometry.placePreset(
            preset,
            avoiding: areas,
            in: model.referenceWidgetCanvasMetrics
        )
        areas.append(area)
        model.setWidgetRainAreas(areas)
        model.showsWidgetGuide = true
        history.didAddWidgetArea(at: areas.count - 1, previousCount: previousCount)
    }

    private func addDrawnWidgetArea(_ area: WidgetRainArea) {
        var areas = model.widgetRainAreas
        guard areas.count < WidgetRainArea.maximumCount else { return }
        let previousCount = areas.count
        areas.append(area.sanitized)
        model.setWidgetRainAreas(areas)
        model.showsWidgetGuide = true
        history.didAddWidgetArea(at: areas.count - 1, previousCount: previousCount)
    }

    private func addWidgetArea() {
        addWidgetPreset(.small)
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
}

// MARK: - Scoped Settings Panes

private enum SettingsFormatting {
    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    static func signedPercent(_ value: Double) -> String {
        let rounded = Int((value * 100).rounded())
        return rounded > 0 ? "+\(rounded)%" : "\(rounded)%"
    }

    static func speed(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(2))))×"
    }

    static let appVersionDescription: String = {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Version \(short) (\(build))"
    }()
}

private struct GeneralSettingsPane: View {
    let model: AppModel
    var onOpenDesktopWidget: () -> Void = {}

    var body: some View {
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

            LabeledContent {
                Picker("Menu bar style", selection: Binding(
                    get: { model.menuBarStyle },
                    set: model.setMenuBarStyle
                )) {
                    ForEach(MenuBarStylePreference.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .nativeLiquidGlassTabs()
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Menu bar style", systemImage: "menubar.rectangle")
            }
            .help("Choose between the compact horizontal capsule or the Control Center-style popover for the menu bar quick peek.")

            Toggle(isOn: Binding(get: { model.openOnHover }, set: model.setOpenOnHover)) {
                SettingsRowLabel(title: "Open on Hover", systemImage: "cursorarrow.motionlines")
            }
            .help("Open the menu-bar weather preview when moving the pointer over the weather item.")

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

        Section("App Icon") {
            Toggle(isOn: Binding(
                get: { model.dynamicIconEnabled },
                set: model.setDynamicIconEnabled
            )) {
                SettingsRowLabel(title: "Dynamic icon", systemImage: "cloud.sun")
            }
            .disabled(model.isDynamicIconOverriddenByPreview)
            .help(model.isDynamicIconOverriddenByPreview
                  ? "Disabled while a preview scene is applied. Apply Live Weather or remove the wallpaper to re-enable."
                  : "Automatically update the app icon to match the current weather and time of day. Icons switch discretely without live animation.")

            if model.dynamicIconEnabled {
                HStack(spacing: 12) {
                    AppIconPreviewImage(key: model.activeAppIconKey, size: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.black.opacity(0.001))
                                .shadow(color: .black.opacity(0.24), radius: 5, y: 2)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Current icon")
                            .font(.subheadline.weight(.medium))
                        Text(model.dynamicIconStatusDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5),
                    spacing: 10
                ) {
                    ForEach(StaticAppIcon.allCases) { icon in
                        AppIconChoiceButton(
                            icon: icon,
                            isSelected: model.staticAppIcon == icon
                        ) {
                            model.setStaticAppIcon(icon)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.dynamicIconEnabled)
        .animation(.easeInOut(duration: 0.18), value: model.isDynamicIconOverriddenByPreview)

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

            LabeledContent {
                HStack(spacing: 10) {
                    Text(model.desktopWidgetEnabled
                         ? "\(model.desktopWidgetConfiguration.size.title) · \(model.desktopWidgetConfiguration.theme.title)"
                         : "Off")
                        .foregroundStyle(.secondary)
                    Button("Customize…", action: onOpenDesktopWidget)
                        .pillButton()
                        .controlSize(.small)
                }
            } label: {
                SettingsRowLabel(title: "Desktop widget", systemImage: "macwindow.on.rectangle")
            }
            .help("Configure the floating desktop weather widget’s theme, size, snapping, and privacy dust redaction.")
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
}

private struct WeatherSettingsPane: View {
    let model: AppModel
    @Binding var citySheetPresented: Bool

    var body: some View {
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
            Section(model.isStale ? "Cached Weather" : "Current Weather") {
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
            }

            Section("Cloud Layers") {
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
                    Text("Unavailable")
                        .foregroundStyle(.secondary)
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
            Section("Moon") {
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
            }
        }
    }
}

private struct PlaybackSettingsPane: View {
    let model: AppModel

    var body: some View {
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
}

private struct SkySettingsPane: View {
    @Bindable var model: AppModel

    var body: some View {
        let previewKind = model.previewKind ?? model.preferences.appliedKind
        let developmentOptions = CloudDevelopment.eligiblePreviews(for: previewKind)
        SettingsPageHeader(pane: .sky)

        Section("Preview Clouds") {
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
                    SettingsValueText(SettingsFormatting.signedPercent(model.cloudCoverageBias))
                }
            } label: {
                SettingsRowLabel(title: "Coverage", systemImage: "cloud")
            }
            .help("Preview looks only. Live weather uses its own data.")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: $model.cloudShade, in: 0...1, step: 0.01)
                        .frame(maxWidth: 190)
                    SettingsValueText(SettingsFormatting.percent(model.cloudShade))
                }
            } label: {
                SettingsRowLabel(title: "Ceiling shading", systemImage: "shadow")
            }
            .help("Preview looks only. Live weather uses its own data.")

            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: $model.highCloudBias, in: -1...1, step: 0.01)
                        .frame(maxWidth: 190)
                    SettingsValueText(SettingsFormatting.signedPercent(model.highCloudBias))
                }
            } label: {
                SettingsRowLabel(title: "High veil", systemImage: "cloud.fog")
            }
            .help("Preview looks only. Live weather uses its own data. High veils stay hidden behind opaque low clouds and fog.")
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
                    SettingsValueText(SettingsFormatting.speed(model.meteorSpeed))
                }
            } label: {
                SettingsRowLabel(title: "Meteor speed", systemImage: "gauge.medium")
            }
            .disabled(!meteorsEnabled)
            .help("Fall speed multiplier for shooting stars.")
        }
    }
}

private struct NotchHazeSettingsPane: View {
    let model: AppModel

    var body: some View {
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
                    SettingsValueText(SettingsFormatting.percent(Double(model.notchHaze.intensity)))
                }
            } label: {
                SettingsRowLabel(title: "Intensity", systemImage: "circle.lefthalf.filled")
            }
            .disabled(!model.notchHaze.enabled)
            .help("Controls brightness of the nighttime moonlit mist.")
        }
    }
}

private struct DesktopWidgetSettingsPane: View {
    let model: AppModel
    @Environment(\.controlActiveState) private var controlActiveState

    private var config: DesktopWidgetConfiguration { model.desktopWidgetConfiguration }

    private func update(_ mutate: (inout DesktopWidgetConfiguration) -> Void, immediate: Bool = true) {
        var next = config
        mutate(&next)
        model.setDesktopWidgetConfiguration(next, immediateSave: immediate)
    }

    private var resolvedAppearance: ResolvedWidgetAppearance {
        let previewBackdrop = model.desktopWidgetState.data.isDaylight
            ? WidgetRGBColor(red: 0.28, green: 0.48, blue: 0.72)
            : WidgetRGBColor(red: 0.11, green: 0.16, blue: 0.29)
        return ResolvedWidgetAppearance.resolve(
            configuration: config,
            system: model.systemWidgetAppearance,
            isHovered: false,
            backdropColor: previewBackdrop
        )
    }

    private var showsClearTonePicker: Bool {
        switch config.theme {
        case .clear, .tinted:
            return true
        case .matchSystem:
            switch model.systemWidgetAppearance.detectedStyle {
            case .clear, .tinted: return true
            case .standard, .dark: return false
            }
        case .weather, .dark, .darkTinted:
            return false
        }
    }

    private var showsTintControls: Bool {
        if config.theme == .tinted || config.theme == .darkTinted { return true }
        if config.theme == .matchSystem, case .tinted = model.systemWidgetAppearance.detectedStyle {
            return true
        }
        return false
    }

    private var showsIntensitySlider: Bool {
        switch resolvedAppearance.surfaceMode {
        case .weather, .dark:
            return true
        case .tinted:
            return true
        case .clear:
            return false
        }
    }

    private var customTintColorBinding: Binding<Color> {
        Binding(
            get: { config.customTintColor.swiftUIColor },
            set: { newColor in
                let nsColor = NSColor(newColor)
                if let rgb = WidgetRGBColor(nsColor: nsColor) {
                    update({
                        $0.useSystemTintColor = false
                        $0.customTintColor = rgb
                    }, immediate: false)
                }
            }
        )
    }

    var body: some View {
        SettingsPageHeader(pane: .desktopWidget, dimmed: !config.enabled)

        Section {
            livePreviewCard
        }

        Section("Widget & Placement") {
            Toggle(isOn: Binding(
                get: { config.enabled },
                set: { enabled in update { $0.enabled = enabled } }
            )) {
                SettingsRowLabel(title: "Show desktop widget", systemImage: "macwindow.on.rectangle")
            }
            .help("Display the floating weather widget on your desktop.")

            LabeledContent {
                Picker("Size", selection: Binding(
                    get: { config.size },
                    set: { size in update { $0.size = size } }
                )) {
                    ForEach(DesktopWidgetSize.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .nativeLiquidGlassTabs()
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Size", systemImage: "aspectratio")
            }
            .disabled(!config.enabled)
            .help("Matches standard macOS desktop widget dimensions (\(config.size.dimensionLabel) pt).")

            Toggle(isOn: Binding(
                get: { config.floatOnTop },
                set: { value in update { $0.floatOnTop = value } }
            )) {
                SettingsRowLabel(title: "Float on top", systemImage: "pin")
            }
            .disabled(!config.enabled)
            .help("Keep the widget above normal app windows. When off, it sits on the desktop behind app windows like native macOS widgets.")

            Toggle(isOn: Binding(
                get: { config.snapToGrid },
                set: { value in update { $0.snapToGrid = value } }
            )) {
                SettingsRowLabel(title: "Snap to grid & widgets", systemImage: "grid")
            }
            .disabled(!config.enabled || config.lockPosition)
            .help("Magnetically align with screen margins, the desktop widget grid, and native macOS widgets while dragging. Hold Option (⌥) while dragging to bypass temporarily.")

            Toggle(isOn: Binding(
                get: { config.lockPosition },
                set: { value in update { $0.lockPosition = value } }
            )) {
                SettingsRowLabel(title: "Lock position", systemImage: "lock")
            }
            .disabled(!config.enabled)
            .help("Prevent accidental dragging once the widget is placed where you want it.")

            Toggle(isOn: Binding(
                get: { config.includeInWidgetRain },
                set: { value in update { $0.includeInWidgetRain = value } }
            )) {
                SettingsRowLabel(title: "Splash rain on this widget", systemImage: "cloud.rain")
            }
            .disabled(!config.enabled)
            .help("Automatically feed this widget’s position into the live wallpaper’s Widget Rain effect.")

            LabeledContent {
                Button("Reset Position", action: model.resetDesktopWidgetPosition)
                    .pillButton()
                    .controlSize(.small)
            } label: {
                SettingsRowLabel(title: "Position", systemImage: "arrow.counterclockwise")
            }
            .disabled(!config.enabled)
            .help("Move the widget back to the default top-right desktop slot.")
        }

        Section("Appearance") {
            LabeledContent {
                Picker("Theme", selection: Binding(
                    get: { config.theme },
                    set: { theme in update { $0.theme = theme } }
                )) {
                    ForEach(DesktopWidgetThemePreference.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Widget theme", systemImage: "paintbrush")
            }
            .disabled(!config.enabled)
            .help(config.theme == .matchSystem
                  ? "Following macOS System Settings → Appearance (\(model.systemWidgetAppearance.detectedStyle.summaryTitle))."
                  : "Override macOS’s system widget style with Default, Dark, Clear Liquid Glass, Tinted, or Dark Tinted glass.")

            if showsClearTonePicker {
                LabeledContent {
                    Picker("Glass tone", selection: Binding(
                        get: { config.clearTone },
                        set: { tone in update { $0.clearTone = tone } }
                    )) {
                        ForEach(DesktopWidgetClearTone.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .nativeLiquidGlassTabs()
                    .fixedSize()
                } label: {
                    SettingsRowLabel(title: "Glass tone", systemImage: "circle.lefthalf.filled")
                }
                .disabled(!config.enabled)
                .help("Choose Light, Dark, or Automatic for Clear and Tinted glass styles.")
            }

            if showsTintControls {
                Toggle(isOn: Binding(
                    get: { config.useSystemTintColor },
                    set: { value in update { $0.useSystemTintColor = value } }
                )) {
                    SettingsRowLabel(title: "Use macOS tint color", systemImage: "eyedropper")
                }
                .disabled(!config.enabled)
                .help("Follow your chosen macOS accent or icon tint color from System Settings.")

                if !config.useSystemTintColor {
                    LabeledContent {
                        ColorPicker("Tint color", selection: customTintColorBinding, supportsOpacity: false)
                            .labelsHidden()
                    } label: {
                        SettingsRowLabel(title: "Custom tint", systemImage: "paintbrush")
                    }
                    .padding(.leading, 18)
                    .disabled(!config.enabled)
                }
            }

            LabeledContent {
                Picker("Dim when inactive", selection: Binding(
                    get: { config.dimmingMode },
                    set: { mode in update { $0.dimmingMode = mode } }
                )) {
                    ForEach(DesktopWidgetDimmingMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .nativeLiquidGlassTabs()
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Dim on desktop", systemImage: "moon.stars")
            }
            .disabled(!config.enabled)
            .help("Matches macOS’s ‘Dim widgets on desktop’ behavior by softening colors to monochrome when another app is active.")

            LabeledContent {
                Picker("Weather icons", selection: Binding(
                    get: { config.iconStyle },
                    set: { style in update { $0.iconStyle = style } }
                )) {
                    ForEach(DesktopWidgetIconStyle.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .nativeLiquidGlassTabs()
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Weather icons", systemImage: "sun.max")
            }
            .disabled(!config.enabled)
            .help("Auto uses multicolor symbols on Default/Dark themes and monochrome symbols on Clear/Tinted glass.")

            if showsIntensitySlider {
                LabeledContent {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { config.tintIntensity },
                                set: { value in update({ $0.tintIntensity = value }, immediate: false) }
                            ),
                            in: 0.25...1.0,
                            step: 0.05
                        )
                        .frame(maxWidth: 180)
                        SettingsValueText(SettingsFormatting.percent(config.tintIntensity))
                    }
                } label: {
                    SettingsRowLabel(title: "Surface tint", systemImage: "slider.horizontal.3")
                }
                .disabled(!config.enabled)
                .help("Adjust how much weather or tint color blends over the desktop glass.")
            }
        }
        .animation(.easeInOut(duration: 0.18), value: config.theme)
        .animation(.easeInOut(duration: 0.18), value: config.useSystemTintColor)

        Section("Privacy & Dust Redaction") {
            Toggle(isOn: Binding(
                get: { config.anonymizeLocation },
                set: { value in update { $0.anonymizeLocation = value } }
            )) {
                SettingsRowLabel(title: "Anonymize location", systemImage: "eye.slash")
            }
            .disabled(!config.enabled)
            .help("Replaces the city name with live dust particles without rendering text underneath. Turning this off reassembles each letter in reading order (LTR or RTL).")

            if config.anonymizeLocation {
                Toggle(isOn: Binding(
                    get: { config.revealLocationOnHover },
                    set: { value in update { $0.revealLocationOnHover = value } }
                )) {
                    SettingsRowLabel(title: "Peek on hover", systemImage: "cursorarrow.motionlines")
                }
                .padding(.leading, 18)
                .disabled(!config.enabled)
                .help("Reassemble and reveal the city name while pointing at the widget, returning to dust when you move away.")

                LabeledContent {
                    Picker("Dust density", selection: Binding(
                        get: { config.dustDensity },
                        set: { density in update { $0.dustDensity = density } }
                    )) {
                        ForEach(DesktopWidgetDustDensity.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .nativeLiquidGlassTabs()
                    .fixedSize()
                } label: {
                    SettingsRowLabel(title: "Dust density", systemImage: "sparkles")
                }
                .padding(.leading, 18)
                .disabled(!config.enabled)
            }

            Toggle(isOn: Binding(
                get: { config.hideFromScreenCapture },
                set: { value in update { $0.hideFromScreenCapture = value } }
            )) {
                SettingsRowLabel(title: "Hide from screen capture", systemImage: "video.slash")
            }
            .disabled(!config.enabled)
            .help("Excludes the widget window from screenshots and screen recordings entirely.")
        }
        .animation(.easeInOut(duration: 0.18), value: config.anonymizeLocation)

        Section("Data & Interaction") {
            LabeledContent {
                Picker("Temperature units", selection: Binding(
                    get: { config.temperatureUnit },
                    set: { unit in update { $0.temperatureUnit = unit } }
                )) {
                    ForEach(DesktopWidgetTemperatureUnit.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .nativeLiquidGlassTabs()
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Temperature units", systemImage: "thermometer.medium")
            }
            .disabled(!config.enabled)

            LabeledContent {
                Picker("Double-click", selection: Binding(
                    get: { config.doubleClickAction },
                    set: { action in update { $0.doubleClickAction = action } }
                )) {
                    ForEach(DesktopWidgetDoubleClickAction.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            } label: {
                SettingsRowLabel(title: "Double-click action", systemImage: "hand.tap")
            }
            .disabled(!config.enabled)
        }
    }

    private var livePreviewCard: some View {
        let previewData = model.desktopWidgetState.data
        let scale: CGFloat = config.size == .large ? 0.68 : 1.0
        let cardSize = config.size.cardSize
        let scaledHeight = cardSize.height * scale

        return VStack(spacing: 10) {
            ZStack {
                LinearGradient(
                    colors: previewData.isDaylight
                        ? [Color(red: 0.16, green: 0.34, blue: 0.62), Color(red: 0.42, green: 0.61, blue: 0.80)]
                        : [Color(red: 0.06, green: 0.09, blue: 0.20), Color(red: 0.16, green: 0.22, blue: 0.38)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Soft atmospheric glow behind the widget so Clear/Tinted Liquid Glass reads vividly.
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 0.98, green: 0.86, blue: 0.62).opacity(previewData.isDaylight ? 0.38 : 0.16),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 8,
                            endRadius: 110
                        )
                    )
                    .frame(width: 220, height: 220)
                    .offset(x: -70, y: -44)

                WeatherWidgetView(
                    data: previewData,
                    anonymizeLocation: config.anonymizeLocation,
                    dustCadence: (controlActiveState != .key || model.isReduceMotion)
                        ? .paused
                        : (model.isLowPower ? .throttled(fps: 10) : .active(fps: 30)),
                    size: config.size,
                    appearance: resolvedAppearance,
                    dustDensity: config.dustDensity,
                    temperatureUnit: config.temperatureUnit,
                    timeFormat: model.timeFormat,
                    isRefreshing: model.isFetching,
                    reduceMotion: model.isReduceMotion,
                    hostedInNativeGlass: false
                )
                .scaleEffect(scale)
                .frame(width: cardSize.width * scale, height: scaledHeight)
                .opacity(config.enabled ? 1.0 : 0.45)
            }
            .frame(maxWidth: .infinity)
            .frame(height: max(196, scaledHeight + 36))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            HStack {
                Text(config.theme == .matchSystem
                     ? "Matching macOS: \(model.systemWidgetAppearance.detectedStyle.summaryTitle)"
                     : "\(config.size.title) · \(config.theme.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(config.anonymizeLocation ? "Reveal Location" : "Anonymize Location") {
                    update { $0.anonymizeLocation.toggle() }
                }
                .pillButton()
                .controlSize(.small)
                .disabled(!config.enabled)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct WidgetRainEmptyPane: View {
    let model: AppModel
    let detectionStatus: String?
    let onArrangeOnDesktop: () -> Void
    let onDetectWidgets: (_ replaceExisting: Bool) -> Void
    let onAddWidgetPreset: (WidgetPresetSize) -> Void
    let onAddDrawnArea: (WidgetRainArea) -> Void

    var body: some View {
        SettingsPageHeader(pane: .widgetRain, dimmed: true)

        Section("Visual Layout") {
            VStack(alignment: .leading, spacing: 12) {
                WidgetLayoutCanvasView(
                    areas: model.widgetRainAreas,
                    selectedIndex: nil,
                    metrics: model.referenceWidgetCanvasMetrics,
                    onSelectArea: { _ in },
                    onUpdateAreas: { model.setWidgetRainAreas($0) },
                    onAddDrawnArea: onAddDrawnArea
                )

                WidgetLayoutQuickActionsBar(
                    areaCount: model.widgetRainAreas.count,
                    canAdd: model.widgetRainAreas.count < WidgetRainArea.maximumCount,
                    statusMessage: detectionStatus,
                    onArrangeOnDesktop: onArrangeOnDesktop,
                    onDetectWidgets: onDetectWidgets,
                    onAddPreset: onAddWidgetPreset
                )
            }
            .padding(.vertical, 4)
            .help("Detect native macOS desktop widgets automatically, or drag and draw up to \(WidgetRainArea.maximumCount) rounded areas where raindrops splash off the top edge.")
        }

        Section {
            LabeledContent {
                Text(model.referenceScreenSummary)
                    .foregroundStyle(.secondary)
            } label: {
                SettingsRowLabel(title: "Reference display", systemImage: "display")
            }
            .help("X increases rightward and Y increases downward from the top-left. Positions and sizes scale proportionally on other displays.")
        }
    }
}

private struct WidgetAreaSettingsPane: View {
    @Bindable var model: AppModel
    let index: Int
    let detectionStatus: String?
    let onSelectWidgetArea: (Int) -> Void
    let onArrangeOnDesktop: () -> Void
    let onDetectWidgets: (_ replaceExisting: Bool) -> Void
    let onAddWidgetPreset: (WidgetPresetSize) -> Void
    let onAddDrawnArea: (WidgetRainArea) -> Void
    let onAddWidgetArea: () -> Void
    let onDuplicateWidgetArea: (Int) -> Void
    let onRemoveWidgetArea: (Int) -> Void
    let onRemoveAllWidgetAreas: () -> Void

    var body: some View {
        let areas = model.widgetRainAreas
        if areas.indices.contains(index) {
            let area = areas[index]
            let canAdd = areas.count < WidgetRainArea.maximumCount
            let screenName = model.referenceScreenName
            let pixelWidth = model.referencePixelWidth
            let pixelHeight = model.referencePixelHeight
            let pixelScale = model.referencePixelScale
            SettingsPageHeader(pane: .widgetArea(index), dimmed: !area.enabled)

            Section("Visual Layout") {
                VStack(alignment: .leading, spacing: 12) {
                    WidgetLayoutCanvasView(
                        areas: areas,
                        selectedIndex: index,
                        metrics: model.referenceWidgetCanvasMetrics,
                        onSelectArea: onSelectWidgetArea,
                        onUpdateAreas: { model.setWidgetRainAreas($0) },
                        onAddDrawnArea: onAddDrawnArea
                    )

                    WidgetLayoutQuickActionsBar(
                        areaCount: areas.count,
                        canAdd: canAdd,
                        statusMessage: detectionStatus,
                        onArrangeOnDesktop: onArrangeOnDesktop,
                        onDetectWidgets: onDetectWidgets,
                        onAddPreset: onAddWidgetPreset
                    )
                }
                .padding(.vertical, 4)
            }

            Section("Behavior") {
                Toggle(isOn: Binding(
                    get: { model.widgetRainAreas.indices.contains(index) ? model.widgetRainAreas[index].enabled : false },
                    set: { enabled in
                        var next = model.widgetRainAreas
                        guard next.indices.contains(index) else { return }
                        next[index].enabled = enabled
                        model.setWidgetRainAreas(next)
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
                    \.x,
                    range: 0...pixelWidth,
                    scale: pixelWidth,
                    help: "Horizontal offset from the left edge of \(screenName). X increases rightward."
                )
                widgetNumberInput(
                    "Y (px)",
                    systemImage: "arrow.down.to.line",
                    \.y,
                    range: 0...pixelHeight,
                    scale: pixelHeight,
                    help: "Vertical offset from the top edge of \(screenName). Y increases downward."
                )
                widgetNumberInput(
                    "Width (px)",
                    systemImage: "arrow.left.and.right",
                    \.width,
                    range: (pixelWidth * 0.02)...pixelWidth,
                    scale: pixelWidth,
                    help: "Area width in backing pixels on \(screenName). Scales proportionally on other displays."
                )
                widgetNumberInput(
                    "Height (px)",
                    systemImage: "arrow.up.and.down",
                    \.height,
                    range: (pixelHeight * 0.02)...pixelHeight,
                    scale: pixelHeight,
                    help: "Area height in backing pixels on \(screenName). Scales proportionally on other displays."
                )
                widgetNumberInput(
                    "Corner radius (px)",
                    systemImage: "rectangle.roundedtop",
                    \.cornerRadius,
                    range: 0...(100 * pixelScale),
                    scale: pixelScale,
                    help: "Rounded top-edge corner radius, stored in logical screen points."
                )

                LabeledContent {
                    Text(model.referenceScreenSummary)
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Reference display", systemImage: "display")
                }
                .help("Up to \(WidgetRainArea.maximumCount) manual areas shared across displays. Layouts scale proportionally on other displays.")
            }

            Section("Widget Areas") {
                LabeledContent {
                    Button("Add Widget Area", action: onAddWidgetArea)
                        .pillButton()
                        .disabled(!canAdd)
                } label: {
                    SettingsRowLabel(title: "New area", systemImage: "plus.square")
                }
                .help("Add another widget rain area (up to \(WidgetRainArea.maximumCount)).")

                LabeledContent {
                    Button("Duplicate") { onDuplicateWidgetArea(index) }
                        .pillButton()
                        .disabled(!canAdd)
                } label: {
                    SettingsRowLabel(title: "Duplicate area", systemImage: "plus.square.on.square")
                }
                .help("Create a slightly offset copy of Widget \(index + 1).")

                LabeledContent {
                    Button("Remove Widget \(index + 1)", role: .destructive) {
                        onRemoveWidgetArea(index)
                    }
                    .pillButton()
                } label: {
                    SettingsRowLabel(title: "Remove area", systemImage: "trash")
                }

                if areas.count > 1 {
                    LabeledContent {
                        Button("Remove All", role: .destructive, action: onRemoveAllWidgetAreas)
                            .pillButton()
                    } label: {
                        SettingsRowLabel(title: "Remove all areas", systemImage: "trash.slash")
                    }
                }
            }
        }
    }

    private func widgetNumberInput(
        _ title: String,
        systemImage: String,
        _ key: WritableKeyPath<WidgetRainArea, Float>,
        range: ClosedRange<Double>,
        scale: Double,
        help: String
    ) -> some View {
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
}

private struct AboutSettingsPane: View {
    let model: AppModel
    @Binding var diagnosticsPresented: Bool

    var body: some View {
        SettingsPageHeader(pane: .about)

        Section {
            HStack(spacing: 12) {
                AppIconPreviewImage(key: model.activeAppIconKey, size: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(0.001))
                            .shadow(color: .black.opacity(0.22), radius: 4, y: 1.5)
                    )
                Text("Weather Wallpaper")
                    .font(.headline)
                Spacer()
                Text(SettingsFormatting.appVersionDescription)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)
        }

        SoftwareUpdatesSettingsSection(model: model, updater: model.updater)

        Section("Sources") {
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
}

private struct SoftwareUpdatesSettingsSection: View {
    let model: AppModel
    let updater: SparkleUpdateController

    var body: some View {
        Section("Software Updates") {
            LabeledContent {
                HStack(spacing: 10) {
                    Text(statusSummary)
                        .font(.caption)
                        .foregroundStyle(updater.pendingBackgroundUpdateVersion != nil ? .primary : .secondary)
                    Button(updater.pendingBackgroundUpdateVersion != nil ? "Install Update…" : "Check for Updates…") {
                        model.checkForUpdates()
                    }
                    .pillButton()
                    .disabled(updater.isUpdaterActive && !updater.canCheckForUpdates)
                }
            } label: {
                SettingsRowLabel(title: "Updates", systemImage: "arrow.down.circle")
            }
            .help("Powered by Sparkle. Checks signed GitHub Releases for \(SparkleUpdateController.owner)/\(SparkleUpdateController.repository) and never installs without your consent.")

            Toggle(isOn: Binding(
                get: { model.automaticUpdateChecks },
                set: model.setAutomaticUpdateChecks
            )) {
                SettingsRowLabel(title: "Check for updates daily", systemImage: "arrow.triangle.2.circlepath")
            }
            .help("Periodically checks for new updates once per day. You will always be asked before downloading or installing.")

            Toggle(isOn: Binding(
                get: { model.includePrereleaseUpdates },
                set: model.setIncludePrereleaseUpdates
            )) {
                SettingsRowLabel(title: "Include prereleases", systemImage: "wrench.and.screwdriver")
            }
            .help("Subscribe to the Sparkle beta channel in addition to stable releases.")
        }
    }

    private var statusSummary: String {
        if let pending = updater.pendingBackgroundUpdateVersion {
            return "v\(pending) ready"
        }
        if let last = updater.lastUpdateCheckDate {
            return "Checked \(last.formatted(date: .abbreviated, time: .shortened))"
        }
        return "GitHub Releases"
    }
}
