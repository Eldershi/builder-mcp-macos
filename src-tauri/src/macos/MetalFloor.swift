import AppKit
import simd

enum CanvasFloor: String, CaseIterable, Sendable {
    case none, checkerboard, grass, stoneBricks, oak

    static let textureID = "builder:preview_floor"
    static let tileWidth = 4

    var title: String {
        switch self {
        case .none: return "无地板"
        case .checkerboard: return "灰白棋盘"
        case .grass: return "草地"
        case .stoneBricks: return "石砖"
        case .oak: return "橡木板"
        }
    }

    /// Four blocks per repeat, at 16 pixels per block. Texture synthesis is
    /// independent of the active pack and does not add items to the block library.
    func texturePNG() -> Data? {
        let size = Self.tileWidth * 16
        guard self != .none, let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32
        ), let data = image.bitmapData else { return nil }
        for y in 0..<size {
            for x in 0..<size {
                let rgb = pixel(x: x, y: y)
                let i = (y * size + x) * 4
                data[i] = UInt8(clamping: rgb.x)
                data[i + 1] = UInt8(clamping: rgb.y)
                data[i + 2] = UInt8(clamping: rgb.z)
                data[i + 3] = 255
            }
        }
        return image.representation(using: .png, properties: [:])
    }

    private func pixel(x: Int, y: Int) -> SIMD3<Int> {
        func variation(_ u: Int, _ v: Int, _ range: Int) -> Int {
            var bits = UInt32(truncatingIfNeeded: u &* 73856093 ^ v &* 19349663)
            bits = (bits ^ (bits >> 16)) &* 0x7feb352d
            bits = (bits ^ (bits >> 15)) &* 0x846ca68b
            return Int((bits ^ (bits >> 16)) % UInt32(2 * range + 1)) - range
        }
        let tint: SIMD3<Int>
        let light: Int
        switch self {
        case .none: return .zero
        case .checkerboard:
            tint = ((x/16 + y/16) % 2 == 0) ? [224, 224, 219] : [186, 188, 187]
            light = variation(x, y, 2)
        case .grass:
            tint = [112, 156, 69]
            light = variation(x, y, 14) + variation(x/2, y/2, 10) + variation(x/4, y/4, 6)
        case .stoneBricks:
            let row = y / 8
            let u = (x + (row % 2) * 8) % 64
            let border = u % 16 == 15 || y % 8 == 7
            let bevel = u % 16 == 0 || y % 8 == 0
            tint = [137, 136, 132]
            light = (border ? -40 : (bevel ? 13 : 0)) + variation(u/16, row, 9) + variation(x, y, 8)
        case .oak:
            let row = y / 4
            let u = (x + 8 * (row % 4)) % 64
            let seam = y % 4 == 3 || u % 32 == 31
            tint = [184, 139, 84]
            light = (seam ? -37 : 0) + variation(u/32, row, 7) + variation(u/4, y, 11) + variation(x, y, 5)
        }
        return tint &+ SIMD3(repeating: light)
    }
}

struct FloorPart {
    var shape: ModelShape
    let texture: String
    let edge: String
    let emission: UInt8
    let translucent: Bool
    let doubleSided: Bool
}

/// A repeat contains a square grid of real block models. Separate perimeter faces close
/// the exposed edges of a finite patch without duplicating its shared faces.
struct FloorPatch {
    let parts: [FloorPart]
    let textures: [String: Data]
    let distantTop: Data?
    static let prefix = "builder:floor/"
    let maxRadius: Int
    let span: Int

    var ranges: [Int] {
        let step = 2 * span
        return [0] + Array(stride(from: step, through: 2 * maxRadius, by: step))
    }

    init(parts: [FloorPart], textures: [String: Data], distantTop: Data?, span: Int = 4) {
        self.span = span
        self.parts = parts
        self.textures = textures
        self.distantTop = distantTop
        // Bound vertex expansion in the non-instanced SceneKit view.
        let count = parts.reduce(0) { $0 + $1.shape.points.count / 3 }
        let budget = Int(sqrt(280_000 / Double(max(1, count)))) / 2
        maxRadius = min(48 / span, max(1, budget)) * span
    }

