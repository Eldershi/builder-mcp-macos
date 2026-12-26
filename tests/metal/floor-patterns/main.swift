import Foundation
import simd

let stone = "minecraft:stone", plank = "minecraft:oak_planks"
let tile = FloorPattern(cells: [stone, plank, plank, stone])!
precondition(FloorPattern(cells: []) == nil)
precondition(FloorPattern(cells: [stone, stone]) == nil)
precondition(FloorPattern(cells: Array(repeating: stone, count: 81)) == nil)
precondition(FloorPattern(cells: [""]) == nil)
precondition(tile.resized(to: 1).cells == [stone])
precondition(tile.resized(to: 3).cells == [stone, plank, stone, plank, stone, plank, stone, plank, stone])
var painted = FloorPattern(stone, side: 5)
painted.paint(0, with: plank)
painted.rotate()
precondition(painted.cells[4] == plank && painted.cells[0] == stone)
for _ in 0..<3 { painted.rotate() }
precondition(painted.cells[0] == plank && painted.cells.dropFirst().allSatisfy { $0 == stone })
precondition(FloorPattern(cells: painted.cells) == painted)

var stroke = FloorPattern(stone, side: 8)
stroke.paint(63, with: plank, from: 0)
precondition(stroke.cells.indices.allSatisfy { (stroke.cells[$0] == plank) == ($0 % 9 == 0) })
stroke.paint(56, with: plank, from: 63)
precondition(stroke.cells.suffix(8).allSatisfy { $0 == plank })

let view = simd_float4x4(diagonal: [0.1, 0.1, -0.025, 1])
func viewOf(_ patch: FloorPatch, size: Int, target: Float = 0) -> FloorLayout {
    FloorLayout(patch: patch, size: size, eye: [0,20,0], target: [target,0,-target],
                origin: [0,0,0], base: 0, projection: view)
}

let texture = CanvasFloor.checkerboard.texturePNG()!
let cubes = FloorPatch.cubes(texture: texture)
let original = viewOf(cubes, size: 0)
precondition(cubes.span == 4 && cubes.ranges == Array(stride(from: 0, through: 2 * cubes.maxRadius, by: 8)))
precondition(original.radius == 24 && original.distant != nil)
for n in FloorPattern.sides {
    let recipe = tile.resized(to: n)
    precondition(recipe.side == n && recipe.cells.count == n * n)
    let span = n == 1 ? 4 : n
    let flat = FloorPatch(parts: [], textures: [:], distantTop: texture, span: span)
    let relief = FloorPatch(parts: [], textures: [:], distantTop: nil, span: span)
    precondition(flat.ranges.count == 1 + flat.maxRadius / span && flat.ranges.allSatisfy { $0 % (span * 2) == 0 })
    if n == 3 { precondition(flat.ranges[1] == 6 && flat.ranges.contains(30)) }
    for width in flat.ranges.dropFirst() {
        let layout = viewOf(flat, size: width)
        precondition(layout.distant == nil && layout.radius * 2 == width)
        let count = width / span
        precondition(layout.cells("", local: false).count == 3 * count * count)
        for edge in ["west", "east", "north", "south"] {
            precondition(layout.cells(edge, local: true).count == 3 * count)
        }
    }
    for position: Float in [-131.5, -10, 0, 1.2, 24, 52, 1042] {
        let layout = viewOf(flat, size: 0, target: position)
        precondition(layout.radius % span == 0 && Int(layout.anchor.x) % span == 0 && Int(layout.anchor.z) % span == 0)
        precondition(layout.cells("west", local: false).isEmpty)
        let plane = layout.distant!
        precondition(plane.opening == Float(layout.radius) && plane.span == span)
        let shape = plane.shape
        for i in 0..<(shape.points.count/3) {
            let x = shape.points[3*i], z = shape.points[3*i+2]
            precondition(abs(shape.uv[2*i] * Float(span) - x) < 0.002)
            precondition(abs((1 - shape.uv[2*i+1]) * Float(span) - z) < 0.002)
        }
        let short = viewOf(relief, size: 0, target: position)
        precondition(short.distant == nil && !short.cells("east", local: true).isEmpty)
    }
}
print("1×1 to 8×8 recipes, rotation, resizing, anchors, finite rims and far-field UVs passed")
