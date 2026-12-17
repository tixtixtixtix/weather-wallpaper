// swift Scripts/GenerateClouds.swift: original, offline 6-way volumetric cloud artwork, no third-party tools.
// Bakes:
//   - Clouds6Way_POS.png / Clouds6Way_NEG.png (4096x2048, 8x4 = 32 cohesive upper-sky banks, shoulders, horizon ridges & storm massifs)
//   - Towers6Way_POS.png / Towers6Way_NEG.png (2048x1024, 4 tall 512x1024 portrait thermal-plume Cumulus Congestus columns)
//   - Deck6Way_POS.png   / Deck6Way_NEG.png   (1024x1024, seamless 6-way overcast & storm ceiling deck)
//   - CirrusMap.png                           (2048x1024, seamless silky wind-sheared cirrus wisps & translucent veil)
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let bakerShader = root.appendingPathComponent("Scripts/CloudBaker.metal")
let resourcesDir = root.appendingPathComponent("Sources/WeatherWallpaper/Resources")
try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
    fatalError("A Metal GPU is required to bake 6-way volumetric cloud artwork")
}
print("Baking 6-way volumetric cloud lightmaps on \(device.name)...")
let t0 = CFAbsoluteTimeGetCurrent()

let source = try String(contentsOf: bakerShader, encoding: .utf8)
let library = try device.makeLibrary(source: source, options: nil)

func makePipeline(_ name: String) throws -> MTLComputePipelineState {
    guard let fn = library.makeFunction(name: name) else { fatalError("Missing kernel \(name)") }
    return try device.makeComputePipelineState(function: fn)
}

let pShape  = try makePipeline("generateShapeVolume")
let pCurl   = try makePipeline("generateCurlVolume")
let pHero   = try makePipeline("bakeHeroClouds6Way")
let pTowers = try makePipeline("bakeTowers6Way")
let pDeck   = try makePipeline("bakeOvercastDeck6Way")
let pCirrus = try makePipeline("bakeCirrusStrip")
let pDilate = try makePipeline("dilateSpriteEdges")

func make3D(_ size: Int) -> MTLTexture {
    let d = MTLTextureDescriptor()
    d.textureType = .type3D
    d.pixelFormat = .rgba16Float
    d.width = size; d.height = size; d.depth = size
    d.storageMode = .private
    d.usage = [.shaderRead, .shaderWrite]
    return device.makeTexture(descriptor: d)!
}

func make2D(_ w: Int, _ h: Int) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
    d.storageMode = .private
    d.usage = [.shaderRead, .shaderWrite]
    return device.makeTexture(descriptor: d)!
}

func savePNG(_ texture: MTLTexture, to url: URL) throws {
    let w = texture.width, h = texture.height, bpr = w * 4
    let buf = device.makeBuffer(length: bpr * h, options: .storageModeShared)!
    let cmd = queue.makeCommandBuffer()!
    let blit = cmd.makeBlitCommandEncoder()!
    blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
              sourceSize: MTLSize(width: w, height: h, depth: 1),
              to: buf, destinationOffset: 0, destinationBytesPerRow: bpr, destinationBytesPerImage: bpr * h)
    blit.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    if let err = cmd.error { throw err }

    let data = Data(bytes: buf.contents(), count: bpr * h)
    let provider = CGDataProvider(data: data as CFData)!
    let cs = CGColorSpace(name: CGColorSpace.linearSRGB)!
    let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr,
                        space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("Failed to write \(url.path)") }
}

