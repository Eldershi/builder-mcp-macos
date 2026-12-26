import Foundation

/// Only numeric settings cross the bridge. Nothing from a ZIP is executed as Metal source.
struct PackLighting: Codable, Equatable {
    let name: String
    let base, instance: [String: Double]
    let hasInstance: Bool

    func values(_ preset: Bool) -> [String: Double] { preset && hasInstance ? instance : base }

    static func controls(_ parameters: [String: Double]) -> [String: Float] {
        var result = [String: Float]()
        func take(_ key: String, _ range: ClosedRange<Double>, _ initial: Double) {
            let n = parameters[key] ?? initial
            result[key] = Float(n.isFinite ? min(range.upperBound, max(range.lowerBound, n)) : initial)
        }
        for prefix in ["LIGHT_M","LIGHT_D","LIGHT_E","LIGHT_N","AMBIENT_M","AMBIENT_D","AMBIENT_E","AMBIENT_N","BLOCKLIGHT_","MINLIGHT_"] {
            for c in ["R","G","B"] { take(prefix+c, 0...255, 255) }
            if prefix == "MINLIGHT_" { take(prefix+"I", 0...1, 0.1) }
            else { take(prefix+"I", 0...4, 1) }
        }
        take("EXPOSURE", -2...2, 0)
        take("BLOOM_RADIUS", 1...3, 2)
        take("TONEMAP_LOWER_CURVE", 0.5...1.5, 1)
        take("TONEMAP_UPPER_CURVE", 0.5...1.5, 1)
        take("TONEMAP_WHITE_CURVE", 1...4, 2)
        take("TONEMAP_WHITE_PATH", 0...4, 1)
        take("VIBRANCE", 0...2, 1)
        take("VIGNETTE_STRENGTH", 0...1.41, 0)
        return result
    }

    static func preview(_ controls: [String: Float], minutes: Int, tilt: Float) -> MetalLook {
        func color(_ prefix: String, scale: Float = 1) -> [Float] {
            let gain = (controls[prefix+"I"] ?? 1) * scale / 255
            return ["R","G","B"].map { (controls[prefix+$0] ?? 255) * gain } + [0]
        }
        var rows = [color("LIGHT_D"), color("LIGHT_M"), color("LIGHT_E"), color("LIGHT_N", scale: 0.24)]
        rows += [color("AMBIENT_D"), color(minutes < 720 ? "AMBIENT_M" : "AMBIENT_E"),
                 color("AMBIENT_N", scale: 0.35), color("BLOCKLIGHT_")]
        rows += [[1.6, 0.977, 0.18, 0.267], [1, 0.12, 0, 0]]
        return MetalLook(id: 3, name: "BSL", version: "", detail: "", tilt: tilt, colors: rows)
    }
}

struct ImportedLighting: Codable, Identifiable {
    // The selection ID stays stable when a ZIP is reimported. The shader family
    // has its own ID so two versions of a pack can have independent adjustments.
    let id: Int
    let title: String
    let look: MetalLook
    let bsl: PackLighting?

    var valid: Bool {
        guard id >= 100, !title.isEmpty, look.tilt.isFinite else { return false }
        if look.id == 3 {
            guard let bsl else { return false }
            for prefix in ["LIGHT_", "AMBIENT_"] {
                for time in ["D","M","E","N"] {
                    for channel in ["R","G","B","I"] {
                        let key = prefix + time + channel
                        guard bsl.base[key]?.isFinite == true, bsl.instance[key]?.isFinite == true else { return false }
                    }
                }
            }
            return true
        }
        guard [1,2,4,5,6,8,9,10,23,24].contains(look.id), let rows = look.colors, rows.count == 10 else { return false }
        return rows.allSatisfy { $0.count == 4 && $0.allSatisfy { $0.isFinite && abs($0) <= 10000 } }
    }

    static func parse(_ result: [String: Any], name: String, id: Int, sidecar: Bool) throws -> Self {
        let item: Self
        if let payload = result["look"] as? [String: Any] {
            let look = try JSONDecoder().decode(MetalLook.self, from: JSONSerialization.data(withJSONObject: payload))
            item = Self(id: id, title: name, look: look, bsl: nil)
        } else if let base = result["base"] as? [String: Double], let saved = result["instance"] as? [String: Double] {
            let pack = PackLighting(name: name, base: base, instance: saved, hasInstance: sidecar)
            item = Self(id: id, title: name, look: .bsl, bsl: pack)
        } else { throw CocoaError(.fileReadCorruptFile) }
        guard item.valid else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }
}
