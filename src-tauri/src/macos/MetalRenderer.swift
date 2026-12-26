import MetalKit
import simd

enum MetalPreviewError: LocalizedError {
    case unavailable, assets, geometry, memory, render
    var errorDescription: String? {
        switch self {
        case .unavailable: return "当前设备无法使用 Metal。"
        case .assets: return "Metal 渲染资源不完整。"
        case .geometry: return "无法载入当前方块模型。"
        case .memory: return "无法分配画布显存。"
        case .render: return "Metal 未能绘制画布。"
        }
    }
}

private struct MetalPass {
    let pipeline: MTLRenderPipelineState
    let vertex, fragment: MetalStage
    let name: String
}

private let guideSource = """
#include <metal_stdlib>
using namespace metal;
struct LineVertex { float4 position [[position]]; };
vertex LineVertex lineVertex(uint id [[vertex_id]], const device float3 *points [[buffer(0)]],
                             constant float4x4 &viewProjection [[buffer(1)]]) {
    float4 p = viewProjection * float4(points[id], 1);
    p.z = (p.z + p.w) * 0.5;
    return {p};
}
fragment float4 lineFragment(LineVertex in [[stage_in]], constant float4 &color [[buffer(0)]],
                             depth2d<float,access::read> sceneDepth [[texture(0)]]) {
    uint2 size = uint2(sceneDepth.get_width(), sceneDepth.get_height());
    uint2 coord = uint2(in.position.xy);
    coord.y = size.y - 1 - coord.y;
    if (color.a < 0.8 && in.position.z > sceneDepth.read(coord)) discard_fragment();
    return color;
}
"""

struct MetalGuide {
    let points: [SIMD3<Float>]
    let color: SIMD4<Float>
}

/// Display-referred channel counts. Empty depth has zero alpha in the sampling pass.
struct LightHistogram: Equatable, Sendable {
    private(set) var red = [Int](repeating: 0, count: 256)
    private(set) var green = [Int](repeating: 0, count: 256)
    private(set) var blue = [Int](repeating: 0, count: 256)
    private(set) var luminance = [Int](repeating: 0, count: 256)
    private(set) var count = 0

    init() {}

    fileprivate init(bgra: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) {
        for y in 0..<height {
            let row = bgra.advanced(by: y * bytesPerRow).assumingMemoryBound(to: SIMD4<UInt8>.self)
            for x in 0..<width {
                let pixel = row[x]
                // Partial edge coverage contains premultiplied RGB.
                guard pixel.w == 255 else { continue }
                let r = Int(pixel.z), g = Int(pixel.y), b = Int(pixel.x)
                red[r] += 1
                green[g] += 1
                blue[b] += 1
                luminance[(2126*r + 7152*g + 722*b + 5000) / 10000] += 1
                count += 1
            }
        }
    }

    func percentile(_ fraction: Double) -> Double {
        guard count > 0, fraction.isFinite else { return 0 }
        var rank = max(1, Int(ceil(min(1, max(0, fraction)) * Double(count))))
        for (level, pixels) in luminance.enumerated() {
            rank -= pixels
            if rank <= 0 { return Double(level) / 255 }
        }
        return 1
    }
}

final class MetalRenderer {
    let device: MTLDevice
    let profile: MetalProfile
    private let queue: MTLCommandQueue
    private let quad: MTLBuffer
    private let depth: MTLDepthStencilState
    private let nearest, linear, noiseSampler, shadowSampler, floorSampler: MTLSamplerState
    private let guides: MTLRenderPipelineState
    private let loader: MTKTextureLoader
    private var passes = [String: MetalPass]()
    private var images = [String: MTLTexture]()
    private var floorTextureIDs = Set<String>()
    private var attachments = [String: MTLTexture]()
    private var histogramTarget: MTLTexture?
    private var viewport = SIMD2<Int>.zero
    private var lastAdjustments = MetalAdjustments()
    private var fallback: MTLTexture
    private static let loadOptions: [MTKTextureLoader.Option: Any] = [.SRGB: false, .generateMipmaps: false]

