import Metal
import simd
import Foundation

struct ModelShape: Sendable {
    var points: [Float], colors: [Float], uv: [Float], normals: [Float], faceLight: [Float], indices: [UInt32]
}

struct MetalMesh: Sendable {
    let shapeID: String
    let shape: ModelShape
    let texture: String
    let cells: [Int32]
    let emission: UInt8
    let marker: Bool
    let translucent: Bool

    func forEachCell(_ visit: (SIMD3<Int32>) -> Void) {
        for offset in stride(from: 0, to: cells.count - cells.count % 3, by: 3) {
            visit(SIMD3(cells[offset], cells[offset + 1], cells[offset + 2]))
        }
    }
}

struct MetalGeometry {
    let vertices: MTLBuffer
    let indices: MTLBuffer
    let indexCount: Int

    // Keep the editor's UVs, face tint and element rotations. BSL supplies its own shading.
    init?(device: MTLDevice, shape: ModelShape, emission: UInt8) {
        let count = shape.points.count / 3
        guard count > 0, count % 4 == 0, shape.normals.count == count * 3,
              shape.colors.count == count * 3, shape.uv.count == count * 2,
              !shape.indices.isEmpty, shape.indices.allSatisfy({ $0 < UInt32(count) }) else { return nil }
        var data = [SIMD4<Float>]()
        data.reserveCapacity(count * 8)
        func point(_ i: Int) -> SIMD3<Float> {
            SIMD3(shape.points[3*i], shape.points[3*i+1], shape.points[3*i+2])
        }
        func uv(_ i: Int) -> SIMD2<Float> { SIMD2(shape.uv[2*i], 1 - shape.uv[2*i+1]) }
        for start in stride(from: 0, to: count, by: 4) {
            let right = point(start+3) - point(start)
            let down = point(start+1) - point(start)
            let du = uv(start+3) - uv(start)
            let dv = uv(start+1) - uv(start)
            let tangent = right * dv.y - down * du.y
            let sign: Float = du.x * dv.y < du.y * dv.x ? -1 : 1
            let axis = simd_length_squared(tangent) > 1e-10 ? simd_normalize(tangent) * sign : simd_normalize(right)
            let mid = (uv(start) + uv(start+2)) * 0.5
            let shade = max(0.01, start / 4 < shape.faceLight.count ? shape.faceLight[start/4] : 1)
            for i in start..<(start+4) {
                data.append(SIMD4(point(i), 1))
                data.append(SIMD4(shape.normals[3*i], shape.normals[3*i+1], shape.normals[3*i+2], 0))
                data.append(SIMD4(uv(i).x, uv(i).y, 0, 1))
                data.append(.zero)
                data.append(SIMD4(shape.colors[3*i]/shade, shape.colors[3*i+1]/shade, shape.colors[3*i+2]/shade, 1))
                data.append(SIMD4(emission > 0 ? 15119 : 1, 0, 0, 0))
                data.append(SIMD4(mid.x, mid.y, 0, 1))
                data.append(SIMD4(axis, sign))
            }
        }
        guard let vertexBuffer = device.buffer(for: data), let indexBuffer = device.buffer(for: shape.indices) else { return nil }
        vertices = vertexBuffer
        indices = indexBuffer
        indexCount = shape.indices.count
    }
}

extension MTLDevice {
    func buffer<T>(for data: [T]) -> MTLBuffer? {
        data.withUnsafeBytes { bytes in
            guard !bytes.isEmpty, let start = bytes.baseAddress else { return nil }
            return makeBuffer(bytes: start, length: bytes.count, options: .storageModeShared)
        }
    }
}

struct MetalBatch {
    let geometry: MetalGeometry
    let instances: MTLBuffer
    let count: Int
    let texture: String
    let marker: Bool
    let translucent: Bool
    let center: SIMD3<Float>

    var isFloor = false

    static func floor(device: MTLDevice, plane: PreviewFloorPlane) throws -> Self {
        // The ground receives the same sunlight and shadow map as upward-facing
        // blocks. Keep it outside the occupancy map and the editable chunk data.
        let sky = SIMD4<Float>(0, 0, 0.5 / 16, 15.5 / 16)
        let cells: [SIMD4<Float>] = [SIMD4(plane.center, 1), .zero, sky, .zero]
        guard let geometry = MetalGeometry(device: device, shape: plane.shape, emission: 0),
              let instances = device.buffer(for: cells) else { throw MetalPreviewError.memory }
        return Self(geometry: geometry, instances: instances, count: 1,
                    texture: CanvasFloor.textureID, marker: false, translucent: false,
                    center: plane.center, isFloor: true)
    }
}

