import Foundation
import simd

struct MetalStage: Decodable {
    let size: Int
    let offsets: [String: Int]
    let textures: [String: Int]
    let controls: [String: Float]?
}

struct MetalProfile: Decodable {
    let packName: String
    let stages: [String: MetalStage]
    let shadowMapResolution: Int
    let sunPathRotation: Float

    var bslDefaults: [String: Float] {
        stages.values.reduce(into: [:]) { defaults, stage in
            if let controls = stage.controls { defaults.merge(controls) { existing, _ in existing } }
        }
    }

    // A missing local conversion must never disable the native Metal renderer.
    static let builtin = MetalProfile(packName: "Builder Metal", stages: [:],
                                       shadowMapResolution: 2048, sunPathRotation: -28)
    var isBuiltin: Bool { stages.isEmpty }
    static var active: MetalProfile { bundled ?? .builtin }

    static let directory = Bundle.main.resourceURL?.appendingPathComponent("Metal-BSL")
    static let bundled: MetalProfile? = {
        guard let url = directory?.appendingPathComponent("manifest.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MetalProfile.self, from: data)
    }()
}

struct MetalLook: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let name, version, detail: String
    let tilt: Float
    let colors: [[Float]]?

    static let bsl = MetalLook(id: 3, name: "BSL", version: "10.1.8", detail: "地形、投影、泛光与色调映射", tilt: -40, colors: nil)
    static let studio = MetalLook(id: 22, name: "Builder Metal", version: "", detail: "实时光影", tilt: -28, colors: [
        [1.36, 1.29, 1.14, 0], [1.22, 0.78, 0.50, 0], [1.36, 0.64, 0.32, 0], [0.12, 0.17, 0.28, 0],
        [0.51, 0.61, 0.74, 0], [0.51, 0.41, 0.42, 0], [0.06, 0.10, 0.19, 0], [1, 0.79, 0.54, 0],
        [1.6, 0.977, 0.18, 0.267], [1, 0.12, 0, 0]
    ])
    static let available: [MetalLook] = {
        if MetalProfile.active.isBuiltin { return [.studio] }
        return load(from: MetalProfile.directory) + [.studio]
    }()
    static func load(from folder: URL?) -> [MetalLook] {
        guard let folder else { return [.bsl] }
        var result = [bsl]
        for file in ["CoreLighting", "ExtraLighting", "ExtendedLighting"] {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file + ".json")),
                  let items = try? JSONDecoder().decode([MetalLook].self, from: data) else { continue }
            for item in items where (1...21).contains(item.id) && !result.contains(where: { $0.id == item.id }) {
                if let values = item.colors, values.count != 10 || !values.allSatisfy({ $0.count == 4 }) { continue }
                result.append(item)
            }
        }
        return result
    }
    var explanation: String {
        let kind = (id == 3 || id == 7) ? "部分移植" : "近似预览"
        return version + " · " + kind + "\n" + detail
    }
}

struct MetalAdjustments: Equatable, Sendable {
    var contrast: Float = 1
    var saturation: Float = 1
    var warmth: Float = 0
    var weather: Float = 0
    var sunOffset: Float = 0
    var bloom: Float = 1
    var red: Float = 1
    var green: Float = 1
    var blue: Float = 1
    var levels: SIMD3<Float> = [0, 1, 1]
    var bsl: [String: Float] = [:]

    // The user's Iris preset can override the shader's published defaults.
    static let bslDefaults = MetalProfile.bundled?.bslDefaults ?? [:]
}

struct MetalOptions: Equatable {
    let minutes: Int
    let exposure: Float
    let shadows: Bool
    var style: MetalLook = .bsl
    var adjustments = MetalAdjustments()
}

struct MetalFrame: Equatable {
    let view, projection, rotation, shadowView, shadowRelative, shadowProjection: simd_float4x4
    let width, height, timeAngle, exposure: Float
    let camera, sun: SIMD3<Float>
    let shadows: Bool
    let style: MetalLook
    let sunRotation: SIMD2<Float>
    private(set) var adjustments: MetalAdjustments

