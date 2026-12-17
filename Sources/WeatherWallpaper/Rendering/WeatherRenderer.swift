import MetalKit
import WeatherCore

enum SkyOptics {
    /// Apparent disk radii, expressed as a fraction of viewport height.
    static let bodyRadius: Float = 0.012
    static let moonRadius = bodyRadius * 1.5
    static let windSpeedMultiplier = 1.35

    static func glareStrength(for scene: SceneState) -> Float {
        func fade(_ value: Float, from low: Float, to high: Float) -> Float {
            let t = min(1,max(0,(value-low)/(high-low)))
            return t*t*(3-2*t)
        }
        // Keep reported gloomy conditions disk-only even if rain intensity is
        // currently zero. Also cover manually tuned precipitation / dense haze.
        let wet = max(scene.rain,max(scene.snow,scene.storm))
        return min(1,max(0,scene.sunGlare)) * (1-fade(wet,from: 0.005,to: 0.10))
            * (1-fade(scene.fog,from: 0.20,to: 0.60))
    }
}

enum RainRenderingBudget {
    static func rainCount(intensity: Float,scale: Float) -> Int {
        Int(min(1,max(0,intensity))*min(1,max(0,scale))*5200)
    }
}

struct WidgetRainUniforms {
    var rect: SIMD4<Float>
    var options: SIMD4<Float> // radius / logical height, enabled, guide, permit bounce
    static let disabled = WidgetRainUniforms(area: WidgetRainArea(),screenHeight: 1,guide: false,animated: false)

    init(area: WidgetRainArea,screenHeight: Float,guide: Bool,animated: Bool) {
        let area = area.sanitized
        rect = SIMD4(area.x,area.y,area.width,area.height)
        options = SIMD4(area.cornerRadius/max(1,screenHeight),area.enabled ? 1 : 0,
                        area.enabled && guide ? 1 : 0,area.enabled && animated ? 1 : 0)
    }
}

/// Packed header + fixed-capacity records mirrored by WidgetRainLayout in Metal.
struct WidgetRainLayoutUniforms {
    private(set) var vectors: [SIMD4<Float>]
    var count: Int { Int(vectors[0].x) }
    var showsGuide: Bool { vectors[0].y > 0 }
    static let disabled = WidgetRainLayoutUniforms(areas: [],screenHeight: 1,guide: false,animated: false)

    init(areas: [WidgetRainArea],screenHeight: Float,guide: Bool,animated: Bool) {
        // Stable sort ascending by sanitized `y` so the shader can `break` early
        // once subsequent areas lie below the raindrop or the earliest hit.
        let areas = areas.prefix(WidgetRainArea.maximumCount)
            .filter(\.enabled)
            .map(\.sanitized)
            .sorted { $0.y < $1.y }
        vectors = [SIMD4<Float>](repeating: .zero,count: 1+WidgetRainArea.maximumCount*2)
        // Count, guide, animation permission, conservative minimum rounded top.
        vectors[0] = SIMD4(Float(areas.count),guide ? 1 : 0,animated ? 1 : 0,1)
        for (index,area) in areas.enumerated() {
            let record = WidgetRainUniforms(area: area,screenHeight: screenHeight,guide: guide,animated: animated)
            vectors[1+index*2] = record.rect; vectors[2+index*2] = record.options
            vectors[0].w = min(vectors[0].w,record.rect.y)
        }
    }
}

/// Reuse packed bytes until layout, logical viewport height or policy changes.
struct WidgetRainLayoutCache {
    private struct Key: Equatable {
        var areas: [WidgetRainArea]
        var screenHeight: Float
        var guide: Bool
        var animated: Bool
    }
    private var key: Key?
    private var packed = WidgetRainLayoutUniforms.disabled
    private(set) var generation = 0

    mutating func uniforms(areas: [WidgetRainArea],screenHeight: Float,guide: Bool,animated: Bool) -> WidgetRainLayoutUniforms {
        let next = Key(areas: areas,screenHeight: screenHeight,guide: guide,animated: animated)
        if key != next {
            packed = WidgetRainLayoutUniforms(areas: areas,screenHeight: screenHeight,guide: guide,animated: animated)
            key = next
            generation += 1
        }
        return packed
    }
}

