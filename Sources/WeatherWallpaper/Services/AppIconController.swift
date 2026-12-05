import AppKit

/// Applies discrete static app icon images to `NSApp.applicationIconImage` without live animation.
/// Deduplicates updates by `AppIconKey` and frames full-bleed Icon Composer exports onto the
/// standard macOS Dock canvas (~9.8% inset + subtle drop shadow).
@MainActor
final class AppIconController {
    /// Standard macOS app icon inset ratio matching system apps (824x824 tile inside 1024x1024 canvas).
    nonisolated static let standardDockInsetFraction: CGFloat = 100.0 / 1024.0
    nonisolated static let dockCanvasPixels = 512

    private let loadAssetImage: @MainActor (String) -> NSImage?
    private let applyIcon: @MainActor (NSImage?) -> Void

    private(set) var lastAppliedKey: AppIconKey?
    private var cachedFramedIcon: (key: AppIconKey, image: NSImage)?

    init(
        loadAssetImage: @escaping @MainActor (String) -> NSImage? = AppIconController.resolvedAssetImage(named:),
        applyIcon: @escaping @MainActor (NSImage?) -> Void = { NSApp.applicationIconImage = $0 }
    ) {
        self.loadAssetImage = loadAssetImage
        self.applyIcon = applyIcon
    }

    /// Updates the Dock/application icon only when the discrete `AppIconKey` changes.
    func apply(key: AppIconKey) {
        guard key != lastAppliedKey else { return }
        lastAppliedKey = key

        guard let rawImage = loadAssetImage(key.assetName) else {
            cachedFramedIcon = nil
            applyIcon(nil)
            return
        }

        let framed = Self.dockFramedImage(from: rawImage, canvasPixels: Self.dockCanvasPixels)
        cachedFramedIcon = (key, framed)
        applyIcon(framed)
    }

    /// Re-applies the active icon after transitioning activation policy back to `.regular`
    /// so macOS Dock does not briefly revert to the static bundle icon.
    func reapplyForDockVisibility() {
        guard let cachedFramedIcon else { return }
        applyIcon(cachedFramedIcon.image)
    }

    private static var packageImageCache: [String: NSImage] = [:]

    /// Loads the full-bleed squircle artwork for Settings previews and Dock compositing.
    static func resolvedAssetImage(named assetName: String) -> NSImage? {
        if let image = NSImage(named: NSImage.Name(assetName)) {
            return image
        }
        #if SWIFT_PACKAGE
        if let cached = packageImageCache[assetName] {
            return cached
        }
        if let image = Bundle.module.image(forResource: NSImage.Name(assetName)) {
            packageImageCache[assetName] = image
            return image
        }
        let imagesetSubdirectory = "Assets.xcassets/AppIcons/\(assetName).imageset"
        if let url = Bundle.module.url(forResource: "\(assetName)@2x", withExtension: "png", subdirectory: imagesetSubdirectory)
            ?? Bundle.module.url(forResource: "\(assetName)@1x", withExtension: "png", subdirectory: imagesetSubdirectory),
           let image = NSImage(contentsOf: url) {
            packageImageCache[assetName] = image
            return image
        }
        #else
        if let image = Bundle.main.image(forResource: NSImage.Name(assetName)) {
            return image
        }
        #endif
        return nil
    }

    /// Composites a full-bleed Icon Composer squircle onto the standard macOS Dock icon canvas
    /// with matching transparent margin (~9.8%) and soft elevation shadow.
    static func dockFramedImage(from source: NSImage, canvasPixels: Int = dockCanvasPixels) -> NSImage {
        let size = max(64, canvasPixels)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return source
        }

        let canvas = CGFloat(size)
        let inset = (canvas * standardDockInsetFraction).rounded()
        let tileRect = NSRect(x: inset, y: inset, width: canvas - inset * 2, height: canvas - inset * 2)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high

        let shadow = NSShadow()
        shadow.shadowColor = NSColor(srgbRed: 0, green: 0.01, blue: 0.05, alpha: 0.28)
        shadow.shadowBlurRadius = canvas * (28.0 / 1024.0)
        shadow.shadowOffset = NSSize(width: 0, height: -canvas * (14.0 / 1024.0))
        shadow.set()

        source.draw(
            in: tileRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )

        NSGraphicsContext.restoreGraphicsState()

        let result = NSImage(size: NSSize(width: canvas, height: canvas))
        result.addRepresentation(bitmap)
        return result
    }
}
