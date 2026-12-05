import AppKit
import Observation
import SwiftUI

enum UpdateWindow {
    static let id = "software-update"

    @MainActor
    static var window: NSWindow? { UpdateWindowCoordinator.shared.trackedWindow }
}

@MainActor
@Observable
final class UpdateWindowCoordinator {
    static let shared = UpdateWindowCoordinator()

    @ObservationIgnored var openWindowHandler: (() -> Void)?
    @ObservationIgnored private(set) weak var trackedWindow: NSWindow?
    private(set) var hasUserRequestedOpen = false

    func attach(window: NSWindow) {
        trackedWindow = window
    }

    func openUpdateWindow(using openWindow: OpenWindowAction? = nil) {
        hasUserRequestedOpen = true
        NSApp.activate(ignoringOtherApps: true)

        if let openWindow {
            openWindow(id: UpdateWindow.id)
        } else if let openWindowHandler {
            openWindowHandler()
        } else if let trackedWindow {
            trackedWindow.makeKeyAndOrderFront(nil)
        }

        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.trackedWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func closeUpdateWindow() {
        trackedWindow?.close()
    }

    func resetForTesting() {
        openWindowHandler = nil
        trackedWindow = nil
        hasUserRequestedOpen = false
    }
}

/// Passive AppKit bridge matching `SettingsWindowBridge`: keeps the Software Update window
/// non-restorable, tracks its live `NSWindow`, and suppresses automatic launch on macOS 14.
struct UpdateWindowBridge: NSViewRepresentable {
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
                let coordinator = UpdateWindowCoordinator.shared
                coordinator.attach(window: window)
                window.isRestorable = false

                if #available(macOS 15.0, *) {
                    // `.defaultLaunchBehavior(.suppressed)` handles launch suppression natively.
                } else if !coordinator.hasUserRequestedOpen {
                    window.orderOut(nil)
                    DispatchQueue.main.async { [weak window] in
                        if !UpdateWindowCoordinator.shared.hasUserRequestedOpen {
                            window?.close()
                        }
                    }
                }
            }
        }
    }
}