/// Aligned vectors mirrored exactly in Sky.metal. Shared by the app and GPU capture tests.
struct ShaderUniforms {
    var viewport: SIMD4<Float>
    var atmosphere: SIMD4<Float>
    var weather: SIMD4<Float>
    var celestial: SIMD4<Float>
    var options: SIMD4<Float>
    var moon: SIMD4<Float>
    var moonLight: SIMD4<Float> // lunar light xyz; solar weather-glare permission w (previously unused altitude)
    var lightning: SIMD4<Float>
    var clock: SIMD4<Float>
    var clouds: SIMD4<Float>
    var rendering: SIMD4<Float>
    var morphology: SIMD4<Float>
    var cloudStructure: SIMD4<Float>
    var upperStyle: SIMD4<Float>
    var convection: SIMD4<Float>
    var towerMetrics: SIMD4<Float> // heights + inverse heights, evaluated once per frame on CPU

    /// Mirrors the continuous shader weight's exact endpoints, never quantizes a
    /// transitioning scene. No extra uniform storage / per-frame compilation.
    var cloudBillowMode: UInt32 {
        if morphology.w >= 0.65 || clouds.z >= 1 || cloudStructure.w >= 1 || cloudStructure.z >= 0.92 { return 0 }
        if morphology.w <= 0.25 && clouds.z == 0 && cloudStructure.w == 0 && cloudStructure.z <= 0.72 { return 2 }
        return 1
    }

    init(scene: SceneState, size: CGSize, seconds: TimeInterval, wind: Double,
          policy: RenderPolicy = RenderPolicy(), strike: LightningSample = LightningSample()) {
        // Split long-running clocks so GPU motion remains smooth after days of playback.
        // Only bounded phases, not huge low-precision elapsed values, drive each effect.
        let lowSeconds = seconds.truncatingRemainder(dividingBy: 3600)
        let visualWind = wind * SkyOptics.windSpeedMultiplier
        let lowWind = visualWind.truncatingRemainder(dividingBy: 1024)
        viewport = SIMD4(Float(size.width), Float(size.height), Float(lowSeconds), Float(size.width / size.height))
        atmosphere = SIMD4(scene.solar.daylight, scene.solar.twilight, scene.cloud, scene.fog)
        weather = SIMD4(scene.rain, scene.snow, scene.storm, scene.wind)
        celestial = SIMD4(scene.solar.sunPosition.x, scene.solar.sunPosition.y, scene.solar.moonIllumination, scene.windDirection)
        options = SIMD4(policy.particleScale, policy.permitsLightning && policy.animated ? 1 : 0, Float(lowWind), policy.bloom ? 1 : 0)
        moon = SIMD4(scene.solar.moon.position.x, scene.solar.moon.position.y, scene.solar.moon.visibility, scene.solar.moon.rotation)
        moonLight = SIMD4(scene.solar.moon.lightDirection,SkyOptics.glareStrength(for: scene))
        lightning = SIMD4(strike.origin, strike.seed,
                          policy.permitsLightning && policy.animated && !policy.suspended ? strike.intensity : 0, strike.reach)
        clock = SIMD4(Float(seconds - lowSeconds), Float(visualWind - lowWind), strike.progress, Float(policy.bloomDownsample))
        let appearance = CloudAppearance(scene: scene)
        clouds = SIMD4(appearance.coverage, appearance.opticalDepth, appearance.wetness, appearance.cirrus)
        rendering = SIMD4(Float(policy.cloudSteps), Float(policy.cloudDownsample), policy.volumetricClouds ? (policy.panoramicClouds ? 2 : 1) : 0, SkyOptics.bodyRadius)
        morphology = appearance.presentation.shape
        cloudStructure = SIMD4(appearance.presentation.erosion, appearance.presentation.density,
                               appearance.volumeCoverage, appearance.presentation.opaque)
        upperStyle = SIMD4(appearance.presentation.upperStyle, 0)
        let towers = appearance.presentation.convection
        // Double-precision bounded phases remain continuous across clock splits and
        // long uptimes. The scene clock already freezes for pause/Reduce Motion.
        convection = SIMD4(towers.x * min(1,max(0,scene.cloud)/0.3) * pow(max(0,1-scene.fog),2), towers.y,
                           Float(seconds.truncatingRemainder(dividingBy: 900) / 900 * 2 * .pi),
                           Float(sin(visualWind * 0.001 + seconds * 0.0003)) * 1.4)
        if convection.x > 0.001 {
            let height = (3.8 + (6.8-3.8) * convection.y) * 1.35
            let a = height * (0.88 + 0.12 * sin(convection.z))
            let b = height * (0.88 + 0.12 * sin(convection.z+2.1)) * 0.92
            towerMetrics = SIMD4(a,b,1/a,1/b)
        } else { towerMetrics = .zero }
    }
}