    init(device: MTLDevice, profile: MetalProfile, directory: URL) throws {
        self.device = device
        self.profile = profile
        guard let queue = device.makeCommandQueue() else { throw MetalPreviewError.unavailable }
        self.queue = queue
        let loader = MTKTextureLoader(device: device)
        self.loader = loader
        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .less
        dd.isDepthWriteEnabled = true
        guard let depth = device.makeDepthStencilState(descriptor: dd) else { throw MetalPreviewError.unavailable }
        self.depth = depth

        func sampler(_ filter: MTLSamplerMinMagFilter, wrap: Bool = false, compare: Bool = false) throws -> MTLSamplerState {
            let d = MTLSamplerDescriptor()
            d.minFilter = filter
            d.magFilter = filter
            d.sAddressMode = wrap ? .repeat : .clampToEdge
            d.tAddressMode = d.sAddressMode
            if compare { d.compareFunction = .lessEqual }
            guard let state = device.makeSamplerState(descriptor: d) else { throw MetalPreviewError.unavailable }
            return state
        }
        nearest = try sampler(.nearest)
        linear = try sampler(.linear)
        noiseSampler = try sampler(.linear, wrap: true)
        shadowSampler = try sampler(.nearest, compare: true)
        let ground = MTLSamplerDescriptor()
        ground.minFilter = .linear
        ground.magFilter = .nearest
        ground.mipFilter = .linear
        ground.sAddressMode = .repeat
        ground.tAddressMode = .repeat
        guard let tiles = device.makeSamplerState(descriptor: ground) else { throw MetalPreviewError.unavailable }
        floorSampler = tiles
        var vertices = [SIMD4<Float>]()
        for p: SIMD2<Float> in [[-1,-1],[1,-1],[-1,1],[-1,1],[1,-1],[1,1]] {
            vertices.append(SIMD4(p.x, p.y, 0, 1))
            vertices.append(SIMD4((p.x+1)/2, (p.y+1)/2, 0, 1))
        }
        guard let quad = device.buffer(for: vertices) else { throw MetalPreviewError.memory }
        self.quad = quad

        func solid(_ rgba: SIMD4<UInt8>) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            guard let t = device.makeTexture(descriptor: d) else { throw MetalPreviewError.memory }
            withUnsafeBytes(of: rgba) { t.replace(region: MTLRegionMake2D(0,0,1,1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 4) }
            return t
        }
        fallback = try solid([128,128,128,255])
        if !profile.isBuiltin {
            attachments["normals"] = try solid([128,128,255,255])
            attachments["specular"] = try solid(.zero)
            attachments["colortex2"] = attachments["specular"]
            attachments["noisetex"] = try loader.newTexture(URL: directory.appendingPathComponent("noise.png"), options: Self.loadOptions)
        }

        let library = try device.makeLibrary(source: guideSource, options: nil)
        let guide = MTLRenderPipelineDescriptor()
        guide.vertexFunction = library.makeFunction(name: "lineVertex")
        guide.fragmentFunction = library.makeFunction(name: "lineFragment")
        guide.colorAttachments[0].pixelFormat = .bgra8Unorm
        Self.enableBlending(guide)
        guides = try device.makeRenderPipelineState(descriptor: guide)
        if profile.isBuiltin {
            let builtin = try device.makeLibrary(source: BuiltinMetal.source, options: nil)
            for name in ["terrainStyle", "packFinish", "shadow", "fxaa", "finalDisplay"] {
                try makePass(name, directory: directory, styles: builtin)
            }
        } else {
            for name in ["terrain", "terrainShadow", "shadow", "bloom", "tone", "fxaa", "finalDisplay"] {
                try makePass(name, directory: directory)
            }
            let source = try MetalStyleShader.source(directory: directory)
            let styles = try device.makeLibrary(source: source, options: nil)
            try makePass("terrainStyle", directory: directory, styles: styles)
            try makePass("packFinish", directory: directory, styles: styles)
        }
    }

    private static func enableBlending(_ descriptor: MTLRenderPipelineDescriptor) {
        let color = descriptor.colorAttachments[0]!
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }

