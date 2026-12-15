import MetalKit
import SwiftUI

@MainActor
final class SkyMetalView: MTKView {
    var renderer: WeatherRenderer?
    private var windowObservations: [NSObjectProtocol] = []
    private var spaceObservation: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for token in windowObservations { NotificationCenter.default.removeObserver(token) }
        windowObservations.removeAll()
        if let spaceObservation { NSWorkspace.shared.notificationCenter.removeObserver(spaceObservation) }
        spaceObservation = nil
        if let window {
            let names: [Notification.Name] = window.canBecomeKey
                ? [
                    NSWindow.didChangeOcclusionStateNotification,
                    NSWindow.didBecomeKeyNotification,
                    NSWindow.didResignKeyNotification,
                    NSWindow.didBecomeMainNotification,
                    NSWindow.didResignMainNotification
                ]
                : [NSWindow.didChangeOcclusionStateNotification]
            for name in names {
                let token = NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.renderer?.refreshPolicy() }
                }
                windowObservations.append(token)
            }
            spaceObservation = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.renderer?.refreshPolicy() }
            }
        }
        renderer?.refreshPolicy()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        renderer?.handleFrameSizeChange()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        renderer?.endLiveResize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderer?.refreshPolicy()
    }

    override func viewDidHide() {
        super.viewDidHide()
        renderer?.refreshPolicy()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        renderer?.refreshPolicy()
    }

    func stop() {
        renderer?.stop()
        renderer = nil
        for token in windowObservations { NotificationCenter.default.removeObserver(token) }
        windowObservations.removeAll()
        if let spaceObservation { NSWorkspace.shared.notificationCenter.removeObserver(spaceObservation) }
        spaceObservation = nil
    }

    deinit {
        for token in windowObservations { NotificationCenter.default.removeObserver(token) }
        if let spaceObservation { NSWorkspace.shared.notificationCenter.removeObserver(spaceObservation) }
    }
}

struct SkyView: NSViewRepresentable {
    let environment: SceneEnvironment
    var onError: (Error) -> Void

    func makeNSView(context: Context) -> SkyMetalView {
        let view = SkyMetalView(frame: .zero)
        view.setAccessibilityElement(false)
        do { view.renderer = try WeatherRenderer(view: view, environment: environment) }
        catch { DispatchQueue.main.async { onError(error) } }
        return view
    }

    func updateNSView(_ view: SkyMetalView, context: Context) {}

    static func dismantleNSView(_ view: SkyMetalView, coordinator: ()) { view.stop() }
}
