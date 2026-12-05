import AppKit

private final class WallpaperWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Pure geometry helper to determine whether a display's usable area is fully covered by an opaque
/// normal-layer app window (since macOS's translucent menu bar keeps `NSWindow.occlusionState` visible).
enum DesktopCoverage {
    struct WindowRect: Equatable, Sendable {
        let bounds: CGRect // CoreGraphics top-left display coordinates
        let layer: Int
        let alpha: Double
        let isOnscreen: Bool
    }

    static func cgRect(fromCocoa rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }

    static func isDisplayCovered(visibleCGRect: CGRect, by windows: [WindowRect]) -> Bool {
        let targetArea = visibleCGRect.width * visibleCGRect.height
        guard targetArea > 0 else { return false }
        let threshold = targetArea * 0.985
        for window in windows {
            guard window.isOnscreen, window.layer == 0, window.alpha >= 0.99 else { continue }
            guard window.bounds.width >= visibleCGRect.width - 8,
                  window.bounds.height >= visibleCGRect.height - 8 else { continue }
            let intersection = visibleCGRect.intersection(window.bounds)
            guard !intersection.isNull else { continue }
            if intersection.width * intersection.height >= threshold {
                return true
            }
        }
        return false
    }

    static func currentOnscreenNormalWindows() -> [WindowRect] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        var result: [WindowRect] = []
        result.reserveCapacity(raw.count)
        for info in raw {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha >= 0.99 else { continue }
            let onscreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
            guard onscreen,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 0, bounds.height > 0 else { continue }
            result.append(WindowRect(bounds: bounds, layer: layer, alpha: alpha, isOnscreen: onscreen))
        }
        return result
    }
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
    private var coverageObservers: [NSObjectProtocol] = []
    private var coverageCheckTask: Task<Void, Never>?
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
            installCoverageMonitoring()
            refreshCoverage()
        } catch {
            stop()
            onError(error)
        }
    }

    func stop() {
        removeCoverageMonitoring()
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
            refreshCoverage()
        } catch {
            stop()
            onError(error)
        }
    }

    func rebuildIfRunning() {
        reconcileScreensIfRunning()
    }

    func refreshCoverageIfRunning() {
        guard isRunning else { return }
        refreshCoverage()
    }

    private func installCoverageMonitoring() {
        removeCoverageMonitoring()
        let workspace = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification
        ]
        for name in names {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshCoverage()
                }
            }
            coverageObservers.append(token)
        }
    }

    private func removeCoverageMonitoring() {
        coverageCheckTask?.cancel()
        coverageCheckTask = nil
        let workspace = NSWorkspace.shared.notificationCenter
        for token in coverageObservers {
            workspace.removeObserver(token)
        }
        coverageObservers.removeAll()
    }

    private func refreshCoverage() {
        guard !surfaces.isEmpty else {
            coverageCheckTask?.cancel()
            coverageCheckTask = nil
            return
        }
        guard !environment.policy.suspended else {
            coverageCheckTask?.cancel()
            coverageCheckTask = nil
            return
        }
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return }
        let screensByID = Dictionary(uniqueKeysWithValues: screens.map { (Self.displayID(for: $0), $0) })
        let windows = DesktopCoverage.currentOnscreenNormalWindows()

        var anyCovered = false
        for surface in surfaces {
            guard let screen = screensByID[surface.displayID] else { continue }
            let visibleCG = DesktopCoverage.cgRect(fromCocoa: screen.visibleFrame, primaryScreenHeight: primaryHeight)
            let covered = DesktopCoverage.isDisplayCovered(visibleCGRect: visibleCG, by: windows)
            if covered { anyCovered = true }
            surface.view.renderer?.setCoveredByOpaqueWindow(covered)
        }

        // While a maximized app covers the desktop (or another app is active), run a low-frequency
        // coalesced check so un-maximizing/minimizing within the same app resumes smoothly.
        let anotherAppActive = NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier
        if anyCovered || anotherAppActive {
            startCoverageFallbackIfNeeded()
        } else {
            coverageCheckTask?.cancel()
            coverageCheckTask = nil
        }
    }

    private func startCoverageFallbackIfNeeded() {
        guard coverageCheckTask == nil else { return }
        coverageCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2.5), tolerance: .seconds(0.75)) } catch { return }
                guard let self, !self.surfaces.isEmpty else { return }
                self.refreshCoverage()
            }
        }
    }
}