    private func makePass(_ name: String, directory: URL, styles: MTLLibrary? = nil) throws {
        let pack = name == "terrainStyle"
        let finish = name == "packFinish"
        let asset = pack ? "terrain" : finish ? "fxaa" : name
        func stage(_ ext: String) throws -> MetalStage {
            if profile.isBuiltin { return BuiltinMetal.stages[name+"."+ext] ?? BuiltinMetal.empty }
            guard let stage = profile.stages[asset+"."+ext], (0...4096).contains(stage.size)
            else { throw MetalPreviewError.assets }
            return stage
        }
        let vs = try stage("vert"), fs = try stage("frag")
        func compile(_ ext: String) throws -> MTLFunction {
            if let styles, profile.isBuiltin || pack || ext == "frag" {
                let names = BuiltinMetal.functions(name)
                guard let fn = styles.makeFunction(name: ext == "vert" ? names.vertex : names.fragment)
                else { throw MetalPreviewError.assets }
                return fn
            }
            let source = try String(contentsOf: directory.appendingPathComponent(asset + "." + ext + ".metal"), encoding: .utf8)
            let library = try device.makeLibrary(source: source, options: nil)
            guard let main = library.makeFunction(name: "main0") else { throw MetalPreviewError.assets }
            return main
        }
        let p = MTLRenderPipelineDescriptor()
        p.label = "Builder " + name
        p.vertexFunction = try compile("vert")
        p.fragmentFunction = try compile("frag")
        let geometry = name.hasPrefix("terrain") || name == "shadow"
        let layout = MTLVertexDescriptor()
        func attribute(_ slot: Int, _ offset: Int, _ buffer: Int) {
            layout.attributes[slot].bufferIndex = buffer
            layout.attributes[slot].offset = offset
            layout.attributes[slot].format = slot == 1 ? .float3 : .float4
        }
        if geometry {
            for i in 0..<8 { attribute(i, i*16, 10) }
            for i in 9...12 { attribute(i, (i-9)*16, 11) }
            layout.layouts[10].stride = 128
            layout.layouts[11].stride = 64
            layout.layouts[11].stepFunction = .perInstance
            layout.layouts[11].stepRate = 1
            p.depthAttachmentPixelFormat = .depth32Float
        } else {
            attribute(0, 0, 10)
            attribute(2, 16, 10)
            layout.layouts[10].stride = 32
        }
        p.vertexDescriptor = layout
        p.colorAttachments[0].pixelFormat = name == "finalDisplay" ? .bgra8Unorm : .rgba8Unorm
        if name.hasPrefix("terrain") {
            p.colorAttachments[0].pixelFormat = .rgba16Float
            if !pack { for i in 1...3 { p.colorAttachments[i].pixelFormat = .rgba8Unorm } }
        }
        if name == "tone" { p.colorAttachments[1].pixelFormat = .rgba8Unorm }
        func store(_ key: String) throws {
            passes[key] = MetalPass(pipeline: try device.makeRenderPipelineState(descriptor: p),
                                    vertex: vs, fragment: fs, name: name)
        }
        try store(name)
        if name.hasPrefix("terrain") {
            Self.enableBlending(p)
            try store(name+"Blend")
        }
    }

