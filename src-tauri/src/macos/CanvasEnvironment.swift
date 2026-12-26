import SwiftUI
import WebKit

enum SkyCondition: String, CaseIterable {
    case clear, cloudy, rainy
    var title: String {
        switch self { case .clear: "晴朗"; case .cloudy: "多云"; case .rainy: "阴雨" }
    }
    var amount: Float {
        switch self { case .clear: 0; case .cloudy: 0.5; case .rainy: 1 }
    }
}

enum CanvasBackdrop: String, CaseIterable {
    case system, graphite, mist, sky, midnight, black, white, custom, skybox
    var title: String {
        switch self {
        case .skybox: "天空盒"
        case .system: "跟随外观"
        case .graphite: "石墨灰"
        case .mist: "雾灰"
        case .sky: "晴空蓝"
        case .midnight: "午夜蓝"
        case .black: "纯黑"
        case .white: "纯白"
        case .custom: "自定颜色"
        }
    }
    func rgb(customColor: Int) -> SIMD3<Float>? {
        let hex: Int
        switch self {
        case .system, .skybox: return nil
        case .graphite: hex = 0x50565d
        case .mist: hex = 0xe1e0dc
        case .sky: hex = 0xa4c8ef
        case .midnight: hex = 0x17263a
        case .black: hex = 0
        case .white: hex = 0xffffff
        case .custom: hex = customColor
        }
        return SIMD3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255
    }
}

struct FloorTile: Identifiable {
    let id, title: String
    let patch: FloorPatch?
    let pattern: FloorPattern?
    let image: NSImage?
    var custom: Bool { id.contains(":") }
    var unavailable: Bool { custom && patch == nil }
    init(_ id: String, _ title: String, _ png: Data?, patch: FloorPatch? = nil, pattern: FloorPattern? = nil) {
        self.id = id
        self.title = title
        self.pattern = pattern
        self.patch = patch ?? png.map { FloorPatch.cubes(texture: $0) }
        self.image = png.flatMap { NSImage(data: $0) }
    }
    init(_ id: String, resolved: FloorTile, title: String? = nil) {
        self.id = id
        self.title = title ?? resolved.title
        self.patch = resolved.patch
        self.image = resolved.image
        self.pattern = id.contains(":") ? resolved.pattern : nil
    }
    static let materialIDs = ["grass":"minecraft:grass_block", "stoneBricks":"minecraft:stone_bricks", "oak":"minecraft:oak_planks"]
    static let builtins = CanvasFloor.allCases.map { FloorTile($0.rawValue, $0.title, $0.texturePNG()) }
}

@MainActor final class CanvasEnvironment: ObservableObject {
    private weak var model: StudioModel?
    private let defaults = UserDefaults.standard
    @Published private(set) var backdrop: CanvasBackdrop
    @Published private(set) var customColor: Int
    @Published private(set) var floorID: String
    @Published private(set) var floorSize: Int
    @Published private(set) var tiles: [FloorTile]
    @Published private(set) var pending = Set<String>()
    @Published private(set) var minutes: Int
    @Published private(set) var weather: SkyCondition
    @Published private var atmosphere = UserDefaults.standard.dictionary(forKey:"builder.canvas.atmosphere") as? [String:Double] ?? [:]
    private let cloudsWindow = AdjustmentWindow(sky:true)
    func editClouds() {
        guard let model else { return }
        cloudsWindow.show(for:model)
    }
    func viewSky() {
        if backdrop != .skybox { setBackdrop(.skybox) }
        model?.send("view", ["name":"sky"])
    }
    func hasCloudChanges(_ id:Int) -> Bool {
        CloudSetting.allCases.contains { cloud(id,$0) != $0.initial(id) }
    }
    func cloud(_ id: Int, _ key: CloudSetting) -> Double {
        atmosphere["\(id).\(key.rawValue)"] ?? key.initial(id)
    }
    func setCloud(_ id: Int, _ key: CloudSetting, _ value: Double) {
        guard value.isFinite else { return }
        atmosphere["\(id).\(key.rawValue)"] = min(key.limit.upperBound, max(key.limit.lowerBound, value))
        defaults.set(atmosphere, forKey:"builder.canvas.atmosphere")
        model?.canvas?.syncAtmosphere()
    }
    func resetClouds(_ id: Int) {
        atmosphere = atmosphere.filter { !$0.key.hasPrefix("\(id).") }
        defaults.set(atmosphere, forKey:"builder.canvas.atmosphere")
        model?.canvas?.syncAtmosphere()
    }
    func cloudSource(_ lighting: CanvasLighting) -> Int {
        lighting.enabled && lighting.useMetal && cloud(lighting.previewID, .useShader) > 0 ? lighting.previewID : 0
    }
    private var dropTask: Task<Void,Never>?
    private var selectionToken = UUID()

