import Foundation
import MetalKit
import simd

// Independent reference for the 1×1 horizontal quad projected into the viewport.
// Estimate coverage by 8×8 stratified samples only along its four boundary lines.
func referenceCoverage(side: Int, halfWidth: Double, c: Double, s: Double) -> [Double] {
    func distance(_ x: Double, _ y: Double) -> Double {
        max(abs(c*x + s*y), abs(s*x - c*y)) - halfWidth
    }
    let center = Double(side)/2 - 0.5
    var reference = [Double](repeating:0,count:side*side)
    for y in 0..<side {
        for x in 0..<side {
            let dx = Double(x)-center, dy = center-Double(y)
            let d = distance(dx,dy)
            if d >= 1 { continue }
            if d <= -1 {
                reference[y*side+x] = 1
                continue
            }
            var samples = 0
            for v in 0..<8 {
                for u in 0..<8 where distance(dx+(Double(u)-3.5)/8,dy+(Double(v)-3.5)/8) <= 0 {
                    samples += 1
                }
            }
            reference[y*side+x] = Double(samples)/64
        }
    }
    return reference
}

func checkEdges(_ folder: URL) throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw MetalPreviewError.unavailable }
    let profile: MetalProfile = try CommandLine.arguments.count == 1 ? .builtin
        : JSONDecoder().decode(MetalProfile.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
    let renderer = try MetalRenderer(device: device, profile: profile, directory: folder)
    let shape = ModelShape(points:[0,0,0, 0,0,1, 1,0,1, 1,0,0],
                           colors:Array(repeating: [1,0.85,0.65], count:4).flatMap { $0 },
                           uv:[0,1, 0,0, 1,0, 1,1], normals:[0,1,0, 0,1,0, 0,1,0, 0,1,0],
                           faceLight:[1], indices:[0,1,2, 0,2,3])
    let mesh = MetalMesh(shapeID:"test", shape:shape, texture:"solid", cells:[0,0,0], emission:0,
                         marker:false, translucent:false)
    let scene = try MetalSceneBuffers.prepare(device:device, chunks:["cell":[mesh]], cached:[:], translucent:[])
    let side = 256
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm, width:side, height:side, mipmapped:false)
    desc.storageMode = .shared
    desc.usage = .renderTarget
    guard let texture = device.makeTexture(descriptor:desc) else { throw MetalPreviewError.memory }
    let projection = simd_float4x4(diagonal:[1.25,1.25,-0.025,1])
    let projectedSide = Double(projection.columns.0.x) * Double(side)/2
    let expectedArea = projectedSide * projectedSide
    var count = 0, minEdges = Int.max, maxEdges = 0
    var maxError = 0.0, maxMix = 0, maxOverflow = 0
    let styles = profile.isBuiltin ? [.studio, .bsl] : MetalLook.load(from: folder) + [.studio]
    for degrees: Float in [5,13,27,39,45,77] {
        let theta = degrees * .pi/180, c = cos(theta), s = sin(theta)
        let reference = referenceCoverage(side:side,halfWidth:projectedSide/2,c:Double(c),s:Double(s))
        var maxRatio = 0.0
        for style in styles {
            let camera = simd_float4x4(columns:([c,0,s,0],[s,0,-c,0],[0,1,0,0],[0.5,20,0.5,1]))
            let options = MetalOptions(minutes:780, exposure:1, shadows:false, style:style)
            let frame = MetalFrame(cameraTransform:camera, projection:projection, center:[0.5,0,0.5], radius:2,
                                   width:side, height:side, options:options, tilt:profile.sunPathRotation)
            func render(_ background: SIMD3<Float>?, redraw: Bool = false) throws -> [UInt8] {
                let cmd = try renderer.renderTexture(frame:frame, batches:scene.batches, lines:[], texture:texture,
                                                     redraw:redraw, background:background)
                cmd.commit()
                cmd.waitUntilCompleted()
                if let error = cmd.error { throw error }
                var pixels = [UInt8](repeating:0,count:side*side*4)
                texture.getBytes(&pixels,bytesPerRow:side*4,from:MTLRegionMake2D(0,0,side,side),mipmapLevel:0)
                return pixels
            }
            let sky = try render([-1,-1,-1], redraw:true)
            let white = try render([1,1,1]), black = try render(nil)
            var total = 0, edges = 0, rasterized = 0
            var binaryError = 0.0, aaError = 0.0
            for i in stride(from:0,to:sky.count,by:4) {
                precondition(black[i+3] == 255 && white[i+3] == 255)
                let alpha = Int(sky[i+3])
                total += alpha
                // Coverage always stays on the rasterized side of the half-pixel threshold.
                if alpha >= 128 { rasterized += 1 }
                if alpha != 0 && alpha != 255 { edges += 1 }
                let target = reference[i/4]
                let hard = target.rounded() - target
                let error = Double(alpha)/255 - target
                binaryError += hard * hard
                aaError += error * error
                // The transparent layer must be premultiplied. Compositing it
                // over white and black must reproduce the two opaque passes.
                for channel in i...(i+2) {
                    let color = Int(sky[channel])
                    maxOverflow = max(maxOverflow, color-alpha)
                    maxMix = max(maxMix,abs(Int(white[channel])-color-255+alpha),abs(Int(black[channel])-color))
                }
            }
            minEdges = min(minEdges,edges)
            maxEdges = max(maxEdges,edges)
            // At 45° an entire diagonal can land on one side of the pixel centers.
            // Bound the area change introduced by filtering independently of that bias.
            let area = Double(total) / 255
            let baselineError = abs(Double(rasterized) - expectedArea)
            precondition(abs(area - expectedArea) <= baselineError + 0.0001 * expectedArea)
            maxError = max(maxError, abs(area - Double(rasterized)) / expectedArea)
            maxRatio = max(maxRatio,aaError/binaryError)
            count += 3
        }
        print(degrees,"degrees, worst squared error ratio vs binary coverage",maxRatio)
        precondition(maxRatio < 0.85, "Silhouette coverage failed to improve on binary sampling")
    }
    precondition(minEdges > side && maxEdges < side*8, "Missing or excessively wide transition")
    precondition(maxError < 0.0001, "Edge filtering changed projected area")
    precondition(maxOverflow <= 1 && maxMix <= 2, "Premultiplication or background mismatch")
    print(device.name,"frames",count,"partial pixels per frame",minEdges,"to",maxEdges,"max relative area change",maxError,
          "max blend mismatch",maxMix,"premultiplied overflow",maxOverflow)
}

try checkEdges(URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "no-shader-resources", isDirectory:true))
