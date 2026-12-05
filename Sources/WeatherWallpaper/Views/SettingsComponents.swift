import AppKit
import SwiftUI

/// Renders an Apple Icon Composer exported `.icon` imageset for Settings sidebar tabs
/// (22×22) and detail headers (48×48), falling back cleanly to an SF Symbol in headless tests.
struct SettingsCustomIconView: View {
    let assetName: String
    let fallbackSymbol: String
    let size: CGFloat
    var dimmed: Bool = false

    static func resolvedImage(named assetName: String) -> NSImage? {
        if let image = NSImage(named: NSImage.Name(assetName)) {
            return image
        }
        #if SWIFT_PACKAGE
        if let image = Bundle.module.image(forResource: NSImage.Name(assetName)) {
            return image
        }
        #else
        if let image = Bundle.main.image(forResource: NSImage.Name(assetName)) {
            return image
        }
        #endif
        return nil
    }

    var body: some View {
        Group {
            if let image = Self.resolvedImage(named: assetName) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.56, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .saturation(dimmed ? 0.15 : 1)
        .opacity(dimmed ? 0.48 : 1)
        .accessibilityHidden(true)
    }
}

struct SettingsSidebarRow: View {
    let pane: SettingsPane
    var dimmed: Bool = false

    var body: some View {
        HStack(spacing: 9) {
            SettingsCustomIconView(
                assetName: pane.iconAssetName,
                fallbackSymbol: pane.systemImage,
                size: 22,
                dimmed: dimmed
            )
            Text(pane.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

struct SettingsPageHeader: View {
    let title: String
    let iconAssetName: String
    let fallbackSymbol: String
    var dimmed: Bool = false

    init(pane: SettingsPane, dimmed: Bool = false) {
        self.title = pane.title
        self.iconAssetName = pane.iconAssetName
        self.fallbackSymbol = pane.systemImage
        self.dimmed = dimmed
    }

    init(title: String, iconAssetName: String, fallbackSymbol: String, dimmed: Bool = false) {
        self.title = title
        self.iconAssetName = iconAssetName
        self.fallbackSymbol = fallbackSymbol
        self.dimmed = dimmed
    }

    var body: some View {
        Section {
            VStack(spacing: 8) {
                SettingsCustomIconView(
                    assetName: iconAssetName,
                    fallbackSymbol: fallbackSymbol,
                    size: 48,
                    dimmed: dimmed
                )
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.black.opacity(0.001))
                        .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
                )
                Text(title)
                    .font(.title3.bold())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

struct SettingsRowLabel: View {
    let title: String
    let systemImage: String
    var tint: Color = .secondary
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(isEnabled ? tint : .secondary)
                .frame(width: 20, alignment: .center)
            Text(title)
                .foregroundStyle(.primary)
        }
        .opacity(isEnabled ? 1 : 0.45)
    }
}

struct SettingsValueText: View {
    let text: String
    var width: CGFloat = 48
    @Environment(\.isEnabled) private var isEnabled

    init(_ text: String, width: CGFloat = 48) {
        self.text = text
        self.width = width
    }

    var body: some View {
        Text(text)
            .monospacedDigit()
            .foregroundStyle(isEnabled ? .secondary : .tertiary)
            .frame(width: width, alignment: .trailing)
    }
}

/// Renders a static pre-rendered app icon squircle (no live animation) for Settings previews
/// and the About pane, falling back gracefully when asset catalogs are unavailable.
struct AppIconPreviewImage: View {
    let key: AppIconKey
    let size: CGFloat

    var body: some View {
        Group {
            if let image = AppIconController.resolvedAssetImage(named: key.assetName) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else if let fallback = NSApp?.applicationIconImage {
                Image(nsImage: fallback)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "cloud.sun.fill")
                    .font(.system(size: size * 0.56, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Native macOS System Settings-style tile button for choosing a static app icon.
struct AppIconChoiceButton: View {
    let icon: StaticAppIcon
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    AppIconPreviewImage(key: .static(icon), size: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.black.opacity(0.001))
                                .shadow(color: .black.opacity(0.24), radius: 5, y: 2)
                        )
                    if isSelected {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.accentColor, lineWidth: 2.5)
                            .frame(width: 56, height: 56)
                    }
                }
                .frame(width: 58, height: 58)

                Text(icon.title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// Applies macOS 27's native Liquid Glass tabs picker style (capsule track + sliding glass lens),
/// falling back to a capsule-shaped segmented picker on earlier macOS versions.
struct NativeLiquidGlassTabsModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 27.0, *) {
            content
                .pickerStyle(.tabs)
                .buttonBorderShape(.capsule)
        } else {
            content
                .pickerStyle(.segmented)
                .buttonBorderShape(.capsule)
        }
    }
}

extension View {
    func nativeLiquidGlassTabs() -> some View {
        modifier(NativeLiquidGlassTabsModifier())
    }

    func pillButton() -> some View {
        buttonBorderShape(.capsule)
    }
}