    init(cameraTransform: simd_float4x4, projection: simd_float4x4, center: SIMD3<Float>,
         radius: Float, width: Int, height: Int, options: MetalOptions, tilt: Float) {
        self.width = Float(width)
        self.height = Float(height)
        self.projection = projection
        view = cameraTransform.inverse
        camera = SIMD3(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        var orientation = view
        orientation.columns.3 = [0, 0, 0, 1]
        rotation = orientation
        exposure = options.exposure
        shadows = options.shadows
        style = options.style
        adjustments = options.adjustments
        timeAngle = Float((options.minutes + 1080) % 1440) / 1440
        // Match the non-linear celestial angle in BSL's terrain vertex program.
        let fraction = timeAngle < 0.25 ? timeAngle + 0.75 : timeAngle - 0.25
        let angle = (fraction + (0.5 - 0.5 * cos(fraction * .pi) - fraction) / 3) * 2 * .pi
        let degrees = (style.id == 3 ? tilt : style.tilt) + adjustments.sunOffset
        let roll = min(85, max(-85, degrees)) * .pi / 180
        sunRotation = SIMD2(cos(roll), -sin(roll))
        sun = SIMD3(-sin(angle), cos(angle) * sunRotation.x, cos(angle) * sunRotation.y)
        let z = timeAngle < 0.5325 || timeAngle > 0.9675 ? sun : -sun
        let x = simd_normalize(simd_cross(abs(z.y) > 0.999 ? SIMD3(0,0,1) : SIMD3(0,1,0), z))
        let y = simd_cross(z, x)
        let extent = max(2, radius * 1.25)
        let light = center + z * (extent * 2)
        shadowView = simd_float4x4(rows: [
            SIMD4(x, -simd_dot(x, light)), SIMD4(y, -simd_dot(y, light)),
            SIMD4(z, -simd_dot(z, light)), SIMD4(0,0,0,1)
        ])
        var translate = matrix_identity_float4x4
        translate.columns.3 = SIMD4(camera, 1)
        shadowRelative = shadowView * translate
        // Keep a margin for shadows at the edge of the structure.
        let span = extent * 1.45
        shadowProjection = simd_float4x4(rows: [
            [1/span,0,0,0], [0,1/span,0,0], [0,0,-0.5/extent,-1], [0,0,0,1]
        ])
    }

    private static let finishControls = [
        "BLOOM_RADIUS", "VIBRANCE", "VIGNETTE_STRENGTH",
        "TONEMAP_LOWER_CURVE", "TONEMAP_UPPER_CURVE", "TONEMAP_WHITE_CURVE", "TONEMAP_WHITE_PATH"
    ]

    // Tone mapping and display adjustments reuse the scene and shadow map.
    // Camera, geometry and actual light changes still need the G-buffer.
    func requiresLightingUpdate(from last: MetalFrame?, profile: MetalProfile? = .bundled) -> Bool {
        guard var last else { return true }
        last.adjustments.contrast = adjustments.contrast
        last.adjustments.saturation = adjustments.saturation
        last.adjustments.warmth = adjustments.warmth
        last.adjustments.red = adjustments.red
        last.adjustments.green = adjustments.green
        last.adjustments.blue = adjustments.blue
        last.adjustments.bloom = adjustments.bloom
        last.adjustments.levels = adjustments.levels
        if last.adjustments.bsl != adjustments.bsl {
            if profile?.isBuiltin ?? true {
                for key in Self.finishControls { last.adjustments.bsl[key] = adjustments.bsl[key] }
            } else if let tone = profile?.stages["tone.frag"]?.controls {
                for key in tone.keys { last.adjustments.bsl[key] = adjustments.bsl[key] }
            }
        }
        return last != self
    }

    func uniforms(_ stage: MetalStage, pass: String) -> Data {
        var data = Data(count: stage.size)
        let shadow = pass == "shadow"
        let terrain = pass == "terrain" || pass == "terrainShadow"
        func put<T>(_ name: String, _ value: T) {
            guard let offset = stage.offsets[name] else { return }
            withUnsafeBytes(of: value) { bytes in
                data.replaceSubrange(offset..<(offset+bytes.count), with: bytes)
            }
        }
        put("uModel", shadow ? shadowView : (terrain ? view : matrix_identity_float4x4))
        put("uProjection", shadow ? shadowProjection : (terrain ? projection : matrix_identity_float4x4))
        let r = rotation.columns
        put("uNormal", simd_float3x3(columns: (r.0.xyz, r.1.xyz, r.2.xyz)))
        put("gbufferModelView", rotation)
        put("gbufferModelViewInverse", rotation.transpose)
        put("gbufferProjection", projection)
        put("gbufferProjectionInverse", projection.inverse)
        put("shadowModelView", shadowRelative)
        put("shadowModelViewInverse", shadowRelative.inverse)
        put("shadowProjection", shadowProjection)
        put("shadowProjectionInverse", shadowProjection.inverse)
        put("cameraPosition", camera)
        put("viewWidth", width)
        put("viewHeight", height)
        put("aspectRatio", width / height)
        put("timeAngle", timeAngle)
        put("timeBrightness", max(0, sin(timeAngle * 2 * .pi)))
        put("shadowFade", min(1, abs(sun.y) * 16))
        put("eyeBrightnessSmooth", SIMD2<Int32>(0, 240))
        put("sunPosition", (rotation * SIMD4(sun * 100, 0)).xyz)
        put("sunRotationData", sunRotation)
        put("rainStrength", adjustments.weather)
        put("wetness", max(0, 2 * adjustments.weather - 1))
        put("previewBloom", adjustments.bloom)
        put("previewExposure", exposure)
        if let controls = stage.controls {
            for (name, fallback) in controls {
                let value = adjustments.bsl[name] ?? fallback
                put("live_" + name, value.isFinite ? value : fallback)
            }
        }
        if pass == "finalDisplay" {
            put("previewGrade", SIMD4(adjustments.contrast, adjustments.saturation, adjustments.warmth, adjustments.weather))
            put("previewLevels", SIMD4(adjustments.levels, 0))
            put("previewChannels", SIMD4(adjustments.red, adjustments.green, adjustments.blue, 1))
            let p = projection.columns
            put("previewDepthModel", SIMD4(p.2.z, p.3.z, p.2.w, p.3.w))
            let daylight = min(1, max(0, 0.25 + sin(timeAngle * 2 * .pi)))
            let mist = SIMD3<Float>(0.68, 0.73, 0.78) * (0.22 + 0.78 * daylight)
            put("previewMist", SIMD4(mist, 0.005 * adjustments.weather * adjustments.weather))
        }
        put("frameTime", Float(1.0 / 60))
        return data
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x,y,z) }
}