func dilate(posIn: MTLTexture, negIn: MTLTexture, posOut: MTLTexture, negOut: MTLTexture, tileW: UInt32, tileH: UInt32) throws {
    var tileDim = SIMD2<UInt32>(tileW, tileH)
    let cmd = queue.makeCommandBuffer()!
    let enc = cmd.makeComputeCommandEncoder()!
    enc.setComputePipelineState(pDilate)
    enc.setTexture(posIn, index: 0); enc.setTexture(negIn, index: 1)
    enc.setTexture(posOut, index: 2); enc.setTexture(negOut, index: 3)
    enc.setBytes(&tileDim, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 0)
    enc.dispatchThreads(MTLSize(width: posIn.width, height: posIn.height, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    if let err = cmd.error { throw err }
}

// 1. 3D Noise Volumes
let shapeVol = make3D(128)
let curlVol  = make3D(64)
do {
    let cmd = queue.makeCommandBuffer()!
    let enc = cmd.makeComputeCommandEncoder()!
    enc.setComputePipelineState(pShape); enc.setTexture(shapeVol, index: 0)
    enc.dispatchThreads(MTLSize(width: 128, height: 128, depth: 128), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
    enc.setComputePipelineState(pCurl); enc.setTexture(curlVol, index: 0)
    enc.dispatchThreads(MTLSize(width: 64, height: 64, depth: 64), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    if let err = cmd.error { throw err }
}
print(String(format: "  [1/4] 3D billow & curl volumes in %.2fs", CFAbsoluteTimeGetCurrent() - t0))

// 2. Hero Cohesive Banks Atlas (4096x2048, 32 tiles)
let heroRawPos = make2D(4096, 2048), heroRawNeg = make2D(4096, 2048)
let heroPos    = make2D(4096, 2048), heroNeg    = make2D(4096, 2048)
do {
    let t1 = CFAbsoluteTimeGetCurrent()
    for row in 0..<4 {
        var rowOffset = UInt32(row * 512)
        let cmd = queue.makeCommandBuffer()!
        let enc = cmd.makeComputeCommandEncoder()!
        enc.setComputePipelineState(pHero)
        enc.setTexture(heroRawPos, index: 0); enc.setTexture(heroRawNeg, index: 1)
        enc.setTexture(shapeVol, index: 2); enc.setTexture(curlVol, index: 3)
        enc.setBytes(&rowOffset, length: 4, index: 0)
        enc.dispatchThreads(MTLSize(width: 4096, height: 512, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error { throw err }
    }
    try dilate(posIn: heroRawPos, negIn: heroRawNeg, posOut: heroPos, negOut: heroNeg, tileW: 512, tileH: 512)
    print(String(format: "  [2/4] 4096x2048 32-tile cohesive cloud banks in %.2fs", CFAbsoluteTimeGetCurrent() - t1))
}

// 3. Dedicated Tall Portrait Thermal-Plume Towering Cumulus Atlas (2048x1024 = 4x 512x1024)
let towerRawPos = make2D(2048, 1024), towerRawNeg = make2D(2048, 1024)
let towerPos    = make2D(2048, 1024), towerNeg    = make2D(2048, 1024)
do {
    let t2 = CFAbsoluteTimeGetCurrent()
    for col in 0..<4 {
        var colIndex = UInt32(col)
        let cmd = queue.makeCommandBuffer()!
        let enc = cmd.makeComputeCommandEncoder()!
        enc.setComputePipelineState(pTowers)
        enc.setTexture(towerRawPos, index: 0); enc.setTexture(towerRawNeg, index: 1)
        enc.setTexture(shapeVol, index: 2); enc.setTexture(curlVol, index: 3)
        enc.setBytes(&colIndex, length: 4, index: 0)
        enc.dispatchThreads(MTLSize(width: 512, height: 1024, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let err = cmd.error { throw err }
    }
    try dilate(posIn: towerRawPos, negIn: towerRawNeg, posOut: towerPos, negOut: towerNeg, tileW: 512, tileH: 1024)
    print(String(format: "  [3/4] 2048x1024 4 towering thermal-plume congestus in %.2fs", CFAbsoluteTimeGetCurrent() - t2))
}

// 4. Seamless Overcast Deck (1024x1024) + Silky Cirrus Strip (2048x1024)
let deckPos = make2D(1024, 1024), deckNeg = make2D(1024, 1024), cirrusTex = make2D(2048, 1024)
do {
    let t4 = CFAbsoluteTimeGetCurrent()
    let cmd = queue.makeCommandBuffer()!
    let enc = cmd.makeComputeCommandEncoder()!
    enc.setComputePipelineState(pDeck)
    enc.setTexture(deckPos, index: 0); enc.setTexture(deckNeg, index: 1)
    enc.setTexture(shapeVol, index: 2); enc.setTexture(curlVol, index: 3)
    enc.dispatchThreads(MTLSize(width: 1024, height: 1024, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    enc.setComputePipelineState(pCirrus)
    enc.setTexture(cirrusTex, index: 0); enc.setTexture(shapeVol, index: 1); enc.setTexture(curlVol, index: 2)
    enc.dispatchThreads(MTLSize(width: 2048, height: 1024, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    if let err = cmd.error { throw err }
    print(String(format: "  [4/4] Overcast deck & cirrus map in %.2fs", CFAbsoluteTimeGetCurrent() - t4))
}

try savePNG(heroPos, to: resourcesDir.appendingPathComponent("Clouds6Way_POS.png"))
try savePNG(heroNeg, to: resourcesDir.appendingPathComponent("Clouds6Way_NEG.png"))
try savePNG(towerPos, to: resourcesDir.appendingPathComponent("Towers6Way_POS.png"))
try savePNG(towerNeg, to: resourcesDir.appendingPathComponent("Towers6Way_NEG.png"))
try savePNG(deckPos, to: resourcesDir.appendingPathComponent("Deck6Way_POS.png"))
try savePNG(deckNeg, to: resourcesDir.appendingPathComponent("Deck6Way_NEG.png"))
try savePNG(cirrusTex, to: resourcesDir.appendingPathComponent("CirrusMap.png"))

print(String(format: "Done! Baked all 6-way cloud assets to %@ in %.2fs total.", resourcesDir.path, CFAbsoluteTimeGetCurrent() - t0))
