import Metal
import MetalPerformanceShaders
import WeatherCore

private struct LightningGPUSegment {
    let endpoints: SIMD4<Float> // metric a.xy, b.zw
    let profile: SIMD4<Float>   // widthA, widthB, brightnessA, brightnessB
    let meta: SIMD4<Float>      // progressA, progressB, supportRadius, invLenSq
}

private struct LightningGPUTile {
    let rect: SIMD4<Float>      // metric minX, minY, maxX, maxY
    let span: SIMD4<UInt32>     // index offset, segment count, 0, 0
}

private struct LightningCacheKey: Equatable {
    let origin: Float
    let seed: Float
    let reach: Float
    let aspect: Float
}

private struct MeteorDraw {
    var headDirection: SIMD4<Float>
    var train: SIMD4<Float>
}

/// Shared render graph: low-resolution linear cloud integration, optional emission/bloom,
/// then full-resolution celestial/atmosphere composition and GPU precipitation.
@MainActor
final class SceneCompositor {
    let resources: MetalResources
    private let cloudPipelineOverride: MTLRenderPipelineState?
    private let convectiveCloudPipelineOverride: MTLRenderPipelineState?
    private let iceCloudPipelineOverride: MTLRenderPipelineState?
    private let atmospherePipeline: MTLRenderPipelineState
    private let atmosphereEmissionPipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let quadPrimitive: MTLPrimitiveType
    private let quadVertexCount: Int
    private let cloudPass = MTLRenderPassDescriptor()
    private let emissionPass = MTLRenderPassDescriptor()
    private let finalPass = MTLRenderPassDescriptor()
    private let blur: MPSImageGaussianBlur
    private let economicalBlur: MPSImageGaussianBlur
    private var emission: MTLTexture?
    private var blurred: MTLTexture?
    private var cloudTarget: MTLTexture?
    private var lightDepth: MTLTexture?
    private let permitsLightCache: Bool
    private let usesBottomFadeScissor: Bool
    private let frameHistory: CloudFrameHistory?
    private var lightningSegmentBuffer: MTLBuffer?
    private var lightningTileBuffer: MTLBuffer?
    private var lightningIndexBuffer: MTLBuffer?
    private var lightningTileCount = 0
    private var lightningKey: LightningCacheKey?
    private var cachedCloudUniforms: ShaderUniforms?
    private var cachedCloudSize: (width: Int, height: Int)?
    private var cachedCloudMode: CloudRenderMode?
    private let defaultCloudRenderMode: CloudRenderMode
    private(set) var cloudReuseCount = 0

    var allocatedTransientBytes: Int {
        [cloudTarget, emission, blurred, lightDepth].compactMap { $0 }.reduce(0) { $0 + $1.allocatedSize }
            + (frameHistory?.allocatedBytes ?? 0)
    }

    var cloudRenderSize: MTLSize? {
        cloudTarget.map { MTLSize(width: $0.width, height: $0.height, depth: 1) }
    }

    var lightCacheBytes: Int { lightDepth?.allocatedSize ?? 0 }
    var historyBytes: Int { frameHistory?.allocatedBytes ?? 0 }
    var historyFreshFrames: Int { frameHistory?.freshFrames ?? 0 }
    var historyReprojectedFrames: Int { frameHistory?.reprojectedFrames ?? 0 }
    var bloomBytes: Int { (emission?.allocatedSize ?? 0) + (blurred?.allocatedSize ?? 0) }

    nonisolated private static var defaultLightCacheEnabled: Bool {
        #if DEBUG || SWIFT_PACKAGE
        ProcessInfo.processInfo.environment["WEATHER_WALLPAPER_LIGHT_CACHE_REVIEW"] == "1"
        #else
        false
        #endif
    }

    nonisolated private static var defaultCloudHistoryEnabled: Bool {
        #if DEBUG || SWIFT_PACKAGE
        ProcessInfo.processInfo.environment["WEATHER_WALLPAPER_CLOUD_HISTORY_REVIEW"] == "1"
        #else
        false
        #endif
    }

