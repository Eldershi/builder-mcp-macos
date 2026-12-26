import simd

/// Per-cell lighting for the opaque BSL pass. Only occupied cells and lit air are stored.
struct MetalLightMap: Sendable {
    private typealias Cell = SIMD3<Int32>
    private static let horizontal: [Cell] = [
        Cell(1, 0, 0), Cell(-1, 0, 0), Cell(0, 0, 1), Cell(0, 0, -1)
    ]
    private static let neighbors = horizontal + [Cell(0, 1, 0), Cell(0, -1, 0)]

    private let cells: [Cell: UInt8]
    private let roofs: [SIMD2<Int32>: Int32]
    private let litAir: [Cell: UInt8]

    init(cells: [SIMD3<Int32>: UInt8]) {
        self.cells = cells
        var roofs = [SIMD2<Int32>: Int32]()
        var levels = Array(repeating: [Cell](), count: 16)
        var low = Cell(repeating: .max)
        var high = Cell(repeating: .min)
        for (cell, emission) in cells {
            let column = SIMD2(cell.x, cell.z)
            roofs[column] = max(roofs[column] ?? .min, cell.y)
            low = simd_min(low, cell)
            high = simd_max(high, cell)
            if emission > 0 { levels[Int(min(15, emission))].append(cell) }
        }
        self.roofs = roofs

        // Light can go around an edge in the one-cell air margin surrounding the model.
        low &-= 1
        high &+= 1
        var air = [Cell: UInt8]()
        // Process whole brightness levels, so even a sparse field of thousands of lamps
        // gets a consistent radius independent of dictionary iteration order.
        for level in stride(from: 15, through: 2, by: -1) {
            let next = UInt8(level - 1)
            for cell in levels[level] {
                for step in Self.neighbors {
                    let neighbor = cell &+ step
                    guard all(neighbor .>= low), all(neighbor .<= high),
                          cells[neighbor] == nil, air[neighbor] == nil else { continue }
                    air[neighbor] = next
                    levels[level - 1].append(neighbor)
                }
            }
            levels[level] = []
            if air.count >= 262_144 { break }
        }
        litAir = air
    }

    private func skyLight(at point: Cell) -> UInt8 {
        if point.y > (roofs[SIMD2(point.x, point.z)] ?? .min) { return 15 }
        // Approximate indirect sky under a roof using the nearest open side. Limit the
        // search to five cells per direction so a deep floor has fixed sampling cost.
        var best: UInt8 = 0
        for step in Self.horizontal {
            var sample = point
            for brightness in stride(from: UInt8(14), through: 2, by: -3) {
                if brightness <= best { break }
                sample &+= step
                if sample.y > (roofs[SIMD2(sample.x, sample.z)] ?? .min) {
                    best = brightness
                    break
                }
                if cells[sample] != nil { break }
            }
        }
        return best
    }

    func sample(at cell: SIMD3<Int32>, face: SIMD3<Float>) -> SIMD2<Float> {
        let normal = abs(face)
        let axis = normal.x >= normal.y && normal.x >= normal.z ? 0 : (normal.y >= normal.z ? 1 : 2)
        var neighbor = cell
        neighbor[axis] &+= face[axis] < 0 ? -1 : 1
        let ownLight = cells[cell] ?? 0
        let solid = cells[neighbor]
        let block = min(15, max(ownLight, solid ?? litAir[neighbor] ?? 0))
        let sky = solid == nil ? skyLight(at: neighbor) : 0
        return (SIMD2(Float(block), Float(sky)) + 0.5) / 16
    }
}
