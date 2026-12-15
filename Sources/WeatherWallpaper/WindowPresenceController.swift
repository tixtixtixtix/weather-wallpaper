import AppKit
import SwiftUI

/// Controls Dock presence based on main window visibility and the user's "Show in Dock" preference;
/// desktop surfaces stay open in menu-bar mode.
@MainActor
final class WindowPresenceController: NSObject {
    private weak var mainWindow: NSWindow?
    private let setPolicy: @MainActor (NSApplication.ActivationPolicy) -> Void
    private let restoreSettingsIfVisible: @MainActor () -> Void
    private var keepInDock = false
    private var isMainWindowVisible = false
    var openMainWindowHandler: (() -> Bool)?
    var onDidEnterRegularPolicy: (@MainActor () -> Void)?
    var onDidChangeActivationPolicy: (@MainActor (NSApplication.ActivationPolicy) -> Void)?

    init(
        setPolicy: @escaping @MainActor (NSApplication.ActivationPolicy) -> Void = { NSApp.setActivationPolicy($0) },
        restoreSettingsIfVisible: @escaping @MainActor () -> Void = {
            DispatchQueue.main.async {
                SettingsWindowCoordinator.shared.bringToFrontIfVisible()
            }
        }
    ) {
        self.setPolicy = setPolicy
        self.restoreSettingsIfVisible = restoreSettingsIfVisible
        super.init()
    }

    func track(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        NotificationCenter.default.removeObserver(self)
        mainWindow = window
        isMainWindowVisible = true
        NotificationCenter.default.addObserver(self, selector: #selector(mainWindowClosed),
                                               name: NSWindow.willCloseNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(mainWindowShown),
                                               name: NSWindow.didBecomeMainNotification, object: window)
        applyPolicy(.regular)
    }

    func setKeepInDock(_ wantsDock: Bool) {
        guard keepInDock != wantsDock else { return }
        keepInDock = wantsDock
        if wantsDock {
            applyPolicy(.regular)
            restoreSettingsIfVisible()
        } else if !isMainWindowVisible {
            applyPolicy(.accessory)
            restoreSettingsIfVisible()
        }
    }

    func openMainWindow() {
        applyPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let openMainWindowHandler, openMainWindowHandler() {
            // Opened via registered SwiftUI openWindow closure.
        } else if invokeShowMainMenuItem() {
            // Opened via SwiftUI's Show Weather Wallpaper (⌘0) command.
        } else if let mainWindow {
            mainWindow.makeKeyAndOrderFront(nil)
        } else if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.title == "Weather Wallpaper" }) {
            window.makeKeyAndOrderFront(nil)
        }
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.mainWindow?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func mainWindowClosed(_ notification: Notification) {
        isMainWindowVisible = false
        if !keepInDock {
            applyPolicy(.accessory)
            restoreSettingsIfVisible()
        }
    }

    @objc private func mainWindowShown(_ notification: Notification) {
        isMainWindowVisible = true
        applyPolicy(.regular)
    }

    private func applyPolicy(_ policy: NSApplication.ActivationPolicy) {
        setPolicy(policy)
        if policy == .regular {
            onDidEnterRegularPolicy?()
        }
        onDidChangeActivationPolicy?(policy)
    }

    @discardableResult
    private func invokeShowMainMenuItem() -> Bool {
        guard let mainMenu = NSApp.mainMenu else { return false }
        for topItem in mainMenu.items {
            guard let submenu = topItem.submenu else { continue }
            for (index, item) in submenu.items.enumerated() {
                if item.keyEquivalent == "0" && item.keyEquivalentModifierMask.contains(.command) {
                    submenu.performActionForItem(at: index)
                    return true
                }
            }
        }
        return false
    }

    static func showMainWindow(using openWindow: OpenWindowAction) {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    static func showSettingsWindow(using openWindow: OpenWindowAction) {
        SettingsWindowCoordinator.shared.openSettings(using: openWindow)
    }
}

struct MainWindowPresence: NSViewRepresentable {
    let controller: WindowPresenceController

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: WindowView, context: Context) {}

    final class WindowView: NSView {
        weak var controller: WindowPresenceController?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { controller?.track(window) }
        }
    }
}
