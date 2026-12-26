import Foundation
import MetalKit
import simd

// Exercise the same selection, persistence, uniforms and GPU passes as the inspector.
// The first input is a synthetic BSL palette with an exposure override.
@main struct ImportProbe {
    @MainActor static func main() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw MetalPreviewError.unavailable }
        let suite = "BuilderLightingTest-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = StudioModel()
        let lighting = CanvasLighting(model: model, defaults: prefs)
        precondition(lighting.useMetal && lighting.style.id == 22 && MetalProfile.active.isBuiltin)
        let renderer = try MetalRenderer(device: device, profile: .active, directory: Bundle.main.bundleURL)
        let shape = ModelShape(points: [0,0,0, 0,0,1, 1,0,1, 1,0,0],
            colors: Array(repeating: 0.83, count: 12), uv: [0,1, 0,0, 1,0, 1,1],
            normals: [0,1,0, 0,1,0, 0,1,0, 0,1,0], faceLight: [1], indices: [0,1,2, 0,2,3])
        let mesh = MetalMesh(shapeID: "test", shape: shape, texture: "tile", cells: [0,0,0],
                             emission: 0, marker: false, translucent: false)
        let scene = try MetalSceneBuffers.prepare(device: device, chunks: ["cell":[mesh]], cached: [:], translucent: [])
        let camera = simd_float4x4(columns: ([1,0,0,0], [0,0,-1,0], [0,1,0,0], [0.5,20,0.5,1]))
        let projection = simd_float4x4(diagonal: [1.5,1.5,-0.025,1])
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 96, height: 96, mipmapped: false)
        d.storageMode = .shared
        d.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: d) else { throw MetalPreviewError.memory }
        func pixel(_ source: CanvasLighting, at minutes: Int = 720) throws -> SIMD4<UInt8> {
            let options = source.metalOptions(minutes: minutes, weather: 0)
            let frame = MetalFrame(cameraTransform: camera, projection: projection, center: [0.5,0,0.5],
                                   radius: 3, width: 96, height: 96, options: options, tilt: renderer.profile.sunPathRotation)
            let command = try renderer.renderTexture(frame: frame, batches: scene.batches, lines: [], texture: target)
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            var color = SIMD4<UInt8>.zero
            target.getBytes(&color, bytesPerRow: 4, from: MTLRegionMake2D(48,48,1,1), mipmapLevel: 0)
            precondition(color.w == 255 && (color.x > 0 || color.y > 0 || color.z > 0))
            return color
        }
        let base = try pixel(lighting)
        let inputs = try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as! [Payload]
        var families = Set<Int>()
        for (i, payload) in inputs.enumerated() {
            try lighting.importLighting(payload, name: "Pack \(i)", sidecar: true, preferPreset: true)
            precondition(lighting.previewID == 100+i && lighting.enabled && lighting.useMetal)
            families.insert(lighting.style.id)
            let noon = try pixel(lighting)
            let midnight = try pixel(lighting, at: 0)
            precondition(noon != base && noon != midnight, "Missing pack or time response")
            if i == 0 {
                precondition(lighting.tuning[bsl:"EXPOSURE"] == -1)
                lighting.setInstance(false)
                let raw = try pixel(lighting)
                precondition(raw != noon && lighting.tuning[bsl:"EXPOSURE"] == 0)
                lighting.setInstance(true)
                lighting.setBSL("EXPOSURE", 1)
                let adjusted = try pixel(lighting)
                precondition(adjusted != noon)
                lighting.resetTuning()
                let reset = try pixel(lighting)
                precondition(reset == noon && lighting.tuning.isNeutral)
            }
            let restored = CanvasLighting(model: model, defaults: prefs)
            let again = try pixel(restored)
            precondition(restored.previewID == lighting.previewID && again == noon)
        }
        let saved = lighting.previewID
        do {
            try lighting.importLighting([:], name: "Invalid", sidecar: false, preferPreset: false)
            preconditionFailure("Malformed import replaced working pack")
        } catch { precondition(lighting.previewID == saved) }
        lighting.setPreview(0)
        precondition(!lighting.useMetal)
        lighting.setPreview(100)
        precondition(lighting.isBSL)
        lighting.removeSelection()
        precondition(lighting.previewID == 22 && !lighting.choices.contains { $0.0 == 100 })
        let final = try pixel(lighting)
        precondition(final == base)
        print(device.name, "Metal verified for", inputs.count, "imports, families", families.sorted(), "and built-in lighting")
    }
}
