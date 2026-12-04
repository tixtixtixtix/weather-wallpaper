import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@ViewBuilder
func weatherGlyph(_ name: String, size: CGFloat) -> some View {
    switch name {
    case "cloud.sun.fill":
        Image(systemName: name)
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color(red: 0.46, green: 0.59, blue: 0.76), Color(red: 1.0, green: 0.68, blue: 0.05))
            .font(.system(size: size))
    case "sun.max.fill":
        Image(systemName: name)
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color(red: 1.0, green: 0.64, blue: 0.02))
            .font(.system(size: size))
    case "cloud.rain.fill":
        Image(systemName: name)
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color(red: 0.45, green: 0.57, blue: 0.72), Color(red: 0.06, green: 0.54, blue: 0.94))
            .font(.system(size: size))
    case "moon.stars.fill":
        Image(systemName: name)
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color(red: 0.27, green: 0.35, blue: 0.78), Color(red: 0.96, green: 0.72, blue: 0.14))
            .font(.system(size: size))
    default:
        Image(systemName: name)
            .symbolRenderingMode(.multicolor)
            .font(.system(size: size))
    }
}

@MainActor
func renderView<V: View>(_ view: V, scale: CGFloat, to path: String) {
    let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
    renderer.scale = scale
    guard let cg = renderer.cgImage else {
        fputs("Failed to render \(path)\n", stderr)
        exit(1)
    }
    let url = URL(fileURLWithPath: path)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        exit(1)
    }
    CGImageDestinationAddImage(dest, cg, nil)
    guard CGImageDestinationFinalize(dest) else { exit(1) }
    print("wrote \(path) \(cg.width)x\(cg.height)")
}

@main
struct RenderCompactUI {
    @MainActor
    static func main() {
        let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "bento/assets"

        // 1. Compact wide 6-Hour Menu Bar Forecast Strip for Bento c2 (1488x320)
        // Compact height (~220px at 3x) so scale ~ 0.85 -> smallest 14pt text = 36px on 4K canvas!
        let hours: [(String, String, String)] = [
            ("2 PM", "cloud.sun.fill", "19°"),
            ("3 PM", "sun.max.fill", "20°"),
            ("4 PM", "cloud.sun.fill", "18°"),
            ("5 PM", "cloud.rain.fill", "16°"),
            ("6 PM", "cloud.rain.fill", "15°"),
            ("7 PM", "moon.stars.fill", "13°"),
        ]
        let forecastBar = HStack(spacing: 14) {
            HStack(spacing: 8) {
                weatherGlyph("cloud.sun.fill", size: 28)
                Text("19°")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.13))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Capsule().fill(.white))

            HStack(spacing: 18) {
                ForEach(Array(hours.enumerated()), id: \.offset) { _, h in
                    VStack(spacing: 4) {
                        Text(h.0)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(red: 0.44, green: 0.46, blue: 0.50))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                        HStack(spacing: 5) {
                            weatherGlyph(h.1, size: 17)
                            Text(h.2)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.13))
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .fixedSize()
                    }
                    .frame(minWidth: 64)
                    .fixedSize()
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(
            Capsule()
                .fill(Color(red: 0.949, green: 0.957, blue: 0.973))
        )
        .fixedSize()
        .padding(8)
        renderView(forecastBar, scale: 3.0, to: "\(outDir)/ui-forecast-bar.png")

        // 2. Compact City Search Pill for Carousel wall-s3 right panel (~568px wide)
        let carouselSearch = HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color(red: 0.14, green: 0.45, blue: 0.86))
            Text("Reykjavík, Iceland")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.13))
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
        .fixedSize()
        .background(Capsule().fill(Color.white.opacity(0.96)))
        .padding(8)
        renderView(carouselSearch, scale: 3.0, to: "\(outDir)/ui-city-search-carousel.png")

        // 3. Phone-legible Upright Menu Popover for Carousel p4-tall (568x890)
        let compactHours: [(String, String, String, String, Bool)] = [
            ("2 PM", "cloud.sun.fill", "19°", "10%", false),
            ("4 PM", "cloud.rain.fill", "16°", "45%", true),
            ("6 PM", "moon.stars.fill", "13°", "15%", false),
        ]
        let tallPopover = VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("San Francisco")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                        .lineLimit(1)
                    Text("13:45 · Local")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color(red: 0.44, green: 0.46, blue: 0.50))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color(red: 0.34, green: 0.37, blue: 0.42))
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("19°")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.13))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("Partly Cloudy")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color(red: 0.24, green: 0.26, blue: 0.30))
                        .lineLimit(1)
                }
                Spacer()
                weatherGlyph("cloud.sun.fill", size: 46)
            }

            Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)

            HStack(spacing: 0) {
                ForEach(Array(compactHours.enumerated()), id: \.offset) { _, h in
                    VStack(spacing: 7) {
                        Text(h.0)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color(red: 0.44, green: 0.46, blue: 0.50))
                            .monospacedDigit()
                            .lineLimit(1)
                        weatherGlyph(h.1, size: 22)
                            .frame(height: 24)
                        Text(h.2)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                            .monospacedDigit()
                            .lineLimit(1)
                        Text(h.3)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(h.4 ? Color(red: 0.11, green: 0.44, blue: 0.85) : Color(red: 0.52, green: 0.55, blue: 0.60))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)

            HStack {
                Text("Animate")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                    .lineLimit(1)
                Spacer()
                ZStack(alignment: .trailing) {
                    Capsule()
                        .fill(Color(red: 0.15, green: 0.48, blue: 0.90))
                        .frame(width: 44, height: 26)
                    Circle()
                        .fill(.white)
                        .frame(width: 22, height: 22)
                        .padding(2)
                }
            }
        }
        .padding(18)
        .frame(width: 252)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.955, green: 0.963, blue: 0.978))
        )
        .padding(10)
        renderView(tallPopover, scale: 3.0, to: "\(outDir)/ui-menu-card-tall.png")

        // 4. Bold Landscape Menu Popover Stage for 3D Tilt in Bento r2 (1108x496 top-right peek)
        // Wide ~410x245 pt at 3x -> 1230x735 px; min_text_pt = 16 pt so even tilted in 1108x496 text >= 26 px!
        let landscapePopover = VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("San Francisco")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.13))
                        .lineLimit(1)
                    Text("13:45 · Partly Cloudy")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer()
                HStack(spacing: 12) {
                    weatherGlyph("cloud.sun.fill", size: 44)
                    Text("19°")
                        .font(.system(size: 46, weight: .light))
                        .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.13))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }

            Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)

            HStack(spacing: 18) {
                Label("14 km/h", systemImage: "wind")
                Label("0.2 mm/h", systemImage: "drop")
                Spacer()
                Text("Open-Meteo")
                    .foregroundStyle(Color(red: 0.11, green: 0.44, blue: 0.85))
            }
            .font(.system(size: 16, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Color(red: 0.36, green: 0.39, blue: 0.44))

            HStack {
                Text("Animate Wallpaper")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                    .lineLimit(1)
                Spacer()
                ZStack(alignment: .trailing) {
                    Capsule()
                        .fill(Color(red: 0.15, green: 0.48, blue: 0.90))
                        .frame(width: 48, height: 28)
                    Circle()
                        .fill(.white)
                        .frame(width: 24, height: 24)
                        .padding(2)
                }
            }
        }
        .padding(22)
        .frame(width: 416)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color(red: 0.960, green: 0.968, blue: 0.982))
        )
        .padding(14)
        renderView(landscapePopover, scale: 3.0, to: "\(outDir)/ui-menu-stage.png")
    }
}