    static func cubes(texture: Data) -> Self {
        let key = prefix + "tiles"
        var parts = [FloorPart]()
        for edge in ["", "west", "east", "north", "south"] {
            var shape = ModelShape(points: [], colors: [], uv: [], normals: [], faceLight: [], indices: [])
            func quad(_ corners: [SIMD3<Float>], _ n: SIMD3<Float>, _ u: Float, _ v: Float, _ light: Float) {
                let start = UInt32(shape.points.count / 3)
                for c in corners {
                    shape.points += [c.x, c.y, c.z]
                    shape.normals += [n.x, n.y, n.z]
                    shape.colors += [light, light, light]
                }
                shape.uv += [u,v, u,v-0.25, u+0.25,v-0.25, u+0.25,v]
                shape.indices += [start,start+1,start+2, start,start+2,start+3]
                shape.faceLight.append(light)
            }
            for i in 0..<4 {
                for j in 0..<4 {
                    let x = Float(i), z = Float(j), u = x / 4, v = 1 - z / 4
                    let a = SIMD3<Float>(x,1,z), b = SIMD3<Float>(x,1,z+1)
                    let c = SIMD3<Float>(x+1,1,z+1), d = SIMD3<Float>(x+1,1,z)
                    let down = SIMD3<Float>(0,1,0)
                    switch edge {
                    case "":
                        quad([a,b,c,d], down, u,v,1)
                        quad([b-down,a-down,d-down,c-down], -down, u,v,0.5)
                    case "west" where i == 0: quad([a,a-down,b-down,b], [-1,0,0], u,v,0.6)
                    case "east" where i == 3: quad([c,c-down,d-down,d], [1,0,0], u,v,0.6)
                    case "north" where j == 0: quad([d,d-down,a-down,a], [0,0,-1], u,v,0.8)
                    case "south" where j == 3: quad([b,b-down,c-down,c], [0,0,1], u,v,0.8)
                    default: break
                    }
                }
            }
            parts.append(FloorPart(shape: shape, texture: key, edge: edge, emission: 0,
                                   translucent: false, doubleSided: false))
        }
        return Self(parts: parts, textures: [key: texture], distantTop: texture)
    }
}

struct FloorLayout: Equatable {
    let anchor: SIMD3<Int32>
    let radius: Int
    let span: Int
    let distant: PreviewFloorPlane?

    init(patch: FloorPatch, size: Int, eye: SIMD3<Float>, target: SIMD3<Float>,
         origin: SIMD3<Float>, base: Float, projection: simd_float4x4) {
        let auto = size == 0
        let center = auto ? target : origin
        span = patch.span
        func snapped(_ x: Float) -> Int32 {
            auto ? Int32((x / Float(patch.span)).rounded()) * Int32(patch.span) : Int32(x.rounded())
        }
        anchor = SIMD3(snapped(center.x), Int32(base) - 1, snapped(center.z))
        let desiredRadius = auto ? (patch.distantTop == nil ? 48 : 24) : size / 2
        radius = min(patch.maxRadius, max(1, desiredRadius / span) * span)
        distant = auto && patch.distantTop != nil ? PreviewFloorPlane(
            eye: eye, target: target, base: base, projection: projection,
            opening: Float(radius), anchor: anchor, span: span) : nil
    }

    func cells(_ edge: String, local: Bool) -> [Int32] {
        if !edge.isEmpty && distant != nil { return [] }
        let start = local ? SIMD3<Int32>.zero : anchor
        var cells = [Int32]()
        for z in stride(from: -radius, to: radius, by: span) {
            for x in stride(from: -radius, to: radius, by: span) {
                switch edge {
                case "west" where x != -radius, "east" where x != radius - span,
                     "north" where z != -radius, "south" where z != radius - span: continue
                default: cells += [start.x + Int32(x), start.y, start.z + Int32(z)]
                }
            }
        }
        return cells
    }
}

/// The distant surface surrounds the model patch. The centre is physically
/// empty, so the two meshes never overlap or fight in the depth buffer.
struct PreviewFloorPlane: Equatable {
    let center: SIMD3<Float>
    let radius: Float
    let opening: Float
    let span: Int

    init?(eye: SIMD3<Float>, target: SIMD3<Float>, base: Float, projection: simd_float4x4,
          opening: Float = 0, anchor: SIMD3<Int32>? = nil, span: Int = 4) {
        guard eye.y > base else { return nil }
        let perspective = projection.columns.3.w == 0
        let distance = simd_distance(eye, target)
        let halfWidth = (perspective ? distance : 1) / max(0.0001, abs(projection.columns.0.x))
        let extent = max(64, 6 * distance, 6 * halfWidth)
        radius = exp2(ceil(log2(extent)))
        let snap = radius / 4
        center = SIMD3(anchor.map { Float($0.x) } ?? (target.x / snap).rounded() * snap, base - 0.002,
                       anchor.map { Float($0.z) } ?? (target.z / snap).rounded() * snap)
        self.opening = opening
        self.span = span
    }
    var shape: ModelShape {
        let r = radius, h = opening
        var s = ModelShape(points: [], colors: [], uv: [], normals: [], faceLight: [], indices: [])
        func quad(_ x: Float, _ z: Float, _ a: Float, _ b: Float) {
            let k = UInt32(s.points.count / 3)
            for (u,v) in [(x,z),(x,b),(a,b),(a,z)] {
                s.points += [u,0,v]
                s.colors += [1,1,1]
                s.uv += [u / Float(span), 1 - v / Float(span)]
                s.normals += [0,1,0]
            }
            s.indices += [k,k+1,k+2, k,k+2,k+3]
            s.faceLight.append(1)
        }
        if h == 0 { quad(-r,-r,r,r) }
        else {
            quad(-r,-r,r,-h); quad(-r,h,r,r)
            quad(-r,-h,-h,h); quad(h,-h,r,h)
        }
        return s
    }
}
