import Foundation
import simd

typealias Cell = SIMD3<Int32>
let origin = Cell.zero, probe = Cell(3, 0, 0)
let up = SIMD3<Float>(0, 1, 0), east = SIMD3<Float>(1, 0, 0)

func check(_ cells: [Cell: UInt8], _ cell: Cell, _ face: SIMD3<Float>, block: Float, sky: Float) {
    let light = MetalLightMap(cells: cells).sample(at: cell, face: face) * 16 - 0.5
    precondition(light == SIMD2(block, sky), "Unexpected light at \(cell), face \(face): \(light)")
}

check([:], origin, up, block: 0, sky: 15)
check([origin: 15, probe: 0], origin, east, block: 15, sky: 15)
check([origin: 15, probe: 0], probe, -east, block: 13, sky: 15)
check([origin: 15, probe: 0], probe, SIMD3(-0.92, 0, 0.05), block: 13, sky: 15)
check([origin: 15, Cell(1, 0, 0): 0, probe: 0], probe, -east, block: 11, sky: 15)
check([origin: 0, Cell(0, 2, 0): 0], origin, up, block: 0, sky: 14)
var sealed: [Cell: UInt8] = [origin: 15]
for axis in 0..<3 {
    for offset: Int32 in [-1, 1] {
        var wall = Cell(2, 0, 0)
        wall[axis] += offset
        sealed[wall] = 0
    }
}
check(sealed, probe, -east, block: 0, sky: 0)
let distant = Cell(repeating: 1_000_000)
check([Cell.zero &- distant: 15, distant: 0], distant, east, block: 0, sky: 15)

let center = SIMD3<Float>(4.5, 3, 2.5)
let lamp = SIMD4<Float>(4, 4, 3, 1)
func frame(_ minutes: Int, _ camera: SIMD3<Float>) -> MetalFrame {
    var transform = matrix_identity_float4x4
    transform.columns.3 = SIMD4(camera, 1)
    return MetalFrame(cameraTransform: transform, projection: matrix_identity_float4x4,
                      center: center, radius: 6, width: 1440, height: 900,
                      options: MetalOptions(minutes: minutes, exposure: 1, shadows: true), tilt: -40)
}
for minute in stride(from: 0, to: 1440, by: 15) {
    let a = frame(minute, [14, 10, 17])
    let b = frame(minute, [-17, 12, 9])
    precondition(a == frame(minute, a.camera) && a != b)
    let lightSpace = a.shadowProjection * (a.shadowView * lamp)
    let receiver = b.shadowProjection * (b.shadowRelative * (lamp - SIMD4(b.camera, 0)))
    precondition(simd_distance(lightSpace, receiver) < 0.00001)
    precondition(all(abs(lightSpace) .<= SIMD4<Float>(repeating: 1)))
}
print("Light propagation, occlusion, frame reuse and 96 day/night camera cases passed")
