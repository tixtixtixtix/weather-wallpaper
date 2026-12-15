import AppKit
import SwiftUI

/// Borderless, transparent, non-activating `NSPanel` subclass hosting the floating
/// desktop weather widget via `NSHostingView`.
@MainActor
final class WeatherWidgetPanel: NSPanel {
    /// Native desktop-widget window level: sits above both the live desktop wallpaper
    /// (`desktopWindow + 1`) and Finder's desktop icon layer (`desktopIconWindow`) so
    /// dragging and right-clicking always work, while remaining behind normal app windows.
    static var desktopWidgetLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }

    private(set) var hidesFromScreenCapture = false

    init(
        contentRect: NSRect = NSRect(origin: .zero, size: WeatherWidgetView.widgetSize),
        floatOnTop: Bool = false
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        isRestorable = false
        animationBehavior = .none
        applyFloatOnTop(floatOnTop)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func applyFloatOnTop(_ floatOnTop: Bool) {
        level = floatOnTop ? .floating : Self.desktopWidgetLevel
    }

    func applyScreenCapturePrivacy(_ hideFromCapture: Bool) {
        hidesFromScreenCapture = hideFromCapture
        sharingType = hideFromCapture ? .none : .readOnly
    }
}

/// Transparent `NSHostingView` subclass suitable for direct hosting or standalone preview tests.
@MainActor
final class WeatherWidgetHostingView<Content: View>: NSHostingView<Content> {
    var menuProvider: (() -> NSMenu)?

    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?()
    }
}

/// Crisp hollow white continuous-rounded drop-slot outline shown while dragging near a
/// magnetic desktop widget grid cell, screen margin, or native macOS desktop widget.
@MainActor
private final class WidgetSnapPreviewPanel: NSPanel {
    private let outlineView = SnapOutlineView()

    init() {
        let initialCard = NSRect(origin: .zero, size: DesktopWidgetSize.small.cardSize)
        super.init(
            contentRect: SnapOutlineView.panelFrame(forCardRect: initialCard),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        isRestorable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        contentView = outlineView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(at cardRect: CGRect, cornerRadius: CGFloat, animated: Bool = true) {
        let targetFrame = SnapOutlineView.panelFrame(forCardRect: cardRect)
        outlineView.cornerRadius = cornerRadius
        if !isVisible {
            if frame != targetFrame {
                setFrame(targetFrame, display: true)
            }
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                animator().alphaValue = 1
            }
        } else if frame != targetFrame {
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    animator().setFrame(targetFrame, display: true)
                }
            } else {
                setFrame(targetFrame, display: true)
            }
        }
    }

    func hide() {
        guard isVisible else { return }
        orderOut(nil)
        alphaValue = 0
    }
}

/// Pure hollow translucent white placement outline (3 pt stroke, 30% opacity, no interior fill)
/// drawn strictly around the outside of the widget's physical frame with a concentric 1 pt gap.
@MainActor
final class SnapOutlineView: NSView {
    static let strokeWidth: CGFloat = 3.0
    static let strokeOpacity: CGFloat = 0.30
    static let outerGap: CGFloat = 1.0
    static let antiAliasPadding: CGFloat = 1.0

    /// Expansion applied to the widget's physical card frame on all four sides so the outer
    /// stroke and anti-aliasing sit cleanly outside the widget without clipping.
    static var panelOutset: CGFloat {
        outerGap + strokeWidth + antiAliasPadding
    }

    static func panelFrame(forCardRect cardRect: CGRect) -> CGRect {
        cardRect.insetBy(dx: -panelOutset, dy: -panelOutset)
    }

    /// Computes the centerline stroke rectangle and concentric continuous corner radius inside
    /// `bounds` so the stroke's inner edge sits exactly `outerGap` (1 pt) outside the widget card.
    static func strokeGeometry(
        forBounds bounds: CGRect,
        cardCornerRadius: CGFloat
    ) -> (rect: CGRect, cornerRadius: CGFloat) {
        let centerlineInset = antiAliasPadding + strokeWidth * 0.5
        let strokeRect = bounds.insetBy(dx: centerlineInset, dy: centerlineInset)
        let concentricRadius = cardCornerRadius + outerGap + strokeWidth * 0.5
        let clampedRadius = min(concentricRadius, min(strokeRect.width, strokeRect.height) * 0.5)
        return (strokeRect, max(4, clampedRadius))
    }