    init(resources: MetalResources, cloudPipeline: MTLRenderPipelineState? = nil,
         convectiveCloudPipeline: MTLRenderPipelineState? = nil,
         iceCloudPipeline: MTLRenderPipelineState? = nil,
         atmospherePipeline: MTLRenderPipelineState? = nil, atmosphereEmissionPipeline: MTLRenderPipelineState? = nil,
         particlePipeline: MTLRenderPipelineState? = nil, usesQuadStrips: Bool = true,
         useLightCache: Bool = SceneCompositor.defaultLightCacheEnabled,
         useCloudHistory: Bool = SceneCompositor.defaultCloudHistoryEnabled,
         cloudRenderMode: CloudRenderMode = RenderPolicy.defaultCloudRenderMode) {
        self.resources = resources
        self.cloudPipelineOverride = cloudPipeline
        self.convectiveCloudPipelineOverride = convectiveCloudPipeline ?? cloudPipeline
        self.iceCloudPipelineOverride = iceCloudPipeline ?? cloudPipeline
        self.atmospherePipeline = atmospherePipeline ?? resources.atmospherePipeline
        self.atmosphereEmissionPipeline = atmosphereEmissionPipeline ?? resources.atmosphereEmissionPipeline
        self.particlePipeline = particlePipeline ?? resources.particlePipeline
        self.defaultCloudRenderMode = cloudRenderMode
        quadPrimitive = usesQuadStrips ? .triangleStrip : .triangle
        quadVertexCount = usesQuadStrips ? 4 : 6
        permitsLightCache = useLightCache && cloudPipeline == nil
        usesBottomFadeScissor = cloudPipeline == nil && convectiveCloudPipeline == nil && iceCloudPipeline == nil
        frameHistory = useCloudHistory && !useLightCache && cloudPipeline == nil ? CloudFrameHistory(resources: resources) : nil
        for pass in [emissionPass, finalPass] {
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
        }
        emissionPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        cloudPass.colorAttachments[0].loadAction = .clear
        cloudPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        cloudPass.colorAttachments[0].storeAction = .store
        cloudPass.colorAttachments[1].loadAction = .clear
        cloudPass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        cloudPass.colorAttachments[1].storeAction = .store
        blur = MPSImageGaussianBlur(device: resources.device, sigma: 5)
        blur.edgeMode = .clamp
        economicalBlur = MPSImageGaussianBlur(device: resources.device, sigma: 2.5)
        economicalBlur.edgeMode = .clamp
    }

    private func releaseBloomTargets() { emission = nil; blurred = nil }

    func releaseTransientResources() {
        releaseBloomTargets()
        cloudTarget = nil
        lightDepth = nil
        cachedCloudUniforms = nil
        cachedCloudSize = nil
        cachedCloudMode = nil
        frameHistory?.invalidate()
        lightningSegmentBuffer = nil
        lightningTileBuffer = nil
        lightningIndexBuffer = nil
        lightningTileCount = 0
        lightningKey = nil
        cloudPass.colorAttachments[0].texture = nil
        cloudPass.colorAttachments[1].texture = nil
        emissionPass.colorAttachments[0].texture = nil
        finalPass.colorAttachments[0].texture = nil
    }

