# Weather Wallpaper

A native macOS live-wallpaper app with persistent menu-bar weather, powered by SwiftUI, AppKit, Metal, Metal Performance Shaders, and Open-Meteo. Zero third-party dependencies, video loops, helper processes, analytics, or location tracking.

<p align="center">
  <a href="bento/weather-wallpaper-bento-16x10.png">
    <img src="bento/weather-wallpaper-bento-1600x1000.png" alt="Weather Wallpaper 16:10 feature overview" width="100%">
  </a>
</p>

## Highlights

- **Real-time Metal atmosphere** — Shared 128³ volumetric 3D cloud field, distant cirrus, ten WMO-inspired preview cloud families, convective towers (*Towering Cumulus* and *Developing Thunderstorm*), golden/blue-hour lighting, snow, sleet, and fog.
- **Solar optics, lightning & astronomy** — Rotating six-point sun diffraction spikes with MPS Gaussian bloom, 32-segment branching fractal lightning, topocentric 2048×1024 NASA/LROC moon across all eight phases, tinted stars, and shooting stars.
- **Layered rain & widget collisions** — Up to 5,200 multi-depth raindrops, 140 refracting lens droplets, and up to 24 configurable rounded widget areas where drops splash off widget tops.
- **Moonlit notch haze** — Subtle nighttime atmospheric mist near the display notch (*Compact* or *Expanded* layout, adjustable intensity, desktop-only).
- **Persistent menu-bar weather** — Live icon and temperature in the menu bar with a native popover (click or optional hover-to-open) showing current conditions, wind, rainfall rate, six-hour forecast, 12/24-hour time, city switcher, and wallpaper controls. Closing the main window (`⌘W`) hides the Dock icon (configurable via *Show in Dock*) and keeps the app running in the menu bar; `⌘Q` quits and reveals your original desktop.
- **Native & power-aware** — 30 fps normally and 15 fps on battery, Low Power Mode, or Energy Saver; pauses automatically when occluded, sleeping, or inactive; respects Reduce Motion and Dim Flashing Lights. Never modifies macOS wallpaper, Lock Screen, or screen saver settings.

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

Additional opt-in GPU diagnostic flags (such as `WEATHER_WALLPAPER_GPU_TIMING=1`, `WEATHER_WALLPAPER_RAIN_REVIEW`, `WEATHER_WALLPAPER_MOONLIT_HAZE_REVIEW`, `WEATHER_WALLPAPER_CLOUD_HISTORY_REVIEW=1`, and `WEATHER_WALLPAPER_LEGACY_SKY=1`) are defined in `Tests/WeatherWallpaperTests/RenderingTests.swift`.

---

*Weather Wallpaper is an original artistic visualization built with public macOS APIs—not extracted Apple assets and not a source of weather warnings or safety information.*
