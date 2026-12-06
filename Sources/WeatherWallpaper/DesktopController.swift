import AppKit

private final class WallpaperWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DesktopController {
    private struct Surface {
        let displayID: CGDirectDisplayID
        let window: NSWindow
        let view: SkyMetalView
    }
    private let environment: SceneEnvironment
    private let onError: (Error) -> Void
    private var surfaces: [Surface] = []
    var isRunning: Bool { !surfaces.isEmpty }

    init(environment: SceneEnvironment, onError: @escaping (Error) -> Void) {
        self.environment = environment
        self.onError = onError
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    private func makeSurface(for screen: NSScreen, displayID: CGDirectDisplayID) throws -> Surface {
        let window = WallpaperWindow(contentRect: screen.frame, styleMask: .borderless,
                                     backing: .buffered, defer: false, screen: screen)
        window.title = "Weather Wallpaper - \(screen.localizedName)"
        window.setFrame(screen.frame, display: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.animationBehavior = .none
        let view = SkyMetalView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.autoresizingMask = [.width, .height]
        view.setAccessibilityElement(false)
        view.renderer = try WeatherRenderer(view: view, environment: environment, moonlitHaze: true)
        window.contentView = view
        window.orderBack(nil)
        view.renderer?.refreshPolicy()
        return Surface(displayID: displayID, window: window, view: view)
    }

    func start() {
        guard surfaces.isEmpty else { return }
        do {
            // Fail before opening any windows if Metal is unavailable.
            _ = try MetalResources.shared.get()
            for screen in NSScreen.screens {
                let id = Self.displayID(for: screen)
                surfaces.append(try makeSurface(for: screen, displayID: id))
            }
        } catch {
            stop()
            onError(error)
        }
    }

    func stop() {
        for surface in surfaces {
            surface.view.stop()
            surface.window.orderOut(nil)
            surface.window.close()
        }
        surfaces.removeAll()
    }

    /// Reconciles desktop surfaces in-place when screen parameters change (e.g., Dock resize,
    /// menu bar toggle, wake, or display plug/unplug) without tearing down unchanged displays.
    func reconcileScreensIfRunning() {
        guard isRunning else { return }
        let screens = NSScreen.screens
        let activeIDs = Set(screens.map(Self.displayID(for:)))

        // Remove surfaces for disconnected displays.
        var kept: [CGDirectDisplayID: Surface] = [:]
        for surface in surfaces {
            if activeIDs.contains(surface.displayID) && kept[surface.displayID] == nil {
                kept[surface.displayID] = surface
            } else {
                surface.view.stop()
                surface.window.orderOut(nil)
                surface.window.close()
            }
        }

        // Update existing surfaces in place and create surfaces for newly attached displays.
        var nextSurfaces: [Surface] = []
        do {
            for screen in screens {
                let id = Self.displayID(for: screen)
                if let existing = kept[id] {
                    if existing.window.frame != screen.frame {
                        existing.window.setFrame(screen.frame, display: false)
                    }
                    existing.view.renderer?.refreshPolicy()
                    nextSurfaces.append(existing)
                } else {
                    nextSurfaces.append(try makeSurface(for: screen, displayID: id))
                }
            }
            surfaces = nextSurfaces
        } catch {
            stop()
            onError(error)
        }
    }

    func rebuildIfRunning() {
        reconcileScreensIfRunning()
    }
}