    init(model: StudioModel) {
        self.model = model
        let key = defaults.string(forKey: "builder.canvas.backdrop") ?? ""
        backdrop = CanvasBackdrop(rawValue: key) ?? .system
        customColor = defaults.object(forKey: "builder.canvas.rgb") as? Int ?? 0x84917b
        let custom = defaults.stringArray(forKey: "builder.canvas.blocks") ?? []
        let recipes = defaults.dictionary(forKey: "builder.canvas.patterns") as? [String:[String]] ?? [:]
        var all = FloorTile.builtins
        for id in custom where id.contains(":") && !all.contains(where: { $0.id == id }) {
            guard let pattern = FloorPattern(cells: recipes[id] ?? [id]) else { continue }
            all.append(FloorTile(id, pattern.label, nil, pattern: pattern))
        }
        tiles = all
        pending = Set(custom)
        let saved = defaults.string(forKey: "builder.canvas.floor")
        let selected = all.first { $0.id == saved } ?? all[0]
        floorID = selected.id
        let width = defaults.integer(forKey: "builder.canvas.fixedWidth")
        floorSize = (1...96).contains(width) ? width : 0
        minutes = min(1439, max(0, defaults.object(forKey: "builder.lighting.minutes") as? Int ?? 870))
        weather = SkyCondition(rawValue: defaults.string(forKey: "builder.canvas.weather") ?? "") ?? .clear
        model.world.setFloor(selected.patch, size: effectiveSize)
    }
    var floor: FloorTile { tiles.first { $0.id == floorID } ?? tiles[0] }
    var hasCustomColor: Bool { defaults.object(forKey: "builder.canvas.rgb") != nil }
    var backgroundRGB: SIMD3<Float>? { backdrop.rgb(customColor: customColor) }
    func setBackdrop(_ choice: CanvasBackdrop) {
        if choice != .skybox { cloudsWindow.close() }
        backdrop = choice
        defaults.set(choice.rawValue, forKey: "builder.canvas.backdrop")
        model?.canvas?.updateBackground()
    }
    func setColor(_ color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
        func byte(_ value: CGFloat) -> Int { min(255, max(0, Int((value * 255).rounded()))) }
        customColor = byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
        defaults.set(customColor, forKey: "builder.canvas.rgb")
        setBackdrop(.custom)
    }
    func setTime(_ value: Int) {
        let value = min(1439, max(0, value))
        guard minutes != value else { return }
        minutes = value
        defaults.set(value, forKey: "builder.lighting.minutes")
        model?.lighting.environmentChanged()
    }
    func setWeather(_ value: SkyCondition) {
        guard weather != value else { return }
        weather = value
        defaults.set(value.rawValue, forKey: "builder.canvas.weather")
        model?.lighting.environmentChanged()
    }

    var sizes: [Int] { floor.patch?.ranges ?? [0] }
    var effectiveSize: Int {
        if floorSize == 0 { return 0 }
        return sizes.dropFirst().min { abs($0 - floorSize) < abs($1 - floorSize) } ?? 0
    }
    func setSize(_ width: Int) {
        floorSize = width
        defaults.set(width, forKey: "builder.canvas.fixedWidth")
        show(floor)
    }
    private func show(_ tile: FloorTile) {
        model?.world.setFloor(tile.patch, size: effectiveSize)
        model?.canvas?.standard.needsDisplay = true
    }
    func select(_ tile: FloorTile) {
        selectionToken = UUID()
        floorID = tile.id
        defaults.set(tile.id, forKey: "builder.canvas.floor")
        show(tile)
    }
    private func saveTiles() {
        let custom = tiles.filter(\.custom)
        var recipes = [String:[String]]()
        for tile in custom { recipes[tile.id] = tile.pattern?.cells }
        defaults.set(recipes, forKey: "builder.canvas.patterns")
        defaults.set(custom.map(\.id), forKey: "builder.canvas.blocks")
    }
    func remove(_ tile: FloorTile) {
        guard tile.custom else { return }
        if floorID == tile.id { select(tiles[0]) }
        pending.remove(tile.id)
        tiles.removeAll { $0.id == tile.id }
        saveTiles()
    }
    func resolve(_ id: String, recipe: FloorPattern? = nil) async throws -> FloorTile {
        let pattern = recipe ?? FloorPattern(id)
        guard let model, let web = model.web else { throw CancellationError() }
        let revision = model.revision
        let reply = try await web.callAsyncJavaScript(
            "return await window.builderFloorTexture(id, cells).catch(e => ({error: e.message}))",
            arguments: ["id": id, "cells": pattern.cells], in: nil, contentWorld: .page) as? Payload
        try Task.checkCancellation()
        guard revision == model.revision else { throw CancellationError() }
        func error(_ message: String) -> NSError {
            NSError(domain: "Builder.Floor", code: 1, userInfo: [NSLocalizedDescriptionKey:message])
        }
        guard let reply, reply.text("id") == id else {
            throw error(reply?.text("error", "无法读取方块模型。") ?? "无法读取方块模型。")
        }
        var textures = [String: Data]()
        for row in reply.rows("textures") {
            guard let data = Data(base64Encoded: row.text("png")), NSImage(data: data) != nil else {
                throw error("方块模型的材质不可用。")
            }
            textures[FloorPatch.prefix + row.text("id")] = data
        }
        var parts = [FloorPart]()
        for row in reply.rows("meshes") {
            let shape = ModelShape(row.object("shape"))
            let texture = FloorPatch.prefix + row.text("texture")
            let vertices = shape.points.count / 3
            guard textures[texture] != nil, vertices >= 4, vertices % 4 == 0,
                  shape.normals.count == vertices * 3, shape.colors.count == vertices * 3,
                  shape.uv.count == vertices * 2, !shape.indices.isEmpty,
                  shape.indices.allSatisfy({ $0 < UInt32(vertices) }) else {
                throw error("方块模型缺少有效的面或材质。")
            }
            parts.append(FloorPart(shape: shape, texture: texture, edge: row.text("edge"),
                                   emission: UInt8(clamping: row.integer("emission")),
                                   translucent: row.flag("translucent"), doubleSided: row.flag("double")))
        }
        guard parts.contains(where: { $0.edge.isEmpty }) else { throw error("这个方块没有可显示的地板模型。") }
        // A slab or carpet must touch the bottom of the building, even when
        // the highest face of its model lies below the block boundary.
        let top = parts.reduce(Float.zero) { high, part in
            let p = part.shape.points
            return stride(from: 1, to: p.count, by: 3).reduce(high) { max($0, p[$1]) }
        }
        if top < 1 {
            for index in parts.indices {
                for i in stride(from: 1, to: parts[index].shape.points.count, by: 3) {
                    parts[index].shape.points[i] += 1 - top
                }
            }
        }
        let png = reply.text("png").isEmpty ? nil : Data(base64Encoded: reply.text("png"))
        let span = reply.integer("span")
        guard span == (pattern.side == 1 ? 4 : pattern.side),
              let preview = Data(base64Encoded: reply.text("thumbnail")), NSImage(data: preview) != nil else {
            throw error("无法生成地板预览。")
        }
        let patch = FloorPatch(parts: parts, textures: textures, distantTop: png, span: span)
        let title = pattern.side > 1 ? pattern.label : reply.text("name", id)
        return FloorTile(id, title, preview, patch: patch, pattern: pattern)
    }

