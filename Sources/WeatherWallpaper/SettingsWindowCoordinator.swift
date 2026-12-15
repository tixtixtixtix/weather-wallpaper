import AppKit
import Observation
import SwiftUI

enum SettingsWindow {
    static let id = "settings"

    @MainActor
    static var window: NSWindow? { SettingsWindowCoordinator.shared.trackedWindow }
}

@MainActor
@Observable
final class SettingsWindowCoordinator {
    static let shared = SettingsWindowCoordinator()

    @ObservationIgnored var openWindowHandler: (() -> Void)?
    @ObservationIgnored private(set) weak var trackedWindow: NSWindow?
    private(set) var hasUserRequestedOpen = false
    private(set) var requestedPane: SettingsPane?

    func attach(window: NSWindow) {
        trackedWindow = window
    }

    func isSettingsWindow(_ window: NSWindow?) -> Bool {
        guard let window, let trackedWindow else { return false }
        return window === trackedWindow
    }

    func markUserRequestedOpen() {
        hasUserRequestedOpen = true
    }

    func openSettings(to pane: SettingsPane? = nil, using openWindow: OpenWindowAction? = nil) {
        hasUserRequestedOpen = true
        if let pane {
            requestedPane = pane
        }
        NSApp.activate(ignoringOtherApps: true)

        if let openWindow {
            openWindow(id: SettingsWindow.id)
        } else if let openWindowHandler {
            openWindowHandler()
        } else if invokeSettingsMenuItem() {
            // Opened via SwiftUI's appSettings CommandGroup action.
        } else if let trackedWindow {
            trackedWindow.makeKeyAndOrderFront(nil)
        }

        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.trackedWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func bringToFrontIfVisible() {
        guard let window = trackedWindow, window.isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @discardableResult
    private func invokeSettingsMenuItem() -> Bool {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return false }
        for (index, item) in appMenu.items.enumerated() {
            if item.keyEquivalent == "," && item.keyEquivalentModifierMask.contains(.command) {
                appMenu.performActionForItem(at: index)
                return true
            }
        }
        return false
    }

    func consumeRequestedPane() -> SettingsPane? {
        defer { requestedPane = nil }
        return requestedPane
    }

    func resetForTesting() {
        openWindowHandler = nil
        trackedWindow = nil
        hasUserRequestedOpen = false
        requestedPane = nil
    }
}

/// Passive AppKit window bridge that keeps Settings non-restorable, hides window-chrome
/// title text, tracks the live NSWindow, and suppresses automatic launch windows on macOS 14.
struct SettingsWindowBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> BridgeView { BridgeView() }

    func updateNSView(_ nsView: BridgeView, context: Context) {}

    final class BridgeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindow()
        }

        func configureWindow() {
            MainActor.assumeIsolated {
                guard let window else { return }
                let coordinator = SettingsWindowCoordinator.shared
                coordinator.attach(window: window)
                window.isRestorable = false
                window.titleVisibility = .hidden

                if #available(macOS 15.0, *) {
                    // `.defaultLaunchBehavior(.suppressed)` handles launch suppression natively.
                } else if !coordinator.hasUserRequestedOpen {
                    window.orderOut(nil)
                    DispatchQueue.main.async { [weak window] in
                        if !SettingsWindowCoordinator.shared.hasUserRequestedOpen {
                            window?.close()
                        }
                    }
                }
            }
        }
    }
}