    private func prepareLightning(_ uniforms: ShaderUniforms) {
        guard uniforms.lightning.z > 0.001 && uniforms.options.y > 0 else { return }
        let aspect = max(0.05, uniforms.viewport.w)
        let key = LightningCacheKey(origin: uniforms.lightning.x, seed: uniforms.lightning.y,
                                    reach: uniforms.lightning.w, aspect: aspect)
        guard key != lightningKey || lightningTileBuffer == nil else { return }
        lightningKey = key
        lightningSegmentBuffer = nil
        lightningTileBuffer = nil
        lightningIndexBuffer = nil
        lightningTileCount = 0

        let sample = LightningSample(origin: key.origin, seed: key.seed, intensity: 1, reach: key.reach)
        let rawSegments = FractalLightning.segments(for: sample)
        guard !rawSegments.isEmpty else { return }

        var gpuSegments: [LightningGPUSegment] = []
        gpuSegments.reserveCapacity(rawSegments.count)
        var minX = Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude

        for segment in rawSegments {
            let a = SIMD2(segment.start.x * aspect, segment.start.y)
            let b = SIMD2(segment.end.x * aspect, segment.end.y)
            let ab = b - a
            let lenSq = max(0.0000001, ab.x * ab.x + ab.y * ab.y)
            let support = max(max(segment.width, segment.endWidth) * 8.5, 0.022)
            gpuSegments.append(LightningGPUSegment(
                endpoints: SIMD4(a.x, a.y, b.x, b.y),
                profile: SIMD4(segment.width, segment.endWidth, segment.brightness, segment.endBrightness),
                meta: SIMD4(segment.startProgress, segment.endProgress, support, 1 / lenSq)
            ))
            minX = min(minX, min(a.x, b.x) - support)
            minY = min(minY, min(a.y, b.y) - support)
            maxX = max(maxX, max(a.x, b.x) + support)
            maxY = max(maxY, max(a.y, b.y) + support)
        }

        let bboxMinX = max(0, minX)
        let bboxMinY = max(0, minY)
        let bboxMaxX = min(aspect, maxX)
        let bboxMaxY = min(1, maxY)
        guard bboxMaxX > bboxMinX, bboxMaxY > bboxMinY else { return }

        let targetCell: Float = 0.045
        let cols = max(1, min(32, Int(ceil((bboxMaxX - bboxMinX) / targetCell))))
        let rows = max(1, min(32, Int(ceil((bboxMaxY - bboxMinY) / targetCell))))
        let cellW = (bboxMaxX - bboxMinX) / Float(cols)
        let cellH = (bboxMaxY - bboxMinY) / Float(rows)
        let invCellW = 1 / max(0.00001, cellW)
        let invCellH = 1 / max(0.00001, cellH)

        var buckets = [[UInt16]](repeating: [], count: cols * rows)
        for (index, segment) in gpuSegments.enumerated() {
            let r = segment.meta.z
            let sMinX = min(segment.endpoints.x, segment.endpoints.z) - r
            let sMaxX = max(segment.endpoints.x, segment.endpoints.z) + r
            let sMinY = min(segment.endpoints.y, segment.endpoints.w) - r
            let sMaxY = max(segment.endpoints.y, segment.endpoints.w) + r
            guard sMaxX >= bboxMinX, sMinX <= bboxMaxX, sMaxY >= bboxMinY, sMinY <= bboxMaxY else { continue }
            let c0 = max(0, min(cols - 1, Int(floor((sMinX - bboxMinX) * invCellW))))
            let c1 = max(0, min(cols - 1, Int(floor((sMaxX - bboxMinX) * invCellW))))
            let r0 = max(0, min(rows - 1, Int(floor((sMinY - bboxMinY) * invCellH))))
            let r1 = max(0, min(rows - 1, Int(floor((sMaxY - bboxMinY) * invCellH))))
            let segIndex = UInt16(index)
            for row in r0...r1 {
                let rowBase = row * cols
                for col in c0...c1 {
                    buckets[rowBase + col].append(segIndex)
                }
            }
        }

        var tiles: [LightningGPUTile] = []
        var flatIndices: [UInt16] = []
        tiles.reserveCapacity(cols * rows / 3)
        flatIndices.reserveCapacity(gpuSegments.count * 3)

        for row in 0..<rows {
            let y0 = bboxMinY + Float(row) * cellH
            let y1 = (row + 1 == rows) ? bboxMaxY : (bboxMinY + Float(row + 1) * cellH)
            let rowBase = row * cols
            for col in 0..<cols {
                let list = buckets[rowBase + col]
                guard !list.isEmpty else { continue }
                let x0 = bboxMinX + Float(col) * cellW
                let x1 = (col + 1 == cols) ? bboxMaxX : (bboxMinX + Float(col + 1) * cellW)
                let offset = UInt32(flatIndices.count)
                flatIndices.append(contentsOf: list)
                tiles.append(LightningGPUTile(rect: SIMD4(x0, y0, x1, y1),
                                              span: SIMD4(offset, UInt32(list.count), 0, 0)))
            }
        }
        guard !tiles.isEmpty, !flatIndices.isEmpty else { return }

        lightningSegmentBuffer = gpuSegments.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress, !bytes.isEmpty else { return nil }
            return resources.device.makeBuffer(bytes: address, length: bytes.count, options: .storageModeShared)
        }
        lightningTileBuffer = tiles.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress, !bytes.isEmpty else { return nil }
            return resources.device.makeBuffer(bytes: address, length: bytes.count, options: .storageModeShared)
        }
        lightningIndexBuffer = flatIndices.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress, !bytes.isEmpty else { return nil }
            return resources.device.makeBuffer(bytes: address, length: bytes.count, options: .storageModeShared)
        }
        if lightningSegmentBuffer != nil, lightningTileBuffer != nil, lightningIndexBuffer != nil {
            lightningTileCount = tiles.count
        }
    }

    private func drawLightning(_ encoder: MTLRenderCommandEncoder, uniforms: inout ShaderUniforms, emission: Bool) {
        guard uniforms.lightning.z > 0.001, uniforms.options.y > 0,
              let lightningSegmentBuffer, let lightningTileBuffer, let lightningIndexBuffer,
              lightningTileCount > 0,
              let pipeline = emission ? resources.lightningEmissionPipeline : resources.lightningPipeline else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        encoder.setVertexBuffer(lightningTileBuffer, offset: 0, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        encoder.setFragmentBuffer(lightningSegmentBuffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(lightningIndexBuffer, offset: 0, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: lightningTileCount)
    }

    private static func closeVector(_ a: SIMD4<Float>, _ b: SIMD4<Float>, tolerance: Float) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
            && abs(a.z - b.z) <= tolerance && abs(a.w - b.w) <= tolerance
    }

    private func canReuseCloudTarget(_ u: ShaderUniforms, width: Int, height: Int, mode: CloudRenderMode) -> Bool {
        guard let cached = cachedCloudUniforms,
              cachedCloudMode == mode,
              let size = cachedCloudSize, size.width == width, size.height == height else { return false }
        let now = Double(u.clock.x) + Double(u.viewport.z)
        let then = Double(cached.clock.x) + Double(cached.viewport.z)
        let dt = now - then
        let interval: Double = (u.weather.w < 0.25 && u.convection.x <= 0.001) ? (1.0 / 10.0) : (1.0 / 15.0)
        guard dt > 0, dt < interval * 0.95,
              u.viewport.x == cached.viewport.x, u.viewport.y == cached.viewport.y, u.viewport.w == cached.viewport.w,
              u.rendering == cached.rendering, u.morphology == cached.morphology,
              u.cloudStructure == cached.cloudStructure, u.upperStyle == cached.upperStyle,
              u.clouds == cached.clouds,
              u.atmosphere.z == cached.atmosphere.z, u.atmosphere.w == cached.atmosphere.w,
              (u.atmosphere.x > 0.02) == (cached.atmosphere.x > 0.02),
              abs(u.atmosphere.x - cached.atmosphere.x) <= 0.0005,
              abs(u.atmosphere.y - cached.atmosphere.y) <= 0.0005,
              u.weather.x == cached.weather.x, u.weather.y == cached.weather.y, u.weather.z == cached.weather.z,
              u.convection.x == cached.convection.x, u.convection.y == cached.convection.y,
              u.lightning.z <= 0.001, cached.lightning.z <= 0.001,
              Self.closeVector(u.celestial, cached.celestial, tolerance: 0.0005),
              Self.closeVector(u.moon, cached.moon, tolerance: 0.0005),
              Self.closeVector(u.moonLight, cached.moonLight, tolerance: 0.0005) else { return false }
        return true
    }

    /// Computes the exact same continuous deck blend weight as `bakedDeckWeight` in `BakedClouds.metal`
    /// so we avoid loading or drawing the overcast deck pass on clear / fair skies.
    nonisolated static func bakedDeckWeight(for u: ShaderUniforms) -> Float {
        func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
            let t = max(0, min(1, (x - edge0) / max(0.00001, edge1 - edge0)))
            return t * t * (3 - 2 * t)
        }
        let coverDeck = smoothstep(0.70, 0.90, u.cloudStructure.z)
        let sheetDeck = smoothstep(0.72, 0.95, u.morphology.w) * smoothstep(0.20, 0.55, u.cloudStructure.z)
        let wetDeck   = smoothstep(0.15, 0.55, u.clouds.z) * smoothstep(0.35, 0.70, u.cloudStructure.z)
        let opDeck    = u.cloudStructure.w * smoothstep(0.30, 0.65, u.cloudStructure.z)
        return max(0, min(1, max(max(coverDeck, sheetDeck), max(wetDeck, opDeck))))
    }

    /// Encodes the back-to-front 6-way baked volumetric cloud draws into an already-cleared `.rgba16Float` pass:
    ///   1. High ice clouds (Cirrus / Cirrocumulus / Cirrostratus)
    ///   2. Monumental portrait Towering Cumulus / Developing Thunderstorm columns
    ///   3. Seamless 6-way overcast / stratus / nimbostratus / storm ceiling deck
    ///   4. Blurred distant base clouds + upper-sky clumped banks or R2 overcast banks
    static func encodeBakedCloudDraws(into encoder: MTLRenderCommandEncoder,
                                      uniforms: inout ShaderUniforms,
                                      resources: MetalResources) {
        let stride = MemoryLayout<ShaderUniforms>.stride
        if uniforms.clouds.w > 0.001 {
            encoder.setRenderPipelineState(resources.bakedCirrusPipeline)
            encoder.setFragmentBytes(&uniforms, length: stride, index: 0)
            encoder.setFragmentTexture(resources.cirrusMap, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if uniforms.convection.x > 0.001 {
            encoder.setRenderPipelineState(resources.bakedTowerPipeline)
            encoder.setVertexBytes(&uniforms, length: stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: stride, index: 0)
            encoder.setFragmentTexture(resources.tower6WayPosAtlas, index: 0)
            encoder.setFragmentTexture(resources.tower6WayNegAtlas, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: 3)
        }
        if bakedDeckWeight(for: uniforms) > 0.001 {
            encoder.setRenderPipelineState(resources.bakedDeckPipeline)
            encoder.setFragmentBytes(&uniforms, length: stride, index: 0)
            encoder.setFragmentTexture(resources.deck6WayPosMap, index: 0)
            encoder.setFragmentTexture(resources.deck6WayNegMap, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if uniforms.cloudStructure.z > 0.02 {
            encoder.setRenderPipelineState(resources.bakedSpritePipeline)
            encoder.setVertexBytes(&uniforms, length: stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: stride, index: 0)
            encoder.setFragmentTexture(resources.cloud6WayPosAtlas, index: 0)
            encoder.setFragmentTexture(resources.cloud6WayNegAtlas, index: 1)
            encoder.setFragmentTexture(resources.noiseVolume, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: 36)
        }
    }

    func encode(into texture: MTLTexture, buffer: MTLCommandBuffer, uniforms input: ShaderUniforms,
                meteor: MeteorAppearance? = nil, framesPerSecond: Int = 30, animated: Bool = true,
                widget: WidgetRainLayoutUniforms = .disabled, haze inputHaze: MoonlitHazeUniforms = .disabled,
                allowCloudReuse: Bool = false, cloudMode: CloudRenderMode? = nil) {
        defer {
            // Reuse the descriptor objects, never retain drawables/retired targets.
            finalPass.colorAttachments[0].texture = nil
            cloudPass.colorAttachments[0].texture = nil
            cloudPass.colorAttachments[1].texture = nil
            emissionPass.colorAttachments[0].texture = nil
        }
        var uniforms = input
        uniforms.upperStyle.w = 0
        prepareLightning(uniforms)
        var cloudLayer = resources.blackTexture
        let hasCloudWork = uniforms.rendering.z > 0.5 && (uniforms.cloudStructure.z > 0.075 || uniforms.clouds.w > 0.001 || uniforms.convection.x > 0.001)
        if hasCloudWork {
            let forceVolumetric = cloudPipelineOverride != nil || convectiveCloudPipelineOverride != nil
                || iceCloudPipelineOverride != nil || permitsLightCache || frameHistory != nil
                || uniforms.rendering.z >= 1.5
            let activeMode: CloudRenderMode = forceVolumetric ? .volumetric : (cloudMode ?? defaultCloudRenderMode)
            let divisor = activeMode == .baked6Way
                ? max(1, min(4, Int(uniforms.rendering.y)))
                : max(2, min(8, Int(uniforms.rendering.y)))
            let width = max(1, texture.width / divisor), height = max(1, texture.height / divisor)
            if cloudTarget?.width != width || cloudTarget?.height != height {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                    width: width, height: height, mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = [.renderTarget, .shaderRead]
                cloudTarget = resources.device.makeTexture(descriptor: descriptor)
                cloudTarget?.label = "Linear cloud scattering + opacity"
                cachedCloudUniforms = nil
                cachedCloudSize = nil
                cachedCloudMode = nil
            }
            if let cloudTarget {
                if allowCloudReuse && animated && (activeMode == .baked6Way || frameHistory == nil)
                    && canReuseCloudTarget(uniforms, width: width, height: height, mode: activeMode) {
                    cloudLayer = cloudTarget
                    cloudReuseCount += 1
                } else if activeMode == .baked6Way {
                    lightDepth = nil
                    frameHistory?.invalidate()
                    let pass = cloudPass
                    pass.colorAttachments[0].texture = cloudTarget
                    pass.colorAttachments[1].texture = nil
                    pass.colorAttachments[0].loadAction = .clear
                    pass.colorAttachments[0].storeAction = .store
                    if let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) {
                        encoder.label = "Baked 6-way volumetric clouds"
                        if usesBottomFadeScissor {
                            let activeHeight = min(height, Int(ceil(Double(height) * 0.84)) + 1)
                            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: activeHeight))
                        }
                        Self.encodeBakedCloudDraws(into: encoder, uniforms: &uniforms, resources: resources)
                        encoder.endEncoding()
                        cloudLayer = cloudTarget
                        cachedCloudUniforms = uniforms
                        cachedCloudSize = (width, height)
                        cachedCloudMode = .baked6Way
                    } else {
                        cachedCloudUniforms = nil; cachedCloudSize = nil; cachedCloudMode = nil
                        uniforms.rendering.z = 0
                    }
                } else {
                // Sparse skies don't amortize a 3D cache build. Reserve it for
                // extensive decks; broken clouds keep exact bounded light probes.
                if permitsLightCache && uniforms.cloudStructure.z >= 0.65 && uniforms.convection.x <= 0.001 {
                    let side = uniforms.rendering.x > 24 ? 96 : 48
                    let layers = uniforms.rendering.x > 24 ? 32 : 24
                    if lightDepth?.width != side || lightDepth?.height != layers {
                        let descriptor = MTLTextureDescriptor()
                        descriptor.textureType = .type3D; descriptor.pixelFormat = .r16Float
                        descriptor.width = side; descriptor.height = layers; descriptor.depth = side
                        descriptor.storageMode = .private; descriptor.usage = [.shaderRead,.shaderWrite]
                        lightDepth = resources.device.makeTexture(descriptor: descriptor)
                        lightDepth?.label = "Bounded cloud light depth (no history)"
                    }
                    if let lightDepth,
                       let lightDepthPipeline = resources.cloudLightDepthPipeline,
                       let compute = buffer.makeComputeCommandEncoder() {
                        compute.label = "Cloud light-depth cache"
                        compute.setComputePipelineState(lightDepthPipeline)
                        compute.setBytes(&uniforms,length: MemoryLayout<ShaderUniforms>.stride,index: 0)
                        compute.setTexture(lightDepth,index: 0)
                        compute.setTexture(resources.noiseVolume,index: 1)
                        compute.dispatchThreads(MTLSize(width: side,height: layers,depth: side),
                                                threadsPerThreadgroup: MTLSize(width: 4,height: 4,depth: 4))
                        compute.endEncoding()
                        uniforms.upperStyle.w = 1
                    }
                } else { lightDepth = nil }
                if !animated { frameHistory?.invalidate() }
                let historyReady = animated && (frameHistory?.prepare(uniforms,width: width,height: height) ?? false)
                let reuse = historyReady && frameHistory?.canReuse(uniforms) == true
                let destination = historyReady && !reuse ? (frameHistory?.color ?? cloudTarget) : cloudTarget
                let pass = cloudPass
                pass.colorAttachments[0].texture = destination
                pass.colorAttachments[1].texture = historyReady && !reuse ? frameHistory?.depth : nil
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                if let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) {
                    encoder.label = reuse ? "Reproject fresh cloud history + reject unreliable pixels" : "Low-resolution cloud volume + distant cirrus"
                    if usesBottomFadeScissor {
                        // cloudBottomFade(uv.y) is identically zero for uv.y >= 0.84; skip fragment dispatch below it.
                        let activeHeight = min(height, Int(ceil(Double(height) * 0.84)) + 1)
                        encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: activeHeight))
                    }
                    if reuse, let frameHistory, var previous = frameHistory.previous {
                        encoder.setRenderPipelineState(frameHistory.depth == nil ? frameHistory.pipelines.reprojectIce : frameHistory.pipelines.reproject)
                        encoder.setFragmentBytes(&previous,length: MemoryLayout<ShaderUniforms>.stride,index: 1)
                        encoder.setFragmentTexture(frameHistory.color,index: 2)
                        encoder.setFragmentTexture(frameHistory.depth ?? resources.blackTexture,index: 3)
                    } else if historyReady, let frameHistory, frameHistory.depth != nil {
                        encoder.setRenderPipelineState(frameHistory.pipelines.fresh)
                    } else {
                        let pipeline: MTLRenderPipelineState
                        if uniforms.convection.x > 0.001 {
                            pipeline = convectiveCloudPipelineOverride
                                ?? (uniforms.cloudBillowMode == 2 ? resources.cumulusConvectivePipeline : resources.convectiveCloudPipeline)
                        } else if uniforms.cloudStructure.z <= 0.075 {
                            pipeline = iceCloudPipelineOverride ?? resources.iceCloudPipeline
                        } else if let cloudPipelineOverride {
                            pipeline = cloudPipelineOverride
                        } else if uniforms.cloudBillowMode == 0 {
                            pipeline = resources.bankCloudPipeline
                        } else if uniforms.cloudBillowMode == 2 {
                            pipeline = resources.cumulusCloudPipeline
                        } else {
                            pipeline = resources.volumeCloudPipeline
                        }
                        encoder.setRenderPipelineState(pipeline)
                    }
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                    encoder.setFragmentTexture(resources.noiseVolume, index: 0)
                    encoder.setFragmentTexture(lightDepth ?? resources.emptyLightDepth,index: 1)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    encoder.endEncoding()
                    cloudLayer = destination
                    if destination === cloudTarget {
                        cachedCloudUniforms = uniforms
                        cachedCloudSize = (width, height)
                        cachedCloudMode = .volumetric
                    } else {
                        cachedCloudUniforms = nil
                        cachedCloudSize = nil
                        cachedCloudMode = nil
                    }
                    if historyReady, let frameHistory {
                        if reuse { frameHistory.recordReuse() } else { frameHistory.recordFresh(uniforms) }
                        frameHistory.trackCompletion(of: buffer)
                    }
                } else { frameHistory?.invalidate(); cachedCloudUniforms = nil; cachedCloudSize = nil; cachedCloudMode = nil; uniforms.rendering.z = 0 }
                }
            } else { frameHistory?.invalidate(); cachedCloudUniforms = nil; cachedCloudSize = nil; cachedCloudMode = nil; uniforms.rendering.z = 0 } // Keep the previous renderer as an allocation fallback.
        } else {
            cloudTarget = nil
            lightDepth = nil
            cachedCloudUniforms = nil
            cachedCloudSize = nil
            cachedCloudMode = nil
            frameHistory?.invalidate()
        }
        var light = resources.blackTexture
        // Always enable blurred sun bloom whenever the sun is on-screen during day/dawn/dusk
        // (even behind heavy clouds!), plus whenever lightning is active.
        let needsBloom = uniforms.options.w > 0 && (uniforms.lightning.z > 0.001
            || (uniforms.atmosphere.x > 0.01 && uniforms.atmosphere.w < 0.999
                && uniforms.celestial.y > (uniforms.rendering.z > 0.5 ? -0.035 : -0.04)
                && uniforms.celestial.y < (uniforms.rendering.z > 0.5 ? 1.035 : 1.04)))
        if needsBloom {
            let downsample = max(4, min(8, Int(uniforms.clock.w)))
            let width = max(1, texture.width / downsample), height = max(1, texture.height / downsample)
            if emission?.width != width || emission?.height != height {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                                         width: width, height: height, mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
                emission = resources.device.makeTexture(descriptor: descriptor)
                blurred = resources.device.makeTexture(descriptor: descriptor)
            }
            if let emission, let blurred {
                let boundSolarBloom = uniforms.rendering.z > 0.5 && uniforms.rendering.z < 1.5 && uniforms.lightning.z <= 0.001
                var emissionScissor: MTLScissorRect?
                var blurClipRect = MPSRectNoClip
                var skipBloomPass = false
                if boundSolarBloom {
                    let aspect = max(0.01, Double(uniforms.viewport.w))
                    let opticalScale = min(1.0, sqrt(aspect))
                    let sunX = Double(uniforms.celestial.x - floor(uniforms.celestial.x))
                    let sunY = Double(uniforms.celestial.y)
                    let cx = sunX * Double(width)
                    let cy = sunY * Double(height)
                    let emitHalfW = ceil(0.46 * opticalScale / aspect * Double(width)) + 2
                    let emitHalfH = ceil(0.46 * opticalScale * Double(height)) + 2
                    let ex0 = max(0, Int(floor(cx - emitHalfW)))
                    let ey0 = max(0, Int(floor(cy - emitHalfH)))
                    let ex1 = min(width, Int(ceil(cx + emitHalfW)))
                    let ey1 = min(height, Int(ceil(cy + emitHalfH)))
                    if ex1 <= ex0 || ey1 <= ey0 {
                        skipBloomPass = true
                    } else {
                        emissionScissor = MTLScissorRect(x: ex0, y: ey0, width: ex1 - ex0, height: ey1 - ey0)
                        let blurHalfW = ceil(0.52 * opticalScale / aspect * Double(width)) + 4
                        let blurHalfH = ceil(0.52 * opticalScale * Double(height)) + 4
                        let bx0 = max(0, Int(floor(cx - blurHalfW)))
                        let by0 = max(0, Int(floor(cy - blurHalfH)))
                        let bx1 = min(width, Int(ceil(cx + blurHalfW)))
                        let by1 = min(height, Int(ceil(cy + blurHalfH)))
                        blurClipRect = MTLRegionMake2D(bx0, by0, max(1, bx1 - bx0), max(1, by1 - by0))
                    }
                }
                if !skipBloomPass {
                    let pass = emissionPass
                    pass.colorAttachments[0].texture = emission
                    pass.colorAttachments[0].loadAction = emissionScissor != nil ? .clear : .dontCare
                    pass.colorAttachments[0].storeAction = .store
                    if let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) {
                        encoder.label = "Visible sun / lightning emission"
                        if let emissionScissor {
                            encoder.setScissorRect(emissionScissor)
                        }
                        encoder.setRenderPipelineState(uniforms.rendering.z > 0.5 ? atmosphereEmissionPipeline : resources.emissionPipeline)
                        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                        if uniforms.rendering.z < 0.5 {
                            encoder.setVertexTexture(resources.cloudAtlas, index: 0)
                            encoder.setFragmentTexture(resources.cloudAtlas, index: 0)
                        }
                        encoder.setVertexTexture(cloudLayer, index: 3)
                        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
                        encoder.setFragmentTexture(cloudLayer, index: 3)
                        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                        drawLightning(encoder, uniforms: &uniforms, emission: true)
                        encoder.endEncoding()
                        let kernel = downsample >= 8 ? economicalBlur : blur
                        kernel.clipRect = blurClipRect
                        kernel.offset = blurClipRect.origin.x == 0 && blurClipRect.origin.y == 0
                            ? MPSOffset(x: 0, y: 0, z: 0)
                            : MPSOffset(x: blurClipRect.origin.x, y: blurClipRect.origin.y, z: 0)
                        kernel.encode(commandBuffer: buffer, sourceTexture: emission, destinationTexture: blurred)
                        light = blurred
                    }
                }
            }
        } else {
            releaseBloomTargets()
        }
        let pass = finalPass
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Full-resolution atmosphere + photographic moon + GPU precipitation"
        encoder.setRenderPipelineState(uniforms.rendering.z > 0.5 ? atmospherePipeline : resources.skyPipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        if uniforms.rendering.z < 0.5 {
            encoder.setVertexTexture(resources.cloudAtlas, index: 0)
            encoder.setFragmentTexture(resources.cloudAtlas, index: 0)
        }
        encoder.setVertexTexture(cloudLayer,index: 3)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        var haze = inputHaze
        encoder.setFragmentBytes(&haze,length: MemoryLayout<MoonlitHazeUniforms>.stride,index: 3)
        encoder.setFragmentTexture(resources.moonAlbedo, index: 1)
        encoder.setFragmentTexture(light, index: 2)
        encoder.setFragmentTexture(cloudLayer, index: 3)
        encoder.setFragmentTexture(resources.noiseVolume,index: 4)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if uniforms.rendering.z < 0.5 && (uniforms.clouds.x > 0.001 || uniforms.clouds.w > 0.001),
           let cloudPipeline = resources.cloudPipeline {
            encoder.setRenderPipelineState(cloudPipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: 24)
        }
        if let meteor, uniforms.rendering.z > 0.5, meteor.intensity > 0,
           let meteorPipeline = resources.meteorPipeline {
            // Small capped exposure smear in height units; speed does not stretch the path.
            var draw = MeteorDraw(headDirection: SIMD4(meteor.head.x,meteor.head.y,meteor.direction.x,meteor.direction.y),
                train: SIMD4(meteor.trainLength,0.75 / Float(texture.height),
                             min(0.006,meteor.speed / Float(max(15,framesPerSecond)) * 0.18),meteor.intensity))
            encoder.setRenderPipelineState(meteorPipeline)
            encoder.setVertexBytes(&uniforms,length: MemoryLayout<ShaderUniforms>.stride,index: 0)
            encoder.setVertexBytes(&draw,length: MemoryLayout<MeteorDraw>.stride,index: 1)
            encoder.setFragmentBytes(&draw,length: MemoryLayout<MeteorDraw>.stride,index: 1)
            encoder.drawPrimitives(type: .triangle,vertexStart: 0,vertexCount: 6)
        }
        drawLightning(encoder, uniforms: &uniforms, emission: false)
        let rain = RainRenderingBudget.rainCount(intensity: uniforms.weather.x,scale: uniforms.options.x)
        let snow = Int(uniforms.weather.y * 550 * uniforms.options.x)
        if rain > 0 || snow > 0 || widget.showsGuide {
            widget.vectors.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
                encoder.setVertexBytes(base,length: bytes.count,index: 2)
                encoder.setFragmentBytes(base,length: bytes.count,index: 2)
            }
        }
        if rain > 0 || snow > 0 {
            encoder.setRenderPipelineState(particlePipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
            if rain > 0 {
                var kind: UInt32 = 0
                encoder.setVertexBytes(&kind, length: 4, index: 1)
                encoder.drawPrimitives(type: quadPrimitive, vertexStart: 0, vertexCount: quadVertexCount, instanceCount: rain)
                if animated && widget.count > 0 {
                    kind = 2
                    encoder.setVertexBytes(&kind,length: 4,index: 1)
                    encoder.drawPrimitives(type: quadPrimitive,vertexStart: 0,vertexCount: quadVertexCount,instanceCount: (rain/10)*6)
                }
            }
            if snow > 0 {
                var kind: UInt32 = 1
                encoder.setVertexBytes(&kind, length: 4, index: 1)
                encoder.drawPrimitives(type: quadPrimitive, vertexStart: 0, vertexCount: quadVertexCount, instanceCount: snow)
            }
        }
        if widget.showsGuide && widget.count > 0 {
            var kind: UInt32 = 3
            encoder.setRenderPipelineState(particlePipeline)
            encoder.setVertexBytes(&uniforms,length: MemoryLayout<ShaderUniforms>.stride,index: 0)
            encoder.setVertexBytes(&kind,length: MemoryLayout<UInt32>.stride,index: 1)
            encoder.drawPrimitives(type: quadPrimitive,vertexStart: 0,vertexCount: quadVertexCount,instanceCount: widget.count)
        }
        encoder.endEncoding()
    }
}