    func use(_ tile: FloorTile, replacing previous: String? = nil) {
        guard tile.custom, !tile.unavailable, let pattern = tile.pattern else { return }
        let old = tiles.firstIndex { $0.id == previous && $0.custom }
        let duplicate = tiles.firstIndex { $0.id != previous &&
            ($0.pattern == pattern || (pattern.side == 1 && FloorTile.materialIDs[$0.id] == pattern.cells.first))
        }
        if let index = duplicate {
            let existing = tiles[index]
            let refreshed = FloorTile(existing.id, resolved: tile, title: existing.custom ? nil : existing.title)
            tiles[index] = refreshed
            pending.remove(existing.id)
            if let old { pending.remove(tiles[old].id); tiles.remove(at: old); saveTiles() }
            select(refreshed)
            return
        }
        if let old { pending.remove(tiles[old].id); tiles[old] = tile }
        else if let index = tiles.firstIndex(where: { $0.id == tile.id }) { tiles[index] = tile }
        else { tiles.append(tile) }
        saveTiles()
        pending.remove(tile.id)
        select(tile)
    }
    func drop(_ token: String?) -> Bool {
        guard let token, token.hasPrefix("block:") else { return false }
        let id = String(token.dropFirst(6))
        dropTask?.cancel()
        let current = UUID()
        selectionToken = current
        dropTask = Task { [weak self] in
            do {
                guard let tile = try await self?.resolve(id), self?.selectionToken == current else { return }
                self?.use(tile)
            } catch is CancellationError { }
            catch { if self?.selectionToken == current { self?.model?.errorMessage = error.localizedDescription } }
        }
        return true
    }
    func reloadTiles(revision: Int) async {
        // Re-resolve the active tile first. Only IDs are saved, never stale resource-pack artwork.
        let ids = tiles.filter { $0.custom || FloorTile.materialIDs[$0.id] != nil }.map(\.id)
        pending = Set(tiles.filter(\.unavailable).map(\.id))
        for id in ([floorID] + ids.filter { $0 != floorID }) where ids.contains(id) {
            guard revision == model?.revision, !Task.isCancelled else { return }
            let recipe = tiles.first(where: { $0.id == id })?.pattern
            let resolved = try? await resolve(FloorTile.materialIDs[id] ?? id, recipe: recipe)
            let tile: FloorTile
            if let builtin = FloorTile.builtins.first(where: { $0.id == id }) {
                tile = resolved.map { FloorTile(id, resolved: $0, title: builtin.title) } ?? builtin
            } else { tile = resolved ?? FloorTile(id, recipe?.label ?? id, nil, pattern: recipe) }
            guard revision == model?.revision, !Task.isCancelled else { return }
            guard let index = tiles.firstIndex(where: { $0.id == id }), tiles[index].pattern == recipe else { continue }
            tiles[index] = tile
            pending.remove(id)
            if floorID == id { show(tile) }
        }
    }
}
