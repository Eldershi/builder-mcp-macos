import Foundation
import MetalKit
import simd

// Wait only in this command-line probe. The editor presents and samples asynchronously.
final class Capture: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var result: LightHistogram?
    func sample(_ renderer: MetalRenderer, _ frame: MetalFrame) -> LightHistogram {
        renderer.sampleHistogram(frame: frame) { [self] value in
            result = value
            done.signal()
        }
        precondition(done.wait(timeout: .now() + 8) == .success)
        return result!
    }
}

func check(_ folder: URL) throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw MetalPreviewError.unavailable }
    let profile: MetalProfile = try CommandLine.arguments.count == 1 ? .builtin
        : JSONDecoder().decode(MetalProfile.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
    let renderer = try MetalRenderer(device: device, profile: profile, directory: folder)
    try renderer.updateTextures(["test": CanvasFloor.checkerboard.texturePNG()!], reset: true)
    let shape = ModelShape(points: [0,0,0, 0,0,1, 1,0,1, 1,0,0],
                           colors: Array(repeating: [1,0.75,0.4], count: 4).flatMap { $0 },
                           uv: [0,1, 0,0, 1,0, 1,1], normals: [0,1,0, 0,1,0, 0,1,0, 0,1,0],
                           faceLight: [1], indices: [0,1,2, 0,2,3])
    let mesh = MetalMesh(shapeID: "test", shape: shape, texture: "test", cells: [0,0,0], emission: 6,
                         marker: false, translucent: false)
    let scene = try MetalSceneBuffers.prepare(device: device, chunks: ["cell":[mesh]], cached: [:], translucent: [])
    var floor = MetalFloorBuffers()
    try floor.update(device: device, meshes:[mesh], plane:nil)
    let camera = simd_float4x4(columns: ([1,0,0,0], [0,0,-1,0], [0,1,0,0], [0.5,20,0.5,1]))
    let projection = simd_float4x4(diagonal:[1.5, 1.5, -0.025, 1])
    let guide = MetalGuide(points:[[-1,1,0.5],[2,1,0.5]],color:[1,0,1,1])
    var captures = 0
    for (w,h) in [(201,119), (513,815)] {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm, width:w,height:h,mipmapped:false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        guard let texture = device.makeTexture(descriptor:desc) else { throw MetalPreviewError.memory }
        let styles = profile.isBuiltin ? [.studio, .bsl] : MetalLook.load(from: folder) + [.studio]
        for style in styles {
            func capture(_ values: MetalAdjustments, _ batches:[MetalBatch], ground:[MetalBatch] = [], overlay:Bool = false,
                         redraw:Bool = true) throws -> LightHistogram {
                let options = MetalOptions(minutes:820, exposure:1, shadows:false, style:style, adjustments:values)
                let frame = MetalFrame(cameraTransform:camera, projection:projection, center:[0.5,0,0.5], radius:3,
                                       width:w, height:h, options:options, tilt:profile.sunPathRotation)
                let cmd = try renderer.renderTexture(frame:frame, batches:batches, lines:overlay ? [guide] : [],
                    texture:texture, redraw:redraw, background:overlay ? [0.8,0.6,0.1] : [-1,-1,-1], floor:ground)
                cmd.commit()
                let stats = Capture().sample(renderer, frame)
                precondition(cmd.status == .completed)
                if !overlay && w <= 224 && h <= 224 {
                    var bgra = [UInt8](repeating:0, count:w*h*4)
                    texture.getBytes(&bgra, bytesPerRow:4*w, from:MTLRegionMake2D(0,0,w,h), mipmapLevel:0)
                    var expected = Array(repeating:[Int](repeating:0,count:256),count:3)
                    for i in stride(from:0,to:bgra.count,by:4) where bgra[i+3] == 255 {
                        for c in 0...2 { expected[c][Int(bgra[i+c])] += 1 }
                    }
                    precondition(expected == [stats.blue,stats.green,stats.red],"Display colors and histogram disagree")
                }
                for channel in [stats.red,stats.green,stats.blue,stats.luminance] {
                    precondition(channel.count == 256 && channel.reduce(0,+) == stats.count)
                }
                precondition(stats.percentile(0) <= stats.percentile(0.5) && stats.percentile(0.5) <= stats.percentile(1))
                captures += 1
                return stats
            }
            let original = try capture(.init(),scene.batches)
            precondition(original.count > 3000 && original.count < min(w*h,224*224))
            let overlay = try capture(.init(),scene.batches,overlay:true,redraw:false)
            precondition(original == overlay, "Background or guides contaminated sample")
            let adjusted = try capture(.init(red:0),scene.batches,redraw:false)
            precondition(adjusted.red[0] == original.count && adjusted != original)
            let ground = try capture(.init(),[],ground:floor.batches)
            precondition(ground.count == original.count)
            let empty = try capture(.init(),[],overlay:true)
            precondition(empty.count == 0 && empty.percentile(0.5) == 0)
        }
    }
    print(device.name,captures,"histograms with real Metal passes verified")
}

try check(URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "no-shader-resources", isDirectory:true))
