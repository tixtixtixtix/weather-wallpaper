import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let automaticTerminationReason = "Weather Wallpaper menu bar item active"

    let model = AppModel()
    let windowPresence = WindowPresenceController()
    private var menuBarController: WeatherMenuBarController?
    private var preferencesCancellable: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination(Self.automaticTerminationReason)
        NSApp.setActivationPolicy(.regular)
        windowPresence.setKeepInDock(model.showInDock)
        windowPresence.openMainWindowHandler = { [weak self] in
            guard let show = self?.model.showMainWindow else { return false }
            show()
            return true
        }
        preferencesCancellable = model.$preferences.sink { [weak self] preferences in
            Task { @MainActor [weak self] in
                self?.windowPresence.setKeepInDock(preferences.resolvedShowInDock)
            }
        }
        model.start()
        let menuBar = WeatherMenuBarController(
            model: model,
            openSettings: { [weak self] in self?.openSettingsWindow() },
            openMainWindow: { [weak self] in self?.windowPresence.openMainWindow() }
        )
        menuBar.start()
        menuBarController = menuBar
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Desktop windows are "visible windows", so don't use `flag` to decide whether to reopen.
        windowPresence.openMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        preferencesCancellable?.cancel()
        preferencesCancellable = nil
        menuBarController?.stop()
        menuBarController = nil
        model.stop()
        ProcessInfo.processInfo.enableAutomaticTermination(Self.automaticTerminationReason)
    }

    private func openSettingsWindow() {
        if let showSettings = model.showSettingsWindow {
            showSettings()
            return
        }
        SettingsWindowCoordinator.shared.openSettings()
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
        .commands { WallpaperCommands() }
    }
}

private struct WallpaperCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Show Weather Wallpaper") { WindowPresenceController.showMainWindow(using: openWindow) }
                .keyboardShortcut("0", modifiers: .command)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { SettingsWindowCoordinator.shared.openSettings(using: openWindow) }
                .keyboardShortcut(",", modifiers: .command)
        }
    }
}