    private func resize(width: Int, height: Int) throws {
        guard viewport != SIMD2(width, height) else { return }
        func allocate(_ name: String, _ format: MTLPixelFormat, transient: Bool = false, shadow: Bool = false) throws {
            let size = min(2048, max(256, profile.shadowMapResolution))
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: shadow ? size : width,
                                                             height: shadow ? size : height, mipmapped: false)
            d.storageMode = transient && device.supportsFamily(.apple1) ? .memoryless : .private
            d.usage = transient ? .renderTarget : [.renderTarget, .shaderRead]
            guard let texture = device.makeTexture(descriptor: d) else { throw MetalPreviewError.memory }
            texture.label = name
            attachments[name] = texture
        }
        try allocate("colortex0", .rgba16Float)
        try allocate("depthtex0", .depth32Float)
        try allocate("shadowtex0", .depth32Float, shadow: true)
        try allocate("shadowColor", .rgba8Unorm, transient: true, shadow: true)
        if !profile.isBuiltin {
            for name in ["g3", "g6", "g7", "history"] { try allocate(name, .rgba8Unorm, transient: true) }
            try allocate("bloom", .rgba8Unorm)
        }
        for name in ["tone", "fxaa"] { try allocate(name, .rgba8Unorm) }
        viewport = SIMD2(width, height)
    }

    func updateTextures(_ changes: [String: Data], reset: Bool) throws {
        if reset {
            images.removeAll()
            floorTextureIDs.removeAll()
        }
        for (key, data) in changes {
            var opts = Self.loadOptions
            if key == CanvasFloor.textureID { opts[.generateMipmaps] = true }
            images[key] = try loader.newTexture(data: data, options: opts)
            if key == CanvasFloor.textureID || key.hasPrefix(FloorPatch.prefix) { floorTextureIDs.insert(key) }
        }
    }

    func pruneFloorTextures(in textures: [String: Data]) {
        for key in floorTextureIDs where textures[key] == nil {
            images.removeValue(forKey: key)
            floorTextureIDs.remove(key)
        }
    }

    private func encoder(_ cmd: MTLCommandBuffer, _ pass: MetalPass, _ frame: MetalFrame,
                         colors: [MTLTexture], depthTarget: MTLTexture? = nil,
                         input: String? = nil, background: SIMD3<Float>? = nil) throws -> MTLRenderCommandEncoder {
        let d = MTLRenderPassDescriptor()
        for (i, color) in colors.enumerated() {
            let target = d.colorAttachments[i]!
            target.texture = color
            target.loadAction = .clear
            target.clearColor = MTLClearColorMake(0,0,0,0)
            target.storeAction = i == 0 && pass.name != "shadow" ? .store : .dontCare
        }
        if let depthTarget {
            d.depthAttachment.texture = depthTarget
            d.depthAttachment.loadAction = .clear
            d.depthAttachment.storeAction = .store
            d.depthAttachment.clearDepth = 1
        }
        guard let e = cmd.makeRenderCommandEncoder(descriptor: d) else { throw MetalPreviewError.render }
        e.label = pass.name
        e.setRenderPipelineState(pass.pipeline)
        if pass.name == "terrainStyle" {
            frame.lightParameters.withUnsafeBytes { raw in
                e.setVertexBytes(raw.baseAddress!, length: raw.count, index: 0)
                e.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 0)
            }
            e.setFragmentTexture(attachments["shadowtex0"], index: 1)
            e.setFragmentSamplerState(shadowSampler, index: 1)
            return e
        }
        if pass.vertex.size > 0 {
            frame.uniforms(pass.vertex, pass: pass.name).withUnsafeBytes { raw in
                if let start = raw.baseAddress { e.setVertexBytes(start, length: raw.count, index: 0) }
            }
        }
        if pass.name == "packFinish" {
            frame.finishParameters.withUnsafeBytes { raw in
                e.setFragmentBytes(raw.baseAddress!, length: raw.count, index: 0)
            }
            e.setFragmentTexture(attachments["colortex0"], index: 0)
            e.setFragmentSamplerState(linear, index: 0)
            return e
        }
        var fragment = frame.uniforms(pass.fragment, pass: pass.name)
        if let background, let offset = pass.fragment.offsets["previewCanvas"] {
            // The sky layer needs premultiplied coverage at the silhouette.
            // The depth mask remains independent of the material's RGB.
            let mode: Float = background == SIMD3<Float>(repeating: -1) ? -1 : 1
            withUnsafeBytes(of: SIMD4(background, mode)) { fragment.replaceSubrange(offset..<offset+16, with: $0) }
        }
        if !fragment.isEmpty {
            fragment.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        }
        for (key, slot) in pass.fragment.textures {
            let sampler: MTLSamplerState
            switch key {
            case "terrainAtlas", "tex": continue
            case "shadowtex0": sampler = shadowSampler
            case "normals", "specular", "previewDepth": sampler = nearest
            case "noisetex": sampler = noiseSampler
            default: sampler = linear
            }
            let name = key == "colortex1" ? (input ?? key) : (key == "previewDepth" ? "depthtex0" : key)
            e.setFragmentTexture(attachments[name], index: slot)
            e.setFragmentSamplerState(sampler, index: slot)
        }
        return e
    }

    private func geometry(_ cmd: MTLCommandBuffer, _ frame: MetalFrame, _ batches: [MetalBatch],
                          shadow: Bool, floor: [MetalBatch] = []) throws {
        let pack = !shadow && (profile.isBuiltin || frame.style.id != 3)
        let name = shadow ? "shadow" : pack ? "terrainStyle" : (frame.shadows ? "terrainShadow" : "terrain")
        guard let pass = passes[name] else { throw MetalPreviewError.assets }
        let colors = shadow ? ["shadowColor"] : pack ? ["colortex0"] : ["colortex0", "g3", "g6", "g7"]
        let e = try encoder(cmd, pass, frame, colors: colors.map { attachments[$0]! },
                            depthTarget: attachments[shadow ? "shadowtex0" : "depthtex0"])
        e.setDepthStencilState(depth)
        let slot = pack ? 0 : pass.fragment.textures[shadow ? "tex" : "terrainAtlas"]!
        e.setFragmentSamplerState(nearest, index: slot)
        var uniforms = pack ? Data() : frame.uniforms(pass.fragment, pass: name)
        var previousSize = SIMD2<Int32>.zero
        func submit(_ batch: MetalBatch) {
            let texture = images[batch.texture] ?? fallback
            let size = SIMD2(Int32(texture.width), Int32(texture.height))
            if !pack, let start = pass.fragment.offsets["atlasSize"], size != previousSize {
                withUnsafeBytes(of: size) { uniforms.replaceSubrange(start..<start+8, with: $0) }
                uniforms.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
                previousSize = size
            }
            e.setVertexBuffer(batch.geometry.vertices, offset: 0, index: 10)
            e.setVertexBuffer(batch.instances, offset: 0, index: 11)
            e.setFragmentTexture(texture, index: slot)
            // Only the distant plane repeats. A nearby model keeps the exact
            // UV bounds and nearest sampling of an editable block.
            e.setFragmentSamplerState(batch.texture == CanvasFloor.textureID ? floorSampler : nearest, index: slot)
            e.drawIndexedPrimitives(type: .triangle, indexCount: batch.geometry.indexCount, indexType: .uint32,
                                    indexBuffer: batch.geometry.indices, indexBufferOffset: 0, instanceCount: batch.count)
        }
        for batch in batches where !batch.translucent && (!shadow || (!batch.marker && !batch.isFloor)) { submit(batch) }
        if !shadow {
            for batch in floor where !batch.translucent { submit(batch) }
            let transparent = batches.filter(\.translucent).sorted {
                simd_distance_squared($0.center, frame.camera) > simd_distance_squared($1.center, frame.camera)
            }
            if !transparent.isEmpty || floor.contains(where: \.translucent) {
                e.setRenderPipelineState(passes[name+"Blend"]!.pipeline)
                // Viewed from above, the ground is behind any overlapping glass
                // in the structure, even if their batch centroids suggest otherwise.
                for batch in floor where batch.translucent { submit(batch) }
                for batch in transparent { submit(batch) }
            }
        }
        e.endEncoding()
    }

    func render(frame: MetalFrame, batches: [MetalBatch], lines: [MetalGuide],
                drawable: CAMetalDrawable, white: Bool, redraw: Bool,
                background: SIMD3<Float>? = nil, floor: [MetalBatch] = []) throws -> MTLCommandBuffer {
        let cmd = try renderTexture(frame: frame, batches: batches, lines: lines, texture: drawable.texture,
                                    white: white, redraw: redraw, background: background, floor: floor)
        cmd.present(drawable)
        return cmd
    }

    // Reuse the current FXAA and depth attachments. The same queue orders this
    // pass after the last committed scene, even if the window is still drawing.
    func sampleHistogram(frame: MetalFrame, completion: @escaping @Sendable (LightHistogram?) -> Void) {
        guard viewport.x > 0, viewport.y > 0, let pass = passes["finalDisplay"],
              let cmd = queue.makeCommandBuffer() else { completion(nil); return }
        let scale = min(1, 224.0 / Double(max(viewport.x, viewport.y)))
        let width = max(1, Int((Double(viewport.x) * scale).rounded()))
        let height = max(1, Int((Double(viewport.y) * scale).rounded()))
        let stride = (4 * width + 255) & ~255
        if histogramTarget?.width != width || histogramTarget?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: width, height: height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = .renderTarget
            histogramTarget = device.makeTexture(descriptor: descriptor)
        }
        guard let target = histogramTarget,
              let pixels = device.makeBuffer(length: stride * height, options: .storageModeShared),
              let display = try? encoder(cmd, pass, frame, colors: [target], input: "fxaa",
                                         background: SIMD3<Float>(repeating: -1))
        else { completion(nil); return }
        display.label = "Builder Histogram"
        display.setVertexBuffer(quad, offset: 0, index: 10)
        display.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        display.endEncoding()
        guard let copy = cmd.makeBlitCommandEncoder() else { completion(nil); return }
        copy.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: pixels, destinationOffset: 0, destinationBytesPerRow: stride,
                  destinationBytesPerImage: stride * height)
        copy.endEncoding()
        cmd.addCompletedHandler { finished in
            guard finished.status == .completed else { completion(nil); return }
            completion(LightHistogram(bgra: pixels.contents(), width: width, height: height, bytesPerRow: stride))
        }
        cmd.commit()
    }

    func renderTexture(frame: MetalFrame, batches: [MetalBatch], lines: [MetalGuide], texture: MTLTexture,
                       white: Bool = false, redraw: Bool = true,
                       background: SIMD3<Float>? = nil, floor: [MetalBatch] = []) throws -> MTLCommandBuffer {
        try resize(width: texture.width, height: texture.height)
        guard let cmd = queue.makeCommandBuffer() else { throw MetalPreviewError.render }
        if redraw {
            if frame.shadows { try geometry(cmd, frame, batches, shadow: true) }
            try geometry(cmd, frame, batches, shadow: false, floor: floor)
        }
        // Bloom strength and radius change how tone mapping combines the existing
        // blur levels. No new shadow, terrain or blur pyramid pass is needed.
        let toneChanged = lastAdjustments.bloom != frame.adjustments.bloom || lastAdjustments.bsl != frame.adjustments.bsl
        let lighting = !profile.isBuiltin && frame.style.id == 3 ? [("bloom", "colortex0"), ("tone", "bloom")] : [("packFinish", "colortex0")]
        for (name, input) in lighting + [("fxaa", "tone"), ("finalDisplay", "fxaa")] {
            if !redraw && name != "finalDisplay" && (!toneChanged || name == "bloom") { continue }
            let out = name == "finalDisplay" ? texture : attachments[name == "packFinish" ? "tone" : name]!
            var colors = [out]
            if name == "tone" { colors.append(attachments["history"]!) }
            guard let pass = passes[name] else { throw MetalPreviewError.assets }
            let canvas = background ?? (white ? SIMD3<Float>(repeating: 1) : nil)
            let e = try encoder(cmd, pass, frame, colors: colors, input: input, background: canvas)
            e.setVertexBuffer(quad, offset: 0, index: 10)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            if name == "finalDisplay" {
                e.setRenderPipelineState(guides)
                var transform = frame.projection * frame.view
                e.setVertexBytes(&transform, length: 64, index: 1)
                e.setFragmentTexture(attachments["depthtex0"], index: 0)
                for line in lines where !line.points.isEmpty {
                    guard let buffer = device.buffer(for: line.points) else { continue }
                    e.setVertexBuffer(buffer, offset: 0, index: 0)
                    var color = line.color
                    e.setFragmentBytes(&color, length: 16, index: 0)
                    e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: line.points.count)
                }
            }
            e.endEncoding()
        }
        lastAdjustments = frame.adjustments
        return cmd
    }
}