@MainActor
final class WeatherRenderer: NSObject, MTKViewDelegate {
    private weak var view: MTKView?
    private let environment: SceneEnvironment
    private let resources: MetalResources
    private let compositor: SceneCompositor
    private let inFlight = DispatchSemaphore(value: 2)
    private var observation: UUID?
    private var stopped = false
    private var widgetCache = WidgetRainLayoutCache()
    private let moonlitHaze: Bool
    private var hazeTransition = NotchHazeTransition()
    private var lastRenderedUptime: TimeInterval = 0
    private var forceNextDraw = true
    private var hasDrawnOnce = false
    private var liveResizeRedrawScheduled = false
    private let timerBox = RenderTimerBox()
    private var scheduledTimerFPS = 0
    private var activeTargetFPS = 30

    var isRenderLoopActive: Bool {
        timerBox.isActive || (view?.isPaused == false)
    }

    init(view: MTKView, environment: SceneEnvironment, moonlitHaze: Bool = false) throws {
        self.view = view
        self.environment = environment
        self.moonlitHaze = moonlitHaze
        resources = try MetalResources.shared.get()
        compositor = SceneCompositor(resources: resources)
        super.init()
        view.device = resources.device
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .invalid
        view.sampleCount = 1
        view.framebufferOnly = true
        view.autoResizeDrawable = false
        view.enableSetNeedsDisplay = false
        view.isPaused = true
        view.delegate = self
        if let layer = view.layer as? CAMetalLayer {
            // Triple-buffer the layer while keeping in-flight GPU work capped at 2 frames
            // so WindowServer holding the presented front buffer never stalls nextDrawable().
            layer.maximumDrawableCount = 3
            layer.presentsWithTransaction = false
        }
        observation = environment.observe { [weak self] in self?.refreshPolicy() }
        refreshPolicy()
    }