// The floor has a separate lifetime from the document. One geometry buffer
// describes a complete 4 x 4 tile or a boundary piece. Moving its anchors
// replaces just the instance stream, never the document or its light map.
struct MetalFloorBuffers {
    private var geometry = [String: MetalGeometry]()
    private(set) var batches = [MetalBatch]()

    mutating func update(device: MTLDevice, meshes: [MetalMesh], plane: PreviewFloorPlane?) throws {
        var next = Self()
        if let plane {
            next.batches.append(try MetalBatch.floor(device: device, plane: plane))
        }
        for mesh in meshes where !mesh.cells.isEmpty {
            let key = mesh.shapeID + "/" + String(mesh.emission)
            guard let model = next.geometry[key] ?? geometry[key] ??
                MetalGeometry(device: device, shape: mesh.shape, emission: mesh.emission) else {
                throw MetalPreviewError.geometry
            }
            next.geometry[key] = model
            let light = (Float(min(15, mesh.emission)) + 0.5) / 16
            let side = SIMD4<Float>(light, 14.5 / 16, light, 14.5 / 16)
            let vertical = SIMD4<Float>(light, 0.5 / 16, light, 15.5 / 16)
            var data = [SIMD4<Float>]()
            var center = SIMD3<Float>.zero
            data.reserveCapacity(4 * (mesh.cells.count / 3))
            mesh.forEachCell { cell in
                let position = SIMD3<Float>(cell) - SIMD3(0, 0.002, 0)
                center += position
                data.append(SIMD4(position, mesh.marker ? -1 : 1))
                data.append(side)
                data.append(vertical)
                data.append(side)
            }
            guard let instances = device.buffer(for: data) else { throw MetalPreviewError.memory }
            let count = data.count / 4
            next.batches.append(MetalBatch(geometry: model, instances: instances, count: count,
                texture: mesh.texture, marker: mesh.marker, translucent: mesh.translucent,
                center: center / Float(count), isFloor: true))
        }
        self = next
    }
}

struct MetalSceneBuffers {
    var geometry = [String: MetalGeometry]()
    var batches = [MetalBatch]()

    // Reuse model buffers across document edits. Camera, lighting and texture changes
    // do not enter this path. The sparse light volume is built on a worker thread.
    static func prepare(device: MTLDevice, chunks: [String: [MetalMesh]],
                        cached: [String: MetalGeometry], translucent: Set<String>) throws -> Self {
        var result = Self()
        var cells = [SIMD3<Int32>: UInt8]()
        for chunk in chunks.values {
            for mesh in chunk where !mesh.marker && ((!mesh.translucent && !translucent.contains(mesh.texture)) || mesh.emission > 0) {
                mesh.forEachCell { cell in
                    cells[cell] = max(mesh.emission, cells[cell] ?? 0)
                }
            }
        }
        let lighting = MetalLightMap(cells: cells)
        for chunk in chunks.values {
            for mesh in chunk where !mesh.cells.isEmpty {
                let key = mesh.shapeID + "/" + String(mesh.emission)
                guard let geometry = result.geometry[key] ?? cached[key] ??
                    MetalGeometry(device: device, shape: mesh.shape, emission: mesh.emission) else {
                    throw MetalPreviewError.geometry
                }
                result.geometry[key] = geometry
                var instances = [SIMD4<Float>]()
                var center = SIMD3<Float>.zero
                instances.reserveCapacity(4 * (mesh.cells.count / 3))
                mesh.forEachCell { cell in
                    let position = SIMD3<Float>(cell)
                    center += position
                    instances.append(SIMD4(position, mesh.marker ? -1 : 1))
                    for axis: SIMD3<Float> in [SIMD3(1,0,0), SIMD3(0,1,0), SIMD3(0,0,1)] {
                        let a = lighting.sample(at: cell, face: -axis)
                        let b = lighting.sample(at: cell, face: axis)
                        instances.append(SIMD4(a.x, a.y, b.x, b.y))
                    }
                }
                guard let buffer = device.buffer(for: instances) else { throw MetalPreviewError.geometry }
                let count = instances.count / 4
                result.batches.append(MetalBatch(geometry: geometry, instances: buffer, count: count,
                    texture: mesh.texture, marker: mesh.marker, translucent: mesh.translucent || translucent.contains(mesh.texture),
                    center: center / Float(count)))
            }
        }
        return result
    }
}
