import AppKit
import MetalKit
import simd

// No arguments tests the release pipeline. An optional path tests a local conversion.
func checkFloor(_ directory: URL) throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw MetalPreviewError.unavailable }
    let profile: MetalProfile = try CommandLine.arguments.count == 1 ? .builtin
        : JSONDecoder().decode(MetalProfile.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
    let renderer = try MetalRenderer(device: device, profile: profile, directory: directory)
    let side = 256
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
        width: side, height: side, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = .renderTarget
    guard let texture = device.makeTexture(descriptor: descriptor),
          let plain = CanvasFloor.checkerboard.texturePNG() else { throw MetalPreviewError.memory }
    let patch = FloorPatch.cubes(texture: plain)
    let glass = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 64, bitsPerPixel: 32)!
    for y in 0..<16 {
        for x in 0..<16 {
            glass.setColor(NSColor(deviceRed: 0.3, green: 0.6, blue: 1, alpha: x < 8 ? 0.0 : 0.6), atX: x, y: y)
        }
    }
    let glassID = FloorPatch.prefix + "glass"
    var textures = patch.textures
    textures[glassID] = glass.representation(using: .png, properties: [:])
    textures[CanvasFloor.textureID] = plain
    textures["document"] = plain
    try renderer.updateTextures(textures, reset: true)
    let projection = simd_float4x4(diagonal: [1.0/6, 1.0/6, -0.025, 1])
    let eye = SIMD3<Float>(0,20,0)
    let camera = simd_float4x4(columns: ([1,0,0,0], [0,0,-1,0], [0,1,0,0], SIMD4(eye,1)))
    func layout(size: Int, x: Float = 0) -> FloorLayout {
        FloorLayout(patch: patch, size: size, eye: eye, target: .zero, origin: [x,0,0],
                    base: 0, projection: projection)
    }
    func meshes(_ layout: FloorLayout, glass: Bool = false) -> [MetalMesh] {
        patch.parts.map { part in
            MetalMesh(shapeID: FloorPatch.prefix + part.edge, shape: part.shape,
                      texture: glass ? glassID : part.texture, cells: layout.cells(part.edge, local: false),
                      emission: part.emission, marker: false, translucent: glass)
        }
    }
    let finite = layout(size: 8)
    var floor = MetalFloorBuffers()
    try floor.update(device: device, meshes: meshes(finite), plane: finite.distant)
    let first = floor.batches[0]
    precondition(floor.batches.count == 5 && floor.batches.allSatisfy(\.isFloor))
    precondition(first.count == 4 && first.geometry.indexCount == 16 * 2 * 6)
    let anchors = first.instances.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    for i in 0..<first.count { precondition(abs(anchors[4*i].y + 1.002) < 0.00001) }
    try floor.update(device: device, meshes: meshes(layout(size: 8, x: 4)), plane: nil)
    precondition(first.geometry.vertices === floor.batches[0].geometry.vertices)
    precondition(first.instances !== floor.batches[0].instances)
    precondition(floor.batches[0].center.x == first.center.x + 4)
    try floor.update(device: device, meshes: meshes(finite), plane: nil)
    let fixed = floor.batches
    try floor.update(device: device, meshes: meshes(finite, glass: true), plane: nil)
    let translucent = floor.batches
    precondition(translucent.allSatisfy(\.translucent))
    let auto = layout(size: 0)
    try floor.update(device: device, meshes: meshes(auto), plane: auto.distant)
    let extended = floor.batches
    precondition(extended.count == 2 && extended.first?.texture == CanvasFloor.textureID)
    precondition(extended[1].count == auto.radius * auto.radius / 4)
    let shape = ModelShape(points: [-1,2,-1, -1,2,1, 1,2,1, 1,2,-1],
        colors: Array(repeating: 0.5, count: 12), uv: [0,1, 0,0, 1,0, 1,1],
        normals: [0,1,0, 0,1,0, 0,1,0, 0,1,0], faceLight: [1], indices: [0,1,2,0,2,3])
    let document = MetalMesh(shapeID: "document", shape: shape, texture: "document", cells: [0,0,0],
                             emission: 0, marker: false, translucent: false)
    let scene = try MetalSceneBuffers.prepare(device: device, chunks: ["chunk": [document]],
                                             cached: [:], translucent: [])
    let bg: [UInt8] = [153, 102, 51, 255]
    let styles = profile.isBuiltin ? [MetalLook.studio, .bsl] : MetalLook.load(from: directory)
    for style in styles {
        func render(_ ground: [MetalBatch], document: Bool = false, shadows: Bool = true,
                    view: simd_float4x4? = nil, zoom: simd_float4x4? = nil) throws -> [UInt8] {
            let frame = MetalFrame(cameraTransform: view ?? camera, projection: zoom ?? projection, center: .zero,
                                   radius: 8, width: side, height: side,
                                   options: MetalOptions(minutes: 870, exposure: 1, shadows: shadows, style: style),
                                   tilt: profile.sunPathRotation)
            let command = try renderer.renderTexture(frame: frame, batches: document ? scene.batches : [],
                                                      lines: [], texture: texture, background: [0.2,0.4,0.6],
                                                      floor: ground)
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            texture.getBytes(&pixels, bytesPerRow: side * 4, from: MTLRegionMake2D(0,0,side,side), mipmapLevel: 0)
            return pixels
        }
        let opaque = try render(fixed)
        let glassImage = try render(translucent)
        let infinite = try render(extended)
        let lit = try render(fixed, document: true, shadows: false)
        let shade = try render(fixed, document: true)
        let wide = simd_float4x4(diagonal: [1.0/48, 1.0/48, -0.025, 1])
        let plane = try render([extended[0]], zoom: wide)
        let joined = try render(extended, zoom: wide)
        let bottom = simd_float4x4(columns: ([1,0,0,0], [0,0,1,0], [0,-1,0,0], [0,-20,0,1]))
        let underside = try render(fixed, view: bottom)
        var sideView = matrix_identity_float4x4
        sideView.columns.3 = [0,-0.5,20,1]
        let edge = try render(fixed, view: sideView)
        precondition(opaque.prefix(4).elementsEqual(bg) && !infinite.prefix(4).elementsEqual(bg))
        precondition(glassImage != opaque && lit != shade, "Missing blend or shadows for \(style.name)")
        let center = 4 * (side * 128 + 128)
        precondition(!opaque[center..<center+4].elementsEqual(bg))
        precondition(!infinite[center..<center+4].elementsEqual(bg))
        precondition(plane[center..<center+4].elementsEqual(bg) && !plane.prefix(4).elementsEqual(bg))
        precondition(!underside[center..<center+4].elementsEqual(bg))
        precondition(!edge[center..<center+4].elementsEqual(bg))
        for i in 0..<side {
            for start in [4 * (side * 128 + i), 4 * (side * i + 128)] {
                precondition(!joined[start..<start+4].elementsEqual(bg), "Open floor seam for \(style.name)")
            }
        }
        var holes = 0
        for x in 50..<206 {
            let start = 4 * (side * 128 + x)
            if glassImage[start..<start+4].elementsEqual(bg) { holes += 1 }
        }
        precondition(holes > 40 && holes < 116, "Missing glass cutouts for \(style.name)")
    }
    try floor.update(device: device, meshes: [], plane: nil)
    renderer.pruneFloorTextures(in: ["document": plain])
    precondition(floor.batches.isEmpty && scene.batches.count == 1 && scene.geometry.count == 1)
    print(device.name, styles.count, "styles", styles.count * 9, "floor renders passed")
}

do {
    try checkFloor(URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "no-shader-resources", isDirectory: true))
} catch {
    print(error)
    exit(1)
}
