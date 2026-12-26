import AppKit
import MetalKit
import simd

// Exercise the production render passes on a small surface with a raised lamp.
// With no arguments, use only the built-in Metal shaders. Pass a local
// Metal-BSL directory to exercise the converted stages as well.
func checkAdjustments(directory: URL) throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw MetalPreviewError.unavailable }
    let profile: MetalProfile = try CommandLine.arguments.count == 1 ? .builtin
        : JSONDecoder().decode(MetalProfile.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
    let renderer = try MetalRenderer(device: device, profile: profile, directory: directory)
    let side = 224
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
        width: side, height: side, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = .renderTarget
    guard let texture = device.makeTexture(descriptor: descriptor),
          let plain = CanvasFloor.checkerboard.texturePNG() else { throw MetalPreviewError.memory }
    try renderer.updateTextures(["tile": plain], reset: true)
    func tile(_ id: String, color: [Float], emission: UInt8, cells: [Int32]) -> MetalMesh {
        let shape = ModelShape(points: [0,1,0, 0,1,1, 1,1,1, 1,1,0],
                               colors: Array(repeating: color, count: 4).flatMap { $0 },
                               uv: [0,1, 0,0, 1,0, 1,1], normals: [0,1,0, 0,1,0, 0,1,0, 0,1,0],
                               faceLight: [1], indices: [0,1,2, 0,2,3])
        return MetalMesh(shapeID: id, shape: shape, texture: "tile", cells: cells, emission: emission,
                         marker: false, translucent: false)
    }
    var cells: [Int32] = []
    for i: Int32 in -2...2 { for j: Int32 in -2...2 { cells += [i, 0, j] } }
    let ground = tile("tile", color: [0.83, 0.56, 0.32], emission: 0, cells: cells)
    let light = tile("lamp", color: [1, 1, 1], emission: 15, cells: [0, 1, 0])
    let geometry = try MetalSceneBuffers.prepare(device: device, chunks: ["probe": [ground, light]],
                                                 cached: [:], translucent: [])
    // One occluded cell with no sky or block light exercises the BSL light floor.
    let probeCells = geometry.batches[0].instances.contents().assumingMemoryBound(to: SIMD4<Float>.self)
    probeCells[2] = SIMD4<Float>(repeating: 0.5 / 16)
    let center = SIMD3<Float>(0.5, 1, 0.5)
    let camera = simd_float4x4(columns: ([1,0,0,0], [0,0,-1,0], [0,1,0,0], [0.5,20,0.5,1]))
    let projection = simd_float4x4(diagonal: [0.3, 0.3, -0.025, 1])
    let background = SIMD3<Float>(0.2, 0.4, 0.6)
    let sky = SIMD3<Float>(repeating: -1)
    let profiles = profile.isBuiltin ? [.studio, .bsl] : MetalLook.load(from: directory) + [.studio]
    var count = 0
    for style in profiles {
        var last: MetalFrame?
        func render(_ adjustments: MetalAdjustments, redraw: Bool, white: Bool = false,
                    color: SIMD3<Float>? = nil, shadows: Bool = true, minutes: Int = 800) throws -> [UInt8] {
            let options = MetalOptions(minutes: minutes, exposure: 1, shadows: shadows,
                                       style: style, adjustments: adjustments)
            let frame = MetalFrame(cameraTransform: camera, projection: projection, center: center,
                                   radius: 4, width: side, height: side, options: options,
                                   tilt: profile.sunPathRotation)
            precondition(frame.requiresLightingUpdate(from: last, profile: profile) == redraw, "Wrong pass invalidation")
            last = frame
            let command = try renderer.renderTexture(frame: frame, batches: geometry.batches, lines: [],
                                                      texture: texture, white: white, redraw: redraw,
                                                      background: color)
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            texture.getBytes(&pixels, bytesPerRow: side * 4, from: MTLRegionMake2D(0,0,side,side), mipmapLevel: 0)
            if color == sky {
                precondition(pixels[0...3].allSatisfy { $0 == 0 }, "Sky not transparent")
            } else if let color {
                precondition(pixels[0] == UInt8(color.z * 255) && pixels[1] == UInt8(color.y * 255)
                             && pixels[2] == UInt8(color.x * 255), "Background mismatch")
            } else if white {
                precondition(pixels[0...2].allSatisfy { $0 == 255 })
            }
            count += 1
            return pixels
        }
        let base = try render(.init(), redraw: true, color: background)
        for levels: SIMD3<Float> in [[0.18,1,1], [0,0.79,1], [0,1,0.7]] {
            let processed = try render(.init(levels:levels), redraw:false, color:background)
            precondition(processed != base, "No effect from levels on \(style.name)")
        }
        let contrast = try render(.init(contrast: 1.5), redraw: false, color: background)
        let mono = try render(.init(saturation: 0), redraw: false, color: background)
        let warm = try render(.init(warmth: 1), redraw: false, white: true, color: background)
        let reset = try render(.init(), redraw: false, color: background)
        precondition(contrast != base && warm != base && mono != base && reset == base)
        let probe = 4 * (side * 50 + 50)
        precondition(mono[probe] == mono[probe + 1] && mono[probe] == mono[probe + 2])
        let skyPixels = try render(.init(), redraw: false, color: sky)
        precondition(skyPixels[probe + 3] == 255 && skyPixels[probe...probe+3] == base[probe...probe+3])
        for (channel, adjustment) in [MetalAdjustments(blue: 0), .init(green: 0), .init(red: 0)].enumerated() {
            let result = try render(adjustment, redraw: false, color: background)
            precondition(result != base && result[probe + channel] == 0 && result[probe + 3] == 255)
        }
        _ = try render(.init(), redraw: false, white: true)
        let clouds = try render(.init(weather: 0.5), redraw: true, color: background)
        let rain = try render(.init(weather: 1), redraw: true, color: background)
        let angle = try render(.init(sunOffset: -34), redraw: true, color: background)
        precondition(base != clouds && clouds != rain && base != rain && angle != base, style.name)
        let dark = try render(.init(bloom: 0), redraw: true, color: background)
        let bright = try render(.init(bloom: 2), redraw: false, color: background)
        precondition((dark != bright) == (style.id != 21), "Bloom mismatch for \(style.name)")
        let noShadows = try render(.init(), redraw: true, color: background, shadows: false)
        let wet = try render(.init(weather: 1), redraw: true, color: background, shadows: false)
        precondition(noShadows != wet)
        if profile.isBuiltin { precondition(noShadows != base, "Shadow pass had no effect") }
        if style.id == 3 && profile.isBuiltin {
            let reference = try render(.init(), redraw: true, color: background)
            let controls: [String: Float] = ["BLOOM_RADIUS": 3, "VIBRANCE": 0, "VIGNETTE_STRENGTH": 1.2,
                "TONEMAP_LOWER_CURVE": 1.5, "TONEMAP_UPPER_CURVE": 1.5, "TONEMAP_WHITE_CURVE": 3,
                "TONEMAP_WHITE_PATH": 3, "MINLIGHT_I": 0, "MINLIGHT_R": 0, "MINLIGHT_G": 0, "MINLIGHT_B": 0]
            for key in controls.keys.sorted() {
                let adjustments = MetalAdjustments(bsl: [key: controls[key]!])
                let relight = key.hasPrefix("MINLIGHT_")
                let changed = try render(adjustments, redraw: relight, color: background)
                precondition(changed != reference, "No effect from \(key)")
                last = nil
                let uncached = try render(adjustments, redraw: true, color: background)
                precondition(uncached == changed, "Cached and full renders differ for \(key)")
                let reset = try render(.init(), redraw: relight, color: background)
                precondition(reset == reference, "Reset failed for \(key)")
            }
        } else if style.id == 3 {
            let defaults = profile.bslDefaults
            precondition(defaults.count == 48 && profile.stages["terrain.frag"]?.controls == profile.stages["terrainShadow.frag"]?.controls)
            let tone = profile.stages["tone.frag"]!.controls!
            var times = [String: Int]()
            for (phase, time) in [("M", 400), ("D", 720), ("E", 1040), ("N", 0)] {
                for source in ["AMBIENT_", "LIGHT_"] {
                    for axis in ["R", "G", "B", "I"] { times[source + phase + axis] = time }
                }
            }
            for minute in [0, 400, 720, 1040] {
                let original = try render(.init(), redraw: true, color: background, minutes: minute)
                let explicit = try render(.init(bsl: defaults), redraw: true, color: background, minutes: minute)
                precondition(original == explicit, "Mismatched BSL preset")
                var lastWasTone = false
                for name in defaults.keys.sorted() where (times[name] ?? 720) == minute {
                    let alternate: [String:Float] = [
                        "BLOOM_RADIUS": 3, "TONEMAP_WHITE_CURVE": 4, "TONEMAP_UPPER_CURVE": 1.5,
                        "TONEMAP_LOWER_CURVE": 1.5, "EXPOSURE": -2
                    ]
                    let value = alternate[name] ?? (name.hasSuffix("I") ? 0.05 : 0)
                    let isTone = tone[name] != nil
                    let changed = try render(.init(bsl: [name: value]), redraw: !isTone || !lastWasTone,
                                             color: background, minutes: minute)
                    lastWasTone = isTone
                    precondition(changed != original, "Inactive BSL parameter \(name)")
                }
            }
            _ = try render(.init(), redraw: true, color: background)
            let cached = try render(.init(bsl: ["EXPOSURE": -1]), redraw: false, color: background)
            last = nil
            let complete = try render(.init(bsl: ["EXPOSURE": -1]), redraw: true, color: background)
            precondition(cached == complete, "Tone-only pass differs from full render")
            print("Verified", defaults.count, "BSL controls")
        }
        print("OK", style.name)
    }
    print(device.name, profiles.count, "styles", count, "frames")
}

do {
    try checkAdjustments(directory: URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "no-shader-resources", isDirectory: true))
} catch {
    print(error)
    exit(1)
}
