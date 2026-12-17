# Weather Wallpaper

A native macOS live-wallpaper app with persistent menu-bar weather, powered by SwiftUI, AppKit, Metal, Metal Performance Shaders, Open-Meteo, and Sparkle. Zero video loops, analytics, or location tracking.

> [!NOTE]
> **AI Disclosure:** This project is built with AI assistance. Code, shaders, and documentation are developed using AI tools under human direction and testing.

<p align="center">
  <a href="bento/weather-wallpaper-bento-16x10.png">
    <img src="bento/weather-wallpaper-bento-1600x1000.png" alt="Weather Wallpaper 16:10 feature overview" width="100%">
  </a>
</p>

## Highlights

- **Real-time Metal atmosphere:** Offline-baked 6-way volumetric cloud lightmaps relit dynamically in linear HDR (with 3D perspective cumulus clusters, backlit silver lining, atmospheric horizon haze, sweeping high cirrus, billowing storm canopies, and monumental portrait convective towers for *Towering Cumulus* and *Developing Thunderstorm*), plus golden/blue-hour lighting, snow, sleet, and fog.
- **Solar optics, lightning & astronomy:** Rotating six-point sun diffraction spikes with MPS Gaussian bloom, three-tier branching stepped-leader fractal lightning (128-segment trunk, up to 640 segments with tiled GPU rendering), topocentric 2048×1024 NASA/LROC moon across all eight phases, tinted stars, and shooting stars.
- **Layered rain & widget collisions:** Up to 5,200 multi-depth raindrops and up to 24 configurable rounded widget areas where drops splash off widget tops.
- **Moonlit notch haze:** Subtle nighttime atmospheric mist near the display notch (*Compact* or *Expanded* layout, adjustable intensity, desktop-only).
- **Persistent menu-bar weather:** Live icon and temperature in the menu bar with a native popover (click or optional hover-to-open) showing current conditions, wind, rainfall rate, six-hour forecast, 12/24-hour time, city switcher, and wallpaper controls. Closing the main window (`⌘W`) hides the Dock icon (configurable via *Show in Dock*) and keeps the app running in the menu bar; `⌘Q` quits and reveals your original desktop.
- **Native & power-aware:** 30 fps normally and 15 fps on battery, Low Power Mode, or Energy Saver; pauses automatically when occluded, sleeping, or inactive; respects Reduce Motion and Dim Flashing Lights. Never modifies macOS wallpaper, Lock Screen, or screen saver settings.

## Build & Run

Requires **macOS 14+** and **Xcode 16+** with the Metal toolchain (Xcode 26+ enables system Liquid Glass on macOS 26+). No Apple Development team or WeatherKit capability is required.

1. Open `WeatherWallpaper.xcodeproj`, select the **WeatherWallpaper** scheme, and run (uses ad-hoc *Sign to Run Locally*).
2. Choose **Live Weather → Choose City** and click **Apply Live Weather**, or pick any offline scene and click **Apply Scene**.

### Command-line build

```sh
xcodebuild -project WeatherWallpaper.xcodeproj -scheme WeatherWallpaper \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath DerivedData DEVELOPMENT_TEAM= build
```

Output: `DerivedData/Build/Products/Release/Weather Wallpaper.app` (`CODE_SIGNING_ALLOWED=NO` also works for local builds). **Open at login** is available in Settings once installed in `/Applications`.

## In-App Updates & Release Requirements

Weather Wallpaper uses [Sparkle 2](https://sparkle-project.org/) (`Weather Wallpaper → Check for Updates…`, **Settings → About → Software Updates**, and gentle reminders in menu-bar mode) pinned to the signed multi-channel feed at `https://raw.githubusercontent.com/tixtixtixtix/weather-wallpaper/main/appcast.xml`, with automatic daily checks, pre-extraction archive verification (`SUVerifyUpdateBeforeExtraction = true`), signed feed verification (`SURequireSignedFeed = true`), and explicit user consent required before installing (`SUAllowsAutomaticUpdates = false`).

To publish a release that Sparkle trusts and installs automatically:

1. **Bump versions:** Increment both `MARKETING_VERSION` (`CFBundleShortVersionString`, e.g. `1.0.3`) and `CURRENT_PROJECT_VERSION` (`CFBundleVersion`, e.g. `4`) in `WeatherWallpaper.xcodeproj`.
2. **Build, package, sign & update `appcast.xml`:** Run `Scripts/release.sh` (uses your Ed25519 signing key at `~/.config/weather-wallpaper/release-ed25519.key` matching `SUPublicEDKey` in `Configuration/Info.plist`):
   ```sh
   Scripts/release.sh
   ```
   Optional: pass `SPARKLE_NOTES_FILE=notes.md` to embed Markdown release notes inline in the signed appcast, and `SPARKLE_CHANNEL=beta` (auto-set when the version contains `-`) for prereleases. The script merges the new item into the repository's `appcast.xml` so stable and `beta` channels coexist, signs both the archive and `appcast.xml`, and writes `dist/WeatherWallpaper-X.Y.Z.zip`.
3. **Publish on GitHub:** Create release tag `vX.Y.Z` on `tixtixtixtix/weather-wallpaper` (marking prereleases as *Pre-release*), upload `dist/WeatherWallpaper-X.Y.Z.zip`, and commit/push the updated `appcast.xml` to `main`. Sparkle verifies the EdDSA feed signature, the archive signature before extraction, and the app's code signature before atomically replacing and relaunching the app.

## Weather Data, Privacy & Credits

- **Provider:** Model-derived conditions and six-hour forecasts from [Open-Meteo](https://open-meteo.com/) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), [licence & sources](https://open-meteo.com/en/licence)), refreshed every 15 minutes with offline caching and exponential backoff. The public keyless endpoint is for eligible non-commercial use; commercial distribution requires an appropriate [plan](https://open-meteo.com/en/pricing).
- **Privacy:** City search uses Apple Maps; only your selected city and cached forecast stay on your Mac. No continuous location tracking or app-owned servers.
- **Lunar imagery & shaders:** 2048×1024 moon map from NASA / LROC; original Metal shaders and cloud artwork. Full attributions live in [`AssetCredits.md`](Sources/WeatherWallpaper/Resources/AssetCredits.md).

## Tests & Diagnostics

```sh
# Unit and offscreen GPU tests (no network required)
swift test

# Optional single live Open-Meteo request
WEATHER_WALLPAPER_LIVE_WEATHER=1 swift test

# Render 36 weather/time stills and a 9-scene visual review sheet
WEATHER_WALLPAPER_RENDER_OUTPUT="$PWD/.build/scene-captures" swift test -c release
swift Scripts/CreateVisualReview.swift "$PWD/.build/scene-captures"

# Offline authoring helpers
swift Scripts/GenerateClouds.swift
swift Scripts/GenerateIcon.swift
```

Additional opt-in GPU diagnostic flags (such as `WEATHER_WALLPAPER_GPU_TIMING=1`, `WEATHER_WALLPAPER_LIGHTNING_REVIEW`, `WEATHER_WALLPAPER_RAIN_REVIEW`, `WEATHER_WALLPAPER_MOONLIT_HAZE_REVIEW`, `WEATHER_WALLPAPER_CLOUD_HISTORY_REVIEW=1`, and `WEATHER_WALLPAPER_LEGACY_SKY=1`) are defined in `Tests/WeatherWallpaperTests/RenderingTests.swift`.

---

*Weather Wallpaper is an original artistic visualization built with public macOS APIs, not extracted Apple assets and not a source of weather warnings or safety information.*
