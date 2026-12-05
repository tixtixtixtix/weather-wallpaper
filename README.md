# Weather Wallpaper

A native macOS live-wallpaper app with persistent menu-bar weather, powered by SwiftUI, AppKit, Metal, Metal Performance Shaders, and Open-Meteo. Zero third-party dependencies, video loops, helper processes, analytics, or location tracking.

<p align="center">
  <a href="bento/weather-wallpaper-bento-16x10.png">
    <img src="bento/weather-wallpaper-bento-1600x1000.png" alt="Weather Wallpaper 16:10 feature overview" width="100%">
  </a>
</p>

## Highlights

- **Real-time Metal atmosphere:** Shared 128³ volumetric 3D cloud field, distant cirrus, ten WMO-inspired preview cloud families, convective towers (*Towering Cumulus* and *Developing Thunderstorm*), golden/blue-hour lighting, snow, sleet, and fog.
- **Solar optics, lightning & astronomy:** Rotating six-point sun diffraction spikes with MPS Gaussian bloom, 32-segment branching fractal lightning, topocentric 2048×1024 NASA/LROC moon across all eight phases, tinted stars, and shooting stars.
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

Weather Wallpaper includes a zero-dependency, fail-closed GitHub Releases updater (`Weather Wallpaper → Check for Updates…` and **Settings → About → Software Updates**) pinned to `tixtixtixtix/weather-wallpaper`. For the updater to trust and install a new release automatically, the GitHub Release must satisfy:

- **Strict SemVer tag & bundle version:** Tag releases as `vX.Y.Z` (or `vX.Y.Z-beta.1` for opt-in prereleases). The extracted `Contents/Info.plist` must set `CFBundleIdentifier` to `com.weatherwallpaper.mac` and `CFBundleShortVersionString` to the exact same `X.Y.Z` (strictly newer than the installed app; drafts are always ignored).
- **Archive packaging:** Upload one macOS `.zip` containing a single top-level `Weather Wallpaper.app` bundle (e.g., `WeatherWallpaper-1.1.0.zip`, or architecture-tagged `-arm64.zip` / `-x86_64.zip` / `-universal.zip`; `.dSYM.zip` files are ignored):
  ```sh
  ditto -c -k --keepParent --norsrc "Weather Wallpaper.app" "WeatherWallpaper-1.1.0.zip"
  ```
- **SHA-256 digest:** GitHub automatically publishes an immutable `sha256:...` asset `digest` via the Releases API. Optionally also attach `SHA256SUMS.txt` or `<archive>.zip.sha256` (`shasum -a 256 WeatherWallpaper-1.1.0.zip > SHA256SUMS.txt`). Releases without a verifiable SHA-256 digest are rejected.
- **Cryptographic authenticity (one of the following is mandatory):**
  1. **Apple Developer ID signing (recommended):** Sign both the installed app and the release app with the same Apple Developer ID Team ID and Hardened Runtime (and notarize). The updater verifies the extracted bundle strictly against the running app's Team ID, bundle ID, and designated requirement via `Security.framework`.
  2. **Detached Ed25519 signature (for ad-hoc / open-source builds):** Embed a Base64-encoded 32-byte Curve25519 public key in `UpdatePolicy.embeddedEd25519PublicKeyBase64` (`Sources/WeatherWallpaper/Services/Updater/UpdatePolicy.swift`), and attach `<archive>.zip.sig` (raw 64-byte or Base64 Ed25519 signature over the exact `.zip` bytes). Use `Scripts/release.sh` (or `swift Scripts/sign-release.swift sign <archive.zip>`) to build, hash, sign, and verify release artifacts with a locally stored private key (`~/.config/weather-wallpaper/release-ed25519.key`). When both Developer ID and an embedded Ed25519 key are configured, both checks are enforced.
- **Fail-closed fallback:** Ad-hoc builds without an embedded Ed25519 key, sandboxed builds, or apps running from App Translocation or a read-only folder abort without modifying disk and offer a link to the GitHub Releases page.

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

*Weather Wallpaper is an original artistic visualization built with public macOS APIs, not extracted Apple assets and not a source of weather warnings or safety information.*
