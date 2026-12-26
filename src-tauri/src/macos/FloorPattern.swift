import Foundation

/// Row-major X/Z block IDs. Only the recipe is stored; textures come from
/// the active resource packs each time they load.
struct FloorPattern: Equatable, Hashable {
    static let sides = 1...8
    let side: Int
    private(set) var cells: [String]

    init?(cells: [String]) {
        guard let side = Self.sides.first(where: { $0 * $0 == cells.count }),
              cells.allSatisfy({ !$0.isEmpty && $0.contains(":") }) else { return nil }
        self.side = side
        self.cells = cells
    }
    init(_ block: String, side: Int = 1) {
        self.side = min(Self.sides.upperBound, max(Self.sides.lowerBound, side))
        self.cells = Array(repeating: block, count: self.side * self.side)
    }
    var label: String { "\(side) × \(side)" }
    func resized(to width: Int) -> Self {
        var next = Self(cells[0], side: width)
        for index in next.cells.indices {
            let x = (index % next.side) % side, z = (index / next.side) % side
            next.cells[index] = cells[z * side + x]
        }
        return next
    }
    mutating func paint(_ index: Int, with block: String, from start: Int? = nil) {
        guard cells.indices.contains(index) else { return }
        cells[index] = block
        guard let start, cells.indices.contains(start) else { return }
        // Mouse events may skip cells during a fast drag.
        let x = start % side, z = start / side
        let dx = index % side - x, dz = index / side - z
        let steps = max(abs(dx), abs(dz))
        for step in 0..<steps {
            let t = Double(step) / Double(steps)
            let column = x + Int((t * Double(dx)).rounded())
            let row = z + Int((t * Double(dz)).rounded())
            cells[row * side + column] = block
        }
    }
    mutating func rotate() {
        let old = cells
        for i in cells.indices {
            cells[i] = old[(side - 1 - (i % side)) * side + (i / side)]
        }
    }
}