    func handleFrameSizeChange() {
        guard let view, !stopped else { return }
        if view.inLiveResize {
            // Avoid reallocating Metal swapchain/transient targets or running synchronous
            // GPU renders on every 60-120 Hz mouse-drag pixel; Core Animation smoothly
            // scales the current drawable until live resize settles.
            forceNextDraw = true
            if view.isPaused && !liveResizeRedrawScheduled {
                liveResizeRedrawScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + (1.0 / 20.0)) { [weak self] in
                    guard let self, !self.stopped, let view = self.view else { return }
                    self.liveResizeRedrawScheduled = false
                    if view.inLiveResize && view.isPaused && self.isSurfaceVisible(view) && !self.environment.policy.suspended {
                        self.resize(view)
                        view.draw()
                    }
                }
            }
            return
        }
        refreshPolicy()
    }

    func endLiveResize() {
        liveResizeRedrawScheduled = false
        refreshPolicy()
    }

    func stop() {
        stopped = true
        liveResizeRedrawScheduled = false
        cancelRenderTimer()
        view?.isPaused = true
        view?.delegate = nil
        view?.releaseDrawables()
        if let observation { environment.removeObserver(observation) }
        observation = nil
        compositor.releaseTransientResources()
    }

    private func isSurfaceVisible(_ view: MTKView) -> Bool {
        view.window?.occlusionState.contains(.visible) == true
            && !view.isHiddenOrHasHiddenAncestor
    }

    private func effectiveMaxFPS(for policy: RenderPolicy, view: MTKView) -> Int {
        // Throttle non-desktop preview windows when sitting unfocused behind other apps so
        // an open Main window never duplicates full 30 fps Metal work alongside the desktop.
        if !moonlitHaze,
           let window = view.window,
           window.canBecomeKey,
           !window.isKeyWindow,
           !window.isMainWindow {
            return min(policy.framesPerSecond, 8)
        }
        return policy.framesPerSecond
    }

    func refreshPolicy() {
        guard let view, !stopped else { return }
        let policy = environment.policy
        resize(view)
        let visible = isSurfaceVisible(view)
        let paused = !policy.animated || policy.suspended || !visible
        if !paused {
            let now = ProcessInfo.processInfo.systemUptime
            let scene = environment.scene(at: now)
            let seconds = environment.animationTime(at: now)
            let meteorSoon = policy.permitsMeteors && scene.solar.daylight < 0.1
                && MeteorAppearance.isActiveOrImminent(at: seconds, speed: policy.meteorSpeed)
            let transitioning = environment.isTransitioning(at: now)
                || (moonlitHaze && hazeTransition.isTransitioning(at: seconds))
            let interval = Self.targetFrameInterval(scene: scene, policy: policy,
                                                    transitioning: transitioning, meteorActive: meteorSoon)
            let linkInterval = meteorSoon ? 0 : interval
            syncRenderLoop(for: linkInterval, policy: policy, view: view)
        } else {
            cancelRenderTimer()
            if !view.isPaused { view.isPaused = true }
            if view.preferredFramesPerSecond != policy.framesPerSecond {
                view.preferredFramesPerSecond = policy.framesPerSecond
            }
        }
        forceNextDraw = true
        if !policy.suspended && visible && (paused || !hasDrawnOnce) { view.draw() }
        if policy.suspended || !visible {
            hasDrawnOnce = false
            view.releaseDrawables()
            compositor.releaseTransientResources()
        }
    }

    /// Maps adaptive frame interval directly to the active cadence (VSync `CVDisplayLink`
    /// during active precipitation/meteors/transitions, coalesced timer on calm skies).
    nonisolated static func preferredDisplayLinkFPS(for interval: TimeInterval, maxFPS: Int) -> Int {
        guard interval > 0 else { return max(1, maxFPS) }
        return max(1, min(maxFPS, Int((1.0 / interval).rounded())))
    }

    private func syncRenderLoop(for interval: TimeInterval, policy: RenderPolicy, view: MTKView) {
        let maxFPS = effectiveMaxFPS(for: policy, view: view)
        let targetFPS = Self.preferredDisplayLinkFPS(for: interval, maxFPS: maxFPS)
        activeTargetFPS = targetFPS
        if view.preferredFramesPerSecond != targetFPS {
            view.preferredFramesPerSecond = targetFPS
        }

        // Use MTKView's VSync-locked CVDisplayLink when rendering active fast motion
        // (rain, snow, storms, meteors, transitions) on a focused/desktop surface so falling
        // precipitation stays silky smooth with zero timer jitter. For calm dry skies and
        // unfocused previews, pause CVDisplayLink and drive draws from a coalesced timer.
        let wantsVSyncMotion = interval == 0 && targetFPS >= 15 && maxFPS == policy.framesPerSecond
        if wantsVSyncMotion {
            cancelRenderTimer()
            if view.isPaused {
                view.isPaused = false
            }
            return
        }

        if !view.isPaused {
            view.isPaused = true
        }
        guard scheduledTimerFPS != targetFPS || !timerBox.isActive else { return }
        scheduledTimerFPS = targetFPS
        let period = 1.0 / Double(targetFPS)
        let leewayMs = max(2, min(20, Int((period * 150.0).rounded())))
        timerBox.schedule(
            intervalMilliseconds: max(16, Int((period * 1000.0).rounded())),
            leewayMilliseconds: leewayMs
        ) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopped, let view = self.view else { return }
                view.draw()
            }
        }
    }

    private func cancelRenderTimer() {
        scheduledTimerFPS = 0
        timerBox.cancel()
    }

    /// Adaptive pacing keeps all precipitation (including light drizzle), lightning, meteors,
    /// and transitions at full rate while throttling calm dry skies cleanly.
    static func targetFrameInterval(scene: SceneState, policy: RenderPolicy,
                                    transitioning: Bool, meteorActive: Bool) -> TimeInterval {
        guard policy.animated, !policy.suspended else { return 0 }
        if transitioning || meteorActive || policy.showsWidgetGuide
            || scene.rain > 0.001 || scene.snow > 0.001 || scene.storm > 0.001 {
            return 0
        }
        let appearance = CloudAppearance(scene: scene)
        let hasClouds = appearance.volumeCoverage > 0.075
            || appearance.cirrus > 0.001
            || appearance.presentation.convection.x > 0.001
        if !hasClouds && scene.solar.daylight <= 0.01 && scene.solar.twilight <= 0.01 {
            return 1.0 / 6.0
        }
        return 1.0 / 15.0
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func resize(_ view: MTKView) {
        let bounds = view.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        let nativeScale = view.window?.backingScaleFactor ?? 1
        let scale = min(nativeScale, environment.policy.maximumDimension / max(bounds.width, bounds.height))
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()),
                          height: max(1, (bounds.height * scale).rounded()))
        if view.drawableSize != size { view.drawableSize = size }
    }

    func draw(in view: MTKView) {
        guard !stopped, !environment.policy.suspended, isSurfaceVisible(view) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let scene = environment.scene(at: now)
        let policy = environment.policy
        let seconds = environment.animationTime(at: now)
        let canMeteor = policy.animated && !policy.suspended && policy.permitsMeteors && scene.solar.daylight < 0.1
        let meteor = canMeteor
            ? MeteorAppearance.sample(at: seconds, aspect: Float(view.drawableSize.width / max(1, view.drawableSize.height)),
                                      speed: policy.meteorSpeed) : nil
        let meteorImminent = meteor != nil || (canMeteor && MeteorAppearance.isActiveOrImminent(at: seconds, speed: policy.meteorSpeed))
        let transitioning = environment.isTransitioning(at: now)
            || (moonlitHaze && hazeTransition.isTransitioning(at: seconds))
        let interval = Self.targetFrameInterval(scene: scene, policy: policy,
                                                transitioning: transitioning, meteorActive: meteor != nil)
        let linkInterval = meteorImminent ? 0 : interval
        if policy.animated && !policy.suspended {
            syncRenderLoop(for: linkInterval, policy: policy, view: view)
        }
        // Only apply a software skip guard when CVDisplayLink is active on a throttled interval;
        // never drop coalesced timer ticks (whose leeway already paces frames cleanly).
        if !forceNextDraw && !view.isPaused && interval > 0 && now - lastRenderedUptime < interval * 0.92 {
            return
        }
        let useCompletionSemaphore = activeTargetFPS > 15
        if useCompletionSemaphore {
            guard inFlight.wait(timeout: .now()) == .success else { return }
        }
        var committed = false
        defer { if useCompletionSemaphore && !committed { inFlight.signal() } }
        guard let drawable = view.currentDrawable,
               let buffer = resources.queue.makeCommandBuffer() else { return }
        buffer.label = environment.renderLabel
        let uniforms = ShaderUniforms(
            scene: scene, size: view.drawableSize, seconds: seconds,
            wind: environment.windOffset(at: now, scene: scene), policy: policy,
            strike: environment.lightningSample(at: now, scene: scene)
        )
        var haze = MoonlitHazeUniforms.disabled
        if moonlitHaze {
            let state = hazeTransition.value(configuration: policy.notchHaze,at: seconds,animated: policy.animated && !policy.suspended)
            haze = MoonlitHazeUniforms(strength: state.x,expansion: state.y,seconds: seconds)
        }
        compositor.encode(into: drawable.texture, buffer: buffer, uniforms: uniforms, meteor: meteor,
                           framesPerSecond: activeTargetFPS,animated: policy.animated && !policy.suspended,
                            widget: widgetCache.uniforms(areas: policy.widgetRainAreas,screenHeight: Float(view.bounds.height),
                                guide: policy.showsWidgetGuide,animated: policy.animated && !policy.suspended),
                            haze: haze,
                            allowCloudReuse: policy.animated && !policy.suspended && !transitioning,
                            cloudMode: policy.cloudRenderMode)
        if useCompletionSemaphore {
            let semaphore = inFlight
            buffer.addCompletedHandler { _ in semaphore.signal() }
        }
        buffer.present(drawable)
        buffer.commit()
        committed = true
        lastRenderedUptime = now
        forceNextDraw = false
        hasDrawnOnce = true
    }
}

/// Holds a coalesced main-queue `DispatchSourceTimer` and guarantees cancellation on `deinit`
/// so Metal render surfaces never leak active timers or wakeups.
private final class RenderTimerBox {
    private var timer: DispatchSourceTimer?
    var isActive: Bool { timer != nil }

    func schedule(
        intervalMilliseconds: Int,
        leewayMilliseconds: Int,
        handler: @escaping () -> Void
    ) {
        cancel()
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(
            deadline: .now() + .milliseconds(intervalMilliseconds),
            repeating: .milliseconds(intervalMilliseconds),
            leeway: .milliseconds(leewayMilliseconds)
        )
        source.setEventHandler(handler: handler)
        timer = source
        source.resume()
    }

    func cancel() {
        timer?.cancel()
        timer = nil
    }

    deinit {
        timer?.cancel()
    }
}