    var cornerRadius: CGFloat = DesktopWidgetSize.small.cornerRadius {
        didSet {
            if cornerRadius != oldValue { needsDisplay = true }
        }
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let geometry = Self.strokeGeometry(forBounds: bounds, cardCornerRadius: cornerRadius)
        guard geometry.rect.width > 0, geometry.rect.height > 0 else { return }

        let cgPath = RoundedRectangle(cornerRadius: geometry.cornerRadius, style: .continuous)
            .path(in: geometry.rect)
            .cgPath
        ctx.saveGState()
        ctx.addPath(cgPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(Self.strokeOpacity).cgColor)
        ctx.setLineWidth(Self.strokeWidth)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// Interactive stage container inside `WeatherWidgetPanel`. Handles reliable click-and-drag,
/// card-level pickup scaling (scaling the entire `NSGlassEffectView` cleanly without clipping),
/// double-click actions, hover tracking, native right-click menus, and macOS 26+ `NSGlassEffectView`.
@MainActor
private final class WeatherWidgetStageView: NSView {
    static let stageInset: CGFloat = 18
    private static let dragDeadzone: CGFloat = 3

    private let cardWrapper = NSView()
    private let staticShadowLayer = CALayer()
    private let hostedView: NSView
    private var glassViewStorage: AnyObject?
    private var isUsingNativeGlass = false
    private var activeCornerRadius: CGFloat = DesktopWidgetSize.small.cornerRadius
    private var ambientShadowEnabled = false
    private var lastShadowKey: (width: Int, height: Int, radius: Int, scale: Int)?
    private var hoverTrackingArea: NSTrackingArea?
    private var isPickupScaled = false

    var menuProvider: (() -> NSMenu)?
    var canDrag: () -> Bool = { true }
    var onHoverChanged: ((Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragMoved: ((CGPoint, NSPoint, Bool) -> Void)?
    var onDragEnded: ((CGPoint, NSPoint, Bool) -> Void)?

    private var pointerDownScreenPoint: NSPoint?
    private var pointerDownWindowOrigin: NSPoint?
    private var isDraggingNow = false

    init(hostedView: NSView) {
        self.hostedView = hostedView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        cardWrapper.wantsLayer = true
        cardWrapper.layer?.backgroundColor = NSColor.clear.cgColor
        cardWrapper.layer?.masksToBounds = false
        staticShadowLayer.isHidden = true
        staticShadowLayer.zPosition = -1
        cardWrapper.layer?.addSublayer(staticShadowLayer)
        cardWrapper.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardWrapper)
        NSLayoutConstraint.activate([
            cardWrapper.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.stageInset),
            cardWrapper.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.stageInset),
            cardWrapper.topAnchor.constraint(equalTo: topAnchor, constant: Self.stageInset),
            cardWrapper.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.stageInset)
        ])

        mountHostedViewDirectly()
        installHoverTracking()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        updateAmbientShadowPath()
    }

