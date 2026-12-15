import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let automaticTerminationReason = "Weather Wallpaper menu bar item active"

    let model = AppModel()
    let windowPresence = WindowPresenceController()
    let appIconController = AppIconController()
    private var menuBarController: WeatherMenuBarController?
    private var desktopWidgetController: WeatherWidgetController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination(Self.automaticTerminationReason)
        NSApp.setActivationPolicy(.regular)
        windowPresence.setKeepInDock(model.showInDock)
        windowPresence.openMainWindowHandler = { [weak self] in
            guard let show = self?.model.showMainWindow else { return false }
            show()
            return true
        }
        windowPresence.onDidEnterRegularPolicy = { [weak self] in
            self?.appIconController.reapplyForDockVisibility()
        }
        windowPresence.onDidChangeActivationPolicy = { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.desktopWidgetController?.reassertVisibilityAfterPolicyChange()
            }
        }
        model.onShowInDockChanged = { [weak self] showInDock in
            self?.windowPresence.setKeepInDock(showInDock)
        }
        model.onAppIconKeyChanged = { [weak self] key in
            self?.appIconController.apply(key: key)
        }
        model.onDesktopWidgetEnabledChanged = { [weak self] enabled in
            self?.desktopWidgetController?.syncVisibility(enabled: enabled)
        }
        model.onDesktopWidgetConfigurationChanged = { [weak self] _ in
            self?.desktopWidgetController?.applyConfigurationAndSurface()
        }
        model.onDesktopWidgetFloatOnTopChanged = { [weak self] floatOnTop in
            self?.desktopWidgetController?.updateFloatOnTop(floatOnTop)
        }
        model.onDesktopWidgetBackdropInvalidated = { [weak self] in
            self?.desktopWidgetController?.refreshBackdropColor()
        }
        model.onResetDesktopWidgetPosition = { [weak self] in
            self?.desktopWidgetController?.resetPosition()
        }
        model.onScreenParametersChanged = { [weak self] in
            self?.desktopWidgetController?.reconcilePositionForScreens()
        }
        model.updater.onPrepareForRelaunch = { [weak self] in
            self?.prepareForUpdateRelaunch()
        }
        // Install the menu bar status item before Metal initialization so it appears immediately.
        let menuBar = WeatherMenuBarController(
            model: model,
            openSettings: { [weak self] in self?.openSettingsWindow() },
            openMainWindow: { [weak self] in self?.windowPresence.openMainWindow() }
        )
        menuBar.start()
        menuBarController = menuBar
        let desktopWidget = WeatherWidgetController(
            model: model,
            openWidgetSettings: { [weak self] in self?.openSettingsWindow(to: .desktopWidget) },
            openMainWindow: { [weak self] in self?.windowPresence.openMainWindow() }
        )
        desktopWidget.onCardFrameChanged = { [weak self] placement in
            guard let self else { return }
            guard let placement else {
                self.model.setLiveDesktopWidgetRainArea(nil)
                return
            }
            let rainArea = DesktopWidgetSnapping.widgetRainArea(
                forAppKitFrame: placement.cardFrame,
                screenFrame: placement.screenFrame,
                cornerRadius: self.model.desktopWidgetConfiguration.size.cornerRadius
            )
            self.model.setLiveDesktopWidgetRainArea(rainArea)
        }
        desktopWidgetController = desktopWidget
        model.start()
        desktopWidget.syncVisibility(enabled: model.desktopWidgetEnabled)
        appIconController.apply(key: model.activeAppIconKey)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Desktop windows are "visible windows", so don't use `flag` to decide whether to reopen.
        windowPresence.openMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.onShowInDockChanged = nil
        model.onAppIconKeyChanged = nil
        model.onDesktopWidgetEnabledChanged = nil
        model.onDesktopWidgetConfigurationChanged = nil
        model.onDesktopWidgetFloatOnTopChanged = nil
        model.onDesktopWidgetBackdropInvalidated = nil
        model.onResetDesktopWidgetPosition = nil
        model.onScreenParametersChanged = nil
        windowPresence.onDidChangeActivationPolicy = nil
        desktopWidgetController?.stop()
        desktopWidgetController = nil
        menuBarController?.stop()
        menuBarController = nil
        model.stop()
        ProcessInfo.processInfo.enableAutomaticTermination(Self.automaticTerminationReason)
    }

    private func openSettingsWindow(to pane: SettingsPane? = nil) {
        if let pane {
            SettingsWindowCoordinator.shared.openSettings(to: pane)
            return
        }
        if let showSettings = model.showSettingsWindow {
            showSettings()
            return
        }
        SettingsWindowCoordinator.shared.openSettings()
    }

    private func prepareForUpdateRelaunch() {
        desktopWidgetController?.stop()
        desktopWidgetController = nil
        menuBarController?.stop()
        menuBarController = nil
        model.stop()
    }
}

@main
struct WeatherWallpaperEntryPoint {
    static func main() {
        if #available(macOS 15.0, *) {
            WeatherWallpaperModernApp.main()
        } else {
            WeatherWallpaperLegacyApp.main()
        }
    }
}

@available(macOS 15.0, *)
private struct WeatherWallpaperModernApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MainPreviewScene(delegate: delegate)

        Window("Weather Wallpaper Settings", id: SettingsWindow.id) {
            PreferencesView(model: delegate.model)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 720, height: 580)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

private struct WeatherWallpaperLegacyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MainPreviewScene(delegate: delegate)

        Window("Weather Wallpaper Settings", id: SettingsWindow.id) {
            PreferencesView(model: delegate.model)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 720, height: 580)
        .windowResizability(.contentMinSize)
    }
}

private struct MainPreviewScene: Scene {
    let delegate: AppDelegate

    var body: some Scene {
        Window("Weather Wallpaper", id: "main") {
            MainView(model: delegate.model)
                .background(MainWindowPresence(controller: delegate.windowPresence))
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1060, height: 740)
        .windowResizability(.contentMinSize)
        .commands { WallpaperCommands(model: delegate.model) }
    }
}

private struct WallpaperCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(model.pendingBackgroundUpdateVersion.map { "Install Update (v\($0))…" } ?? "Check for Updates…") {
                model.checkForUpdates()
            }
            .disabled(model.updater.isUpdaterActive && !model.updater.canCheckForUpdates)
        }
        CommandGroup(replacing: .newItem) {
            Button("Show Weather Wallpaper") { WindowPresenceController.showMainWindow(using: openWindow) }
                .keyboardShortcut("0", modifiers: .command)
            Button(model.desktopWidgetEnabled ? "Hide Desktop Widget" : "Show Desktop Widget") {
                model.setDesktopWidgetEnabled(!model.desktopWidgetEnabled)
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { SettingsWindowCoordinator.shared.openSettings(using: openWindow) }
                .keyboardShortcut(",", modifiers: .command)
        }
    }
}