    /// Pass clicks in the transparent stage margin straight through to the desktop; capture
    /// all clicks inside the visible rounded card so SwiftUI never swallows widget dragging.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard cardWrapper.frame.contains(point) else { return nil }
        return self
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?()
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return
        }
        if event.clickCount == 2 {
            pointerDownScreenPoint = nil
            pointerDownWindowOrigin = nil
            isDraggingNow = false
            onDoubleClick?()
            return
        }
        guard canDrag(), let window else { return }
        pointerDownScreenPoint = NSEvent.mouseLocation
        pointerDownWindowOrigin = window.frame.origin
        isDraggingNow = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startMouse = pointerDownScreenPoint,
              let startOrigin = pointerDownWindowOrigin else { return }
        let currentMouse = NSEvent.mouseLocation
        let dx = currentMouse.x - startMouse.x
        let dy = currentMouse.y - startMouse.y

        if !isDraggingNow {
            guard hypot(dx, dy) >= Self.dragDeadzone else { return }
            isDraggingNow = true
            NSCursor.closedHand.push()
            onDragBegan?()
        }

        let proposedCardOrigin = CGPoint(
            x: startOrigin.x + Self.stageInset + dx,
            y: startOrigin.y + Self.stageInset + dy
        )
        let bypassSnap = event.modifierFlags.contains(.option)
        onDragMoved?(proposedCardOrigin, currentMouse, bypassSnap)
    }

    override func mouseUp(with event: NSEvent) {
        guard let startMouse = pointerDownScreenPoint,
              let startOrigin = pointerDownWindowOrigin else { return }
        let wasDragging = isDraggingNow
        pointerDownScreenPoint = nil
        pointerDownWindowOrigin = nil
        isDraggingNow = false

        guard wasDragging else { return }
        NSCursor.pop()
        let currentMouse = NSEvent.mouseLocation
        let proposedCardOrigin = CGPoint(
            x: startOrigin.x + Self.stageInset + (currentMouse.x - startMouse.x),
            y: startOrigin.y + Self.stageInset + (currentMouse.y - startMouse.y)
        )
        let bypassSnap = event.modifierFlags.contains(.option)
        onDragEnded?(proposedCardOrigin, currentMouse, bypassSnap)
    }

    func cancelActiveDragIfNeeded() {
        if isDraggingNow {
            NSCursor.pop()
        }
        pointerDownScreenPoint = nil
        pointerDownWindowOrigin = nil
        isDraggingNow = false
        setPickupScale(false, animated: false)
    }

    /// Scales the entire glass card cleanly around its center during drag pickup.
    func setPickupScale(_ lifted: Bool, animated: Bool) {
        guard isPickupScaled != lifted else { return }
        isPickupScaled = lifted
        guard let layer = cardWrapper.layer else { return }

        let targetTransform = lifted ? centeredScaleTransform(1.03) : CATransform3DIdentity
        if animated {
            let currentTransform = layer.presentation()?.transform ?? layer.transform
            layer.removeAnimation(forKey: "widgetPickupScale")
            layer.transform = targetTransform

            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = NSValue(caTransform3D: currentTransform)
            anim.toValue = NSValue(caTransform3D: targetTransform)
            anim.duration = lifted ? 0.18 : 0.22
            anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            layer.add(anim, forKey: "widgetPickupScale")
        } else {
            layer.removeAnimation(forKey: "widgetPickupScale")
            layer.transform = targetTransform
        }
    }

    private func centeredScaleTransform(_ scale: CGFloat) -> CATransform3D {
        let cx = cardWrapper.bounds.width * 0.5
        let cy = cardWrapper.bounds.height * 0.5
        var transform = CATransform3DIdentity
        transform = CATransform3DTranslate(transform, cx, cy, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -cx, -cy, 0)
        return transform
    }

    /// Updates native macOS 26+ `NSGlassEffectView` hosting across all widget themes
    /// (Clear, Tinted, Default, Dark). Returns whether native Liquid Glass is active.
    @discardableResult
    func applySurface(
        appearance: ResolvedWidgetAppearance,
        cornerRadius: CGFloat,
        glassTintColor: NSColor?
    ) -> Bool {
        activeCornerRadius = cornerRadius
        if #available(macOS 26.0, *), appearance.usesNativeLiquidGlass {
            let glass: NSGlassEffectView
            if let existing = glassViewStorage as? NSGlassEffectView {
                glass = existing
            } else {
                glass = NSGlassEffectView()
                glass.translatesAutoresizingMaskIntoConstraints = false
                glassViewStorage = glass
            }
            glass.style = appearance.glassIsClearStyle ? .clear : .regular
            glass.cornerRadius = cornerRadius
            glass.appearance = NSAppearance(named: appearance.prefersDarkAppearance ? .darkAqua : .aqua)
            glass.tintColor = glassTintColor

            if !isUsingNativeGlass {
                hostedView.removeFromSuperview()
                glass.contentView = hostedView
                if glass.superview !== cardWrapper {
                    cardWrapper.addSubview(glass)
                    NSLayoutConstraint.activate([
                        glass.leadingAnchor.constraint(equalTo: cardWrapper.leadingAnchor),
                        glass.trailingAnchor.constraint(equalTo: cardWrapper.trailingAnchor),
                        glass.topAnchor.constraint(equalTo: cardWrapper.topAnchor),
                        glass.bottomAnchor.constraint(equalTo: cardWrapper.bottomAnchor)
                    ])
                }
                isUsingNativeGlass = true
            }
            setAmbientShadowEnabled(true)
            return true
        }

        if isUsingNativeGlass {
            if #available(macOS 26.0, *), let glass = glassViewStorage as? NSGlassEffectView {
                glass.contentView = nil
                glass.removeFromSuperview()
            }
            mountHostedViewDirectly()
            isUsingNativeGlass = false
        }
        setAmbientShadowEnabled(false)
        return false
    }

    private func setAmbientShadowEnabled(_ enabled: Bool) {
        ambientShadowEnabled = enabled
        staticShadowLayer.isHidden = !enabled
        if enabled {
            updateAmbientShadowPath()
        } else {
            staticShadowLayer.contents = nil
            lastShadowKey = nil
        }
    }

    /// Pre-renders the ambient drop shadow into a static punched-out bitmap once per card size
    /// so CoreAnimation never re-runs a live 9 pt Gaussian shadow blur when subviews update.
    private func updateAmbientShadowPath() {
        guard ambientShadowEnabled else { return }
        let bounds = cardWrapper.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let inset = Self.stageInset
        let key = (
            width: Int(bounds.width.rounded()),
            height: Int(bounds.height.rounded()),
            radius: Int(activeCornerRadius.rounded()),
            scale: Int((scale * 10).rounded())
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        staticShadowLayer.frame = bounds.insetBy(dx: -inset, dy: -inset)
        staticShadowLayer.contentsScale = scale
        if lastShadowKey?.width != key.width
            || lastShadowKey?.height != key.height
            || lastShadowKey?.radius != key.radius
            || lastShadowKey?.scale != key.scale {
            lastShadowKey = key
            staticShadowLayer.contents = Self.renderStaticShadowImage(
                cardSize: bounds.size,
                inset: inset,
                cornerRadius: activeCornerRadius,
                scale: scale
            )
        }
        CATransaction.commit()
    }

    private static func renderStaticShadowImage(
        cardSize: CGSize,
        inset: CGFloat,
        cornerRadius: CGFloat,
        scale: CGFloat
    ) -> CGImage? {
        let totalW = cardSize.width + inset * 2
        let totalH = cardSize.height + inset * 2
        let pxW = max(1, Int((totalW * scale).rounded()))
        let pxH = max(1, Int((totalH * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pxW,
                  height: pxH,
                  bitsPerComponent: 8,
                  bytesPerRow: pxW * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        ctx.scaleBy(x: scale, y: scale)
        let cardRect = CGRect(x: inset, y: inset, width: cardSize.width, height: cardSize.height)
        let clampedRadius = min(cornerRadius, min(cardSize.width, cardSize.height) * 0.5)
        let cardPath = RoundedRectangle(cornerRadius: clampedRadius, style: .continuous)
            .path(in: cardRect)
            .cgPath

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -3),
            blur: 14,
            color: NSColor.black.withAlphaComponent(0.16).cgColor
        )
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Punch out the interior squircle so the static shadow sits strictly outside Clear glass.
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.restoreGState()
        return ctx.makeImage()
    }

    private func mountHostedViewDirectly() {
        hostedView.removeFromSuperview()
        hostedView.translatesAutoresizingMaskIntoConstraints = false
        cardWrapper.addSubview(hostedView)
        NSLayoutConstraint.activate([
            hostedView.leadingAnchor.constraint(equalTo: cardWrapper.leadingAnchor),
            hostedView.trailingAnchor.constraint(equalTo: cardWrapper.trailingAnchor),
            hostedView.topAnchor.constraint(equalTo: cardWrapper.topAnchor),
            hostedView.bottomAnchor.constraint(equalTo: cardWrapper.bottomAnchor)
        ])
    }

    private func installHoverTracking() {
        if let hoverTrackingArea {
            cardWrapper.removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        cardWrapper.addTrackingArea(area)
        hoverTrackingArea = area
    }
}

/// Persists the floating desktop weather widget's visual card origin in `UserDefaults` and
/// resolves clamped screen coordinates across display layout changes.
struct WeatherWidgetPositionStore {
    static let originXKey = "WeatherWallpaper.desktopWidget.originX"
    static let originYKey = "WeatherWallpaper.desktopWidget.originY"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadOrigin() -> CGPoint? {
        guard defaults.object(forKey: Self.originXKey) != nil,
              defaults.object(forKey: Self.originYKey) != nil else {
            return nil
        }
        let x = defaults.double(forKey: Self.originXKey)
        let y = defaults.double(forKey: Self.originYKey)
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: x, y: y)
    }

    func saveOrigin(_ origin: CGPoint) {
        guard origin.x.isFinite, origin.y.isFinite else { return }
        defaults.set(Double(origin.x), forKey: Self.originXKey)
        defaults.set(Double(origin.y), forKey: Self.originYKey)
    }

    func clearOrigin() {
        defaults.removeObject(forKey: Self.originXKey)
        defaults.removeObject(forKey: Self.originYKey)
    }

    /// Resolves a visible screen origin for the widget card. Defaults to the top-right slot
    /// of the primary screen's visible frame (using Apple's 16 pt desktop widget margin).
    static func resolvedOrigin(
        saved: CGPoint?,
        widgetSize: CGSize = DesktopWidgetSize.small.cardSize,
        visibleFrames: [CGRect],
        defaultMargin: CGFloat = DesktopWidgetSnapping.edgeMargin
    ) -> CGPoint {
        guard let primaryFrame = visibleFrames.first else {
            return saved ?? CGPoint(x: defaultMargin, y: defaultMargin)
        }

        guard let saved, saved.x.isFinite, saved.y.isFinite else {
            let ideal = CGPoint(
                x: primaryFrame.maxX - widgetSize.width - defaultMargin,
                y: primaryFrame.maxY - widgetSize.height - defaultMargin
            )
            return DesktopWidgetSnapping.clamp(ideal, size: widgetSize, within: primaryFrame)
        }

        let targetFrame = bestScreenFrame(for: saved, widgetSize: widgetSize, visibleFrames: visibleFrames) ?? primaryFrame
        return DesktopWidgetSnapping.clamp(saved, size: widgetSize, within: targetFrame)
    }

    static func bestScreenFrame(
        for origin: CGPoint,
        widgetSize: CGSize,
        visibleFrames: [CGRect]
    ) -> CGRect? {
        let widgetRect = CGRect(origin: origin, size: widgetSize)
        let center = CGPoint(x: widgetRect.midX, y: widgetRect.midY)

        if let containing = visibleFrames.first(where: { $0.contains(center) }) {
            return containing
        }

        var bestOverlapFrame: CGRect?
        var bestOverlapArea: CGFloat = 0
        for frame in visibleFrames {
            let intersection = frame.intersection(widgetRect)
            if !intersection.isNull && !intersection.isEmpty {
                let area = intersection.width * intersection.height
                if area > bestOverlapArea {
                    bestOverlapArea = area
                    bestOverlapFrame = frame
                }
            }
        }
        if let bestOverlapFrame {
            return bestOverlapFrame
        }

        return visibleFrames.min { lhs, rhs in
            squaredDistance(from: center, to: lhs) < squaredDistance(from: center, to: rhs)
        }
    }

    /// Picks the active display's `visibleFrame` under `cursorLocation` during drag so moving
    /// across monitors is immediate and never sticky along screen edges.
    static func screenVisibleFrame(
        forCursor cursorLocation: CGPoint,
        fallbackOrigin: CGPoint,
        widgetSize: CGSize,
        screens: [(frame: CGRect, visibleFrame: CGRect)]
    ) -> CGRect? {
        if let match = screens.first(where: { $0.frame.contains(cursorLocation) }) {
            return match.visibleFrame
        }
        return bestScreenFrame(
            for: fallbackOrigin,
            widgetSize: widgetSize,
            visibleFrames: screens.map(\.visibleFrame)
        )
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let cx = min(max(point.x, rect.minX), rect.maxX)
        let cy = min(max(point.y, rect.minY), rect.maxY)
        let dx = point.x - cx
        let dy = point.y - cy
        return dx * dx + dy * dy
    }
}

/// Manages the lifecycle, native dragging & magnetic snapping, macOS Liquid Glass hosting,
/// screen position persistence, occlusion throttling, and right-click context menu for the
/// floating desktop weather widget.
@MainActor
final class WeatherWidgetController: NSObject {
    private static let peekHoverIntentDelayMs = 180

    private weak var model: AppModel?
    private let state: WeatherWidgetState
    private let positionStore: WeatherWidgetPositionStore
    private let openWidgetSettingsHandler: (@MainActor () -> Void)?
    private let openMainWindowHandler: (@MainActor () -> Void)?

    private(set) var panel: WeatherWidgetPanel?
    private var stageView: WeatherWidgetStageView?
    private var hostingView: WeatherWidgetHostingView<WeatherWidgetRootView>?
    private var snapPreviewPanel: WidgetSnapPreviewPanel?
    private let observerBox = WidgetObserverBox()
    private var dragNeighborFrames: [CGRect] = []
    private var dragGeneration: UInt64 = 0
    private var peekHoverTask: Task<Void, Never>?
    private var backdropSampleTask: Task<Void, Never>?
    private var isApplyingProgrammaticFrame = false
    private var isHostedInNativeGlass = false

    /// Emits `(cardFrame, screenFrame)` whenever the visible card moves or resizes.
    var onCardFrameChanged: (((cardFrame: CGRect, screenFrame: CGRect)?) -> Void)?

    var isVisible: Bool { panel?.isVisible == true }
    var isOccluded: Bool { state.isOccluded }

    /// Current visual card frame in AppKit global screen coordinates (excluding stage padding).
    var currentCardFrame: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        return Self.cardFrame(fromWindowFrame: panel.frame, cardSize: state.configuration.size.cardSize)
    }

    init(
        model: AppModel,
        positionStore: WeatherWidgetPositionStore = WeatherWidgetPositionStore(),
        openWidgetSettings: (@MainActor () -> Void)? = nil,
        openMainWindow: (@MainActor () -> Void)? = nil
    ) {
        self.model = model
        self.state = model.desktopWidgetState
        self.positionStore = positionStore
        self.openWidgetSettingsHandler = openWidgetSettings
        self.openMainWindowHandler = openMainWindow
        super.init()
    }

    func syncVisibility(enabled: Bool) {
        if enabled {
            show()
        } else {
            hide()
        }
    }

    func show() {
        let panel = ensurePanel()
        applyConfigurationAndSurface(repositionFromSaved: true)
        panel.orderFrontRegardless()
        // Re-apply sharingType after ordering in so WindowServer registers the capture policy.
        panel.applyScreenCapturePrivacy(state.configuration.hideFromScreenCapture)
        if panel.hasShadow {
            panel.invalidateShadow()
        }
        updateOcclusionState(for: panel)
        notifyCardFrameChanged()
    }

    func hide() {
        cancelPeekHover()
        backdropSampleTask?.cancel()
        backdropSampleTask = nil
        stageView?.cancelActiveDragIfNeeded()
        state.isDragging = false
        state.isHovered = false
        state.isPeekHoverConfirmed = false
        state.isOccluded = true
        snapPreviewPanel?.hide()
        panel?.orderOut(nil)
        onCardFrameChanged?(nil)
    }

    func stop() {
        cancelPeekHover()
        backdropSampleTask?.cancel()
        backdropSampleTask = nil
        stageView?.cancelActiveDragIfNeeded()
        state.isDragging = false
        state.isHovered = false
        state.isPeekHoverConfirmed = false
        state.isOccluded = true
        observerBox.removeAll()
        snapPreviewPanel?.orderOut(nil)
        snapPreviewPanel?.close()
        snapPreviewPanel = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        stageView = nil
        hostingView = nil
        onCardFrameChanged?(nil)
    }

    func applyConfigurationAndSurface(repositionFromSaved: Bool = false) {
        guard let panel else { return }
        let config = state.configuration
        let appearance = state.resolvedAppearance

        panel.applyFloatOnTop(config.floatOnTop || state.isDragging)
        panel.applyScreenCapturePrivacy(config.hideFromScreenCapture)

        let palette = WeatherWidgetTheme.theme(for: state.data.kind, isDaylight: state.data.isDaylight)
        let glassTintColor = palette.glassTintNSColor(
            for: appearance.surfaceMode,
            intensity: appearance.tintIntensity
        )

        let usingNativeGlass = stageView?.applySurface(
            appearance: appearance,
            cornerRadius: config.size.cornerRadius,
            glassTintColor: glassTintColor
        ) ?? false

        if usingNativeGlass != isHostedInNativeGlass {
            isHostedInNativeGlass = usingNativeGlass
            hostingView?.rootView = WeatherWidgetRootView(
                state: state,
                hostedInNativeGlass: usingNativeGlass
            )
        }

        // Disable WindowServer's shadow around macOS 26+ NSGlassEffectView so no 1px dark
        // perimeter outline appears around Liquid Glass.
        let wantsWindowShadow = !usingNativeGlass
        if panel.hasShadow != wantsWindowShadow {
            panel.hasShadow = wantsWindowShadow
        }

        let cardSize = config.size.cardSize
        let targetCardOrigin: CGPoint
        if repositionFromSaved {
            targetCardOrigin = WeatherWidgetPositionStore.resolvedOrigin(
                saved: positionStore.loadOrigin(),
                widgetSize: cardSize,
                visibleFrames: NSScreen.screens.map(\.visibleFrame)
            )
        } else {
            let currentCard = Self.cardFrame(
                fromWindowFrame: panel.frame,
                cardSize: panel.frame.insetBy(dx: WeatherWidgetStageView.stageInset, dy: WeatherWidgetStageView.stageInset).size
            )
            let anchored = CGPoint(x: currentCard.minX, y: currentCard.maxY - cardSize.height)
            targetCardOrigin = WeatherWidgetPositionStore.resolvedOrigin(
                saved: anchored,
                widgetSize: cardSize,
                visibleFrames: NSScreen.screens.map(\.visibleFrame)
            )
        }
        setWindowFrame(forCardOrigin: targetCardOrigin, cardSize: cardSize, animated: false)
        if panel.hasShadow {
            panel.invalidateShadow()
        }
        notifyCardFrameChanged()
    }

    func updateFloatOnTop(_ floatOnTop: Bool) {
        guard let panel else { return }
        panel.applyFloatOnTop(floatOnTop || state.isDragging)
        if panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func resetPosition() {
        positionStore.clearOrigin()
        guard panel != nil else { return }
        let cardSize = state.configuration.size.cardSize
        let origin = WeatherWidgetPositionStore.resolvedOrigin(
            saved: nil,
            widgetSize: cardSize,
            visibleFrames: NSScreen.screens.map(\.visibleFrame)
        )
        setWindowFrame(forCardOrigin: origin, cardSize: cardSize, animated: !state.isReduceMotion)
        notifyCardFrameChanged()
    }

    func reconcilePositionForScreens() {
        guard let panel, panel.isVisible else { return }
        applyConfigurationAndSurface(repositionFromSaved: true)
    }

    func reassertVisibilityAfterPolicyChange() {
        guard let panel, state.configuration.enabled else { return }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        } else {
            panel.applyFloatOnTop(state.configuration.floatOnTop || state.isDragging)
        }
        updateOcclusionState(for: panel)
    }

    // MARK: - Context Menu

    func makeContextMenu() -> NSMenu {
        let config = model?.desktopWidgetConfiguration ?? state.configuration

        let menu = NSMenu()
        menu.autoenablesItems = false

        let sizeMenu = NSMenu()
        sizeMenu.autoenablesItems = false
        for sizeOption in DesktopWidgetSize.allCases {
            let item = NSMenuItem(
                title: sizeOption.title,
                action: #selector(handleSelectSize(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = sizeOption.rawValue
            item.state = config.size == sizeOption ? .on : .off
            sizeMenu.addItem(item)
        }
        let sizeRoot = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        sizeRoot.submenu = sizeMenu
        menu.addItem(sizeRoot)

        let themeMenu = NSMenu()
        themeMenu.autoenablesItems = false
        for themeOption in DesktopWidgetThemePreference.allCases {
            let item = NSMenuItem(
                title: themeOption.title,
                action: #selector(handleSelectTheme(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = themeOption.rawValue
            item.state = config.theme == themeOption ? .on : .off
            themeMenu.addItem(item)
        }
        let themeRoot = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        themeRoot.submenu = themeMenu
        menu.addItem(themeRoot)

        menu.addItem(.separator())

        let anonymizeItem = NSMenuItem(
            title: "Anonymize Location",
            action: #selector(handleToggleAnonymizeLocation),
            keyEquivalent: ""
        )
        anonymizeItem.target = self
        anonymizeItem.state = config.anonymizeLocation ? .on : .off
        menu.addItem(anonymizeItem)

        let floatItem = NSMenuItem(
            title: "Float on Top",
            action: #selector(handleToggleFloatOnTop),
            keyEquivalent: ""
        )
        floatItem.target = self
        floatItem.state = config.floatOnTop ? .on : .off
        menu.addItem(floatItem)

        let lockItem = NSMenuItem(
            title: "Lock Position",
            action: #selector(handleToggleLockPosition),
            keyEquivalent: ""
        )
        lockItem.target = self
        lockItem.state = config.lockPosition ? .on : .off
        menu.addItem(lockItem)

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(
            title: "Refresh Weather",
            action: #selector(handleRefreshWeather),
            keyEquivalent: ""
        )
        refreshItem.target = self
        refreshItem.isEnabled = !(model?.isFetching ?? state.isRefreshing)
        menu.addItem(refreshItem)

        let editItem = NSMenuItem(
            title: "Edit Widget…",
            action: #selector(handleEditWidget),
            keyEquivalent: ""
        )
        editItem.target = self
        menu.addItem(editItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(
            title: "Close Widget",
            action: #selector(handleCloseWidget),
            keyEquivalent: ""
        )
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    @objc private func handleSelectSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let size = DesktopWidgetSize(rawValue: raw),
              let model else { return }
        var next = model.desktopWidgetConfiguration
        next.size = size
        model.setDesktopWidgetConfiguration(next)
    }

    @objc private func handleSelectTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let theme = DesktopWidgetThemePreference(rawValue: raw),
              let model else { return }
        var next = model.desktopWidgetConfiguration
        next.theme = theme
        model.setDesktopWidgetConfiguration(next)
    }

    @objc private func handleToggleAnonymizeLocation() {
        guard let model else { return }
        model.setDesktopWidgetAnonymizeLocation(!model.desktopWidgetAnonymizeLocation)
    }

    @objc private func handleToggleFloatOnTop() {
        guard let model else { return }
        model.setDesktopWidgetFloatOnTop(!model.desktopWidgetFloatOnTop)
    }

    @objc private func handleToggleLockPosition() {
        guard let model else { return }
        var next = model.desktopWidgetConfiguration
        next.lockPosition.toggle()
        model.setDesktopWidgetConfiguration(next)
    }

    @objc private func handleRefreshWeather() {
        guard let model else { return }
        if model.city != nil {
            model.refresh()
        } else {
            openMainWindowHandler?() ?? model.showMainWindow?()
        }
    }

    @objc private func handleEditWidget() {
        if let openWidgetSettingsHandler {
            openWidgetSettingsHandler()
        } else {
            SettingsWindowCoordinator.shared.openSettings(to: .desktopWidget)
        }
    }

    @objc private func handleCloseWidget() {
        model?.setDesktopWidgetEnabled(false)
    }

    // MARK: - Hover-Intent Debounce

    private func handleHoverChanged(_ hovered: Bool) {
        let needsHoverDimming = state.configuration.dimmingMode != .never
        let needsHoverPeek = state.configuration.anonymizeLocation && state.configuration.revealLocationOnHover
        guard needsHoverDimming || needsHoverPeek || state.isHovered || state.isPeekHoverConfirmed else {
            return
        }
        if state.isHovered != hovered {
            state.isHovered = hovered
        }
        cancelPeekHover()
        guard hovered, needsHoverPeek else {
            if state.isPeekHoverConfirmed {
                state.isPeekHoverConfirmed = false
            }
            return
        }
        peekHoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.peekHoverIntentDelayMs))
            guard let self, !Task.isCancelled, self.state.isHovered, !self.state.isDragging else { return }
            self.state.isPeekHoverConfirmed = true
        }
    }

    private func cancelPeekHover() {
        peekHoverTask?.cancel()
        peekHoverTask = nil
    }

    // MARK: - Interactive Drag & Magnetic Snapping

    private func handleDragBegan() {
        dragGeneration &+= 1
        cancelPeekHover()
        state.isPeekHoverConfirmed = false
        state.isDragging = true
        dragNeighborFrames = DesktopWidgetSnapping.liveNeighborWidgetAppKitFrames()
        panel?.level = .floating
        panel?.orderFrontRegardless()
        stageView?.setPickupScale(true, animated: !state.isReduceMotion)
    }

    private func handleDragMoved(proposedCardOrigin: CGPoint, cursorLocation: NSPoint, bypassSnap: Bool) {
        guard let panel else { return }
        let cardSize = state.configuration.size.cardSize
        let screenMetrics = NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let targetVisible = WeatherWidgetPositionStore.screenVisibleFrame(
            forCursor: cursorLocation,
            fallbackOrigin: proposedCardOrigin,
            widgetSize: cardSize,
            screens: screenMetrics
        ) ?? CGRect(x: 0, y: 0, width: 1440, height: 875)

        let clampedFree = DesktopWidgetSnapping.clamp(proposedCardOrigin, size: cardSize, within: targetVisible)
        setWindowFrame(forCardOrigin: clampedFree, cardSize: cardSize, animated: false)

        let snapActive = state.configuration.snapToGrid && !bypassSnap
        let snapResult = DesktopWidgetSnapping.snap(
            proposedOrigin: clampedFree,
            widgetSize: cardSize,
            screenVisibleFrame: targetVisible,
            neighborFrames: dragNeighborFrames,
            snapEnabled: snapActive
        )

        if snapActive && snapResult.didSnap {
            let preview = ensureSnapPreviewPanel()
            preview.show(
                at: snapResult.rect(for: cardSize),
                cornerRadius: state.configuration.size.cornerRadius,
                animated: !state.isReduceMotion
            )
            panel.orderFrontRegardless()
        } else {
            snapPreviewPanel?.hide()
        }
    }

    private func handleDragEnded(proposedCardOrigin: CGPoint, cursorLocation: NSPoint, bypassSnap: Bool) {
        snapPreviewPanel?.hide()
        let generation = dragGeneration
        let cardSize = state.configuration.size.cardSize
        let screenMetrics = NSScreen.screens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let targetVisible = WeatherWidgetPositionStore.screenVisibleFrame(
            forCursor: cursorLocation,
            fallbackOrigin: proposedCardOrigin,
            widgetSize: cardSize,
            screens: screenMetrics
        ) ?? CGRect(x: 0, y: 0, width: 1440, height: 875)

        let snapActive = state.configuration.snapToGrid && !bypassSnap
        let snapResult = DesktopWidgetSnapping.snap(
            proposedOrigin: proposedCardOrigin,
            widgetSize: cardSize,
            screenVisibleFrame: targetVisible,
            neighborFrames: dragNeighborFrames,
            snapEnabled: snapActive
        )
        dragNeighborFrames = []

        let finalOrigin = snapResult.origin
        positionStore.saveOrigin(finalOrigin)
        stageView?.setPickupScale(false, animated: !state.isReduceMotion)

        let shouldAnimate = snapResult.didSnap && !state.isReduceMotion
        state.isDragging = false

        setWindowFrame(forCardOrigin: finalOrigin, cardSize: cardSize, animated: shouldAnimate) { [weak self] in
            guard let self, self.dragGeneration == generation, !self.state.isDragging else { return }
            self.panel?.applyFloatOnTop(self.state.configuration.floatOnTop)
            if self.state.configuration.floatOnTop {
                self.panel?.orderFrontRegardless()
            }
            self.notifyCardFrameChanged()
        }
    }

    private func handleDoubleClick() {
        switch state.configuration.doubleClickAction {
        case .openApp:
            openMainWindowHandler?() ?? model?.showMainWindow?()
        case .refresh:
            handleRefreshWeather()
        case .toggleLocation:
            handleToggleAnonymizeLocation()
        case .none:
            break
        }
    }

    // MARK: - Panel Construction & Geometry

    private func ensurePanel() -> WeatherWidgetPanel {
        if let panel { return panel }

        let cardSize = state.configuration.size.cardSize
        let cardOrigin = WeatherWidgetPositionStore.resolvedOrigin(
            saved: positionStore.loadOrigin(),
            widgetSize: cardSize,
            visibleFrames: NSScreen.screens.map(\.visibleFrame)
        )
        let windowFrame = Self.windowFrame(forCardOrigin: cardOrigin, cardSize: cardSize)
        let newPanel = WeatherWidgetPanel(
            contentRect: windowFrame,
            floatOnTop: state.configuration.floatOnTop
        )

        let rootView = WeatherWidgetRootView(state: state, hostedInNativeGlass: false)
        let hosting = WeatherWidgetHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.menuProvider = { [weak self] in
            self?.makeContextMenu() ?? NSMenu()
        }

        let stage = WeatherWidgetStageView(hostedView: hosting)
        stage.frame = NSRect(origin: .zero, size: windowFrame.size)
        stage.autoresizingMask = [.width, .height]
        stage.menuProvider = { [weak self] in
            self?.makeContextMenu() ?? NSMenu()
        }
        stage.canDrag = { [weak self] in
            !(self?.state.configuration.lockPosition ?? false)
        }
        stage.onHoverChanged = { [weak self] hovered in
            self?.handleHoverChanged(hovered)
        }
        stage.onDoubleClick = { [weak self] in
            self?.handleDoubleClick()
        }
        stage.onDragBegan = { [weak self] in
            self?.handleDragBegan()
        }
        stage.onDragMoved = { [weak self] origin, cursor, bypassSnap in
            self?.handleDragMoved(proposedCardOrigin: origin, cursorLocation: cursor, bypassSnap: bypassSnap)
        }
        stage.onDragEnded = { [weak self] origin, cursor, bypassSnap in
            self?.handleDragEnded(proposedCardOrigin: origin, cursorLocation: cursor, bypassSnap: bypassSnap)
        }

        newPanel.contentView = stage
        installPanelObservers(for: newPanel)

        hostingView = hosting
        stageView = stage
        panel = newPanel
        return newPanel
    }

    private func ensureSnapPreviewPanel() -> WidgetSnapPreviewPanel {
        if let snapPreviewPanel { return snapPreviewPanel }
        let preview = WidgetSnapPreviewPanel()
        snapPreviewPanel = preview
        return preview
    }

    private func setWindowFrame(
        forCardOrigin cardOrigin: CGPoint,
        cardSize: CGSize,
        animated: Bool,
        completion: (@MainActor () -> Void)? = nil
    ) {
        guard let panel else {
            completion?()
            return
        }
        let targetFrame = Self.windowFrame(forCardOrigin: cardOrigin, cardSize: cardSize)
        guard panel.frame != targetFrame else {
            completion?()
            return
        }
        isApplyingProgrammaticFrame = true
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                panel.animator().setFrame(targetFrame, display: true)
            }, completionHandler: {
                Task { @MainActor in
                    completion?()
                }
            })
        } else {
            panel.setFrame(targetFrame, display: true)
            completion?()
        }
        isApplyingProgrammaticFrame = false
    }

    static func windowFrame(forCardOrigin cardOrigin: CGPoint, cardSize: CGSize) -> NSRect {
        let inset = WeatherWidgetStageView.stageInset
        return NSRect(
            x: cardOrigin.x - inset,
            y: cardOrigin.y - inset,
            width: cardSize.width + inset * 2,
            height: cardSize.height + inset * 2
        )
    }

    static func cardFrame(fromWindowFrame windowFrame: NSRect, cardSize: CGSize) -> CGRect {
        let inset = WeatherWidgetStageView.stageInset
        return CGRect(
            x: windowFrame.minX + inset,
            y: windowFrame.minY + inset,
            width: cardSize.width,
            height: cardSize.height
        )
    }

    private func installPanelObservers(for panel: WeatherWidgetPanel) {
        observerBox.removeAll()
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter

        let moveToken = center.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel, !self.isApplyingProgrammaticFrame, !self.state.isDragging else { return }
                let card = Self.cardFrame(fromWindowFrame: panel.frame, cardSize: self.state.configuration.size.cardSize)
                self.positionStore.saveOrigin(card.origin)
                self.notifyCardFrameChanged()
            }
        }

        let occlusionToken = center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                self.updateOcclusionState(for: panel)
            }
        }

        let screenToken = center.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                self.updateOcclusionState(for: panel)
                self.notifyCardFrameChanged()
            }
        }

        let spaceToken = workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel else { return }
                self.updateOcclusionState(for: panel)
                self.refreshBackdropColor()
            }
        }

        observerBox.add(center: center, token: moveToken)
        observerBox.add(center: center, token: occlusionToken)
        observerBox.add(center: center, token: screenToken)
        observerBox.add(center: workspace, token: spaceToken)
    }

    private func updateOcclusionState(for panel: WeatherWidgetPanel) {
        let occluded = !panel.isVisible || !panel.occlusionState.contains(.visible)
        if state.isOccluded != occluded {
            state.isOccluded = occluded
        }
    }

    private func notifyCardFrameChanged() {
        refreshBackdropColor()
        guard let card = currentCardFrame,
              let screenFrame = (panel?.screen ?? NSScreen.screens.first)?.frame else {
            onCardFrameChanged?(nil)
            return
        }
        onCardFrameChanged?((cardFrame: card, screenFrame: screenFrame))
    }

    /// Updates `state.backdropColor` for Clear Liquid Glass optics using the app's live sky
    /// when `Weather Wallpaper` is running or public `NSWorkspace` desktop picture APIs otherwise.
    func refreshBackdropColor() {
        backdropSampleTask?.cancel()
        backdropSampleTask = nil

        guard case .clear = state.resolvedAppearance.surfaceMode,
              !state.systemAppearance.reduceTransparency else {
            if state.backdropColor != nil {
                state.backdropColor = nil
            }
            return
        }

        guard let screen = panel?.screen ?? NSScreen.screens.first else {
            if state.backdropColor != nil {
                state.backdropColor = nil
            }
            return
        }

        let cardSize = state.configuration.size.cardSize
        let cardFrame: CGRect
        if let current = currentCardFrame {
            cardFrame = current
        } else if let panel {
            cardFrame = Self.cardFrame(fromWindowFrame: panel.frame, cardSize: cardSize)
        } else {
            let origin = WeatherWidgetPositionStore.resolvedOrigin(
                saved: positionStore.loadOrigin(),
                widgetSize: cardSize,
                visibleFrames: NSScreen.screens.map(\.visibleFrame)
            )
            cardFrame = CGRect(origin: origin, size: cardSize)
        }

        let normalized = DesktopBackdropColorResolver.normalizedTopLeftRect(
            cardFrame: cardFrame,
            in: screen.frame
        )

        if let skyColor = model?.currentDesktopSkyColor(normalizedY: Double(normalized.midY)) {
            if !Self.backdropColorsClose(state.backdropColor, skyColor) {
                state.backdropColor = skyColor
            }
            return
        }

        backdropSampleTask = Task { @MainActor [weak self] in
            let sampled = await DesktopBackdropColorResolver.sampleSystemDesktopColor(
                cardFrame: cardFrame,
                screen: screen
            )
            guard let self, !Task.isCancelled else { return }
            if !Self.backdropColorsClose(self.state.backdropColor, sampled) {
                self.state.backdropColor = sampled
            }
        }
    }

    private static func backdropColorsClose(_ lhs: WidgetRGBColor?, _ rhs: WidgetRGBColor?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (a?, b?):
            return abs(a.red - b.red) < 0.008
                && abs(a.green - b.green) < 0.008
                && abs(a.blue - b.blue) < 0.008
        default:
            return false
        }
    }
}

private final class WidgetObserverBox {
    private var entries: [(NotificationCenter, NSObjectProtocol)] = []

    func add(center: NotificationCenter, token: NSObjectProtocol) {
        entries.append((center, token))
    }

    func removeAll() {
        for (center, token) in entries {
            center.removeObserver(token)
        }
        entries.removeAll()
    }

    deinit {
        removeAll()
    }
}
