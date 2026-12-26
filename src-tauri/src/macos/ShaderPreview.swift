import SwiftUI
import UniformTypeIdentifiers
import WebKit
import simd

struct CanvasLightSample {
    let directColor, ambientColor: NSColor
    let directIntensity, ambientIntensity: CGFloat
    let direction: SIMD3<Float>
    let shadows: Bool
    let mapSize: Int

    init(minutes:Int, parameters:[String:Double], brightness:Double, shadows:Bool, weather:Float, sunOffset:Double) {
        // Interpolate the four time-of-day palettes through midnight.
        let stops = [(0,"N"),(285,"N"),(360,"M"),(535,"D"),(925,"D"),(1080,"E"),(1170,"N"),(1440,"N")]
        let (a,b) = zip(stops,stops.dropFirst()).first {minutes <= $0.1.0}!
        let t = Float(minutes-a.0)/Float(b.0-a.0)
        let weight = t*t*(3-2*t)
        func rgba(_ group:String,_ phase:String)->SIMD4<Float> {
            let prefix = group+"_"+phase
            func value(_ suffix:String,_ limit:Double)->Float {
                Float(min(limit,max(0,parameters[prefix+suffix] ?? 0)))
            }
            return SIMD4(value("R",255)/255,value("G",255)/255,value("B",255)/255,value("I",4))
        }
        func illumination(_ group:String)->(NSColor,CGFloat) {
            let lhs = rgba(group,a.1), rhs = rgba(group,b.1)
            let v = lhs + (rhs-lhs)*weight
            // Neutral fill keeps silhouettes and unlit faces readable against an editor canvas.
            let fill:Float = group == "AMBIENT" ? 0.42 : 0
            let base = SIMD3<Float>(repeating:fill)+(1-fill)*SIMD3(v.x,v.y,v.z)
            let rgb = base * (SIMD3<Float>(repeating: 1) - SIMD3<Float>(0.18, 0.10, 0.02) * weather)
            let color = NSColor(srgbRed:CGFloat(rgb.x),green:CGFloat(rgb.y),blue:CGFloat(rgb.z),alpha:1)
            let intensity = Double(v.w)*900 + (group == "AMBIENT" ? 250 : 0)
            let strength = group == "AMBIENT" ? 1 + 0.1 * Double(weather) : 1 - 0.78 * Double(weather)
            return (color,CGFloat(intensity * brightness * strength))
        }
        (directColor,directIntensity) = illumination("LIGHT")
        (ambientColor,ambientIntensity) = illumination("AMBIENT")
        let angle = Float(minutes-360) * .pi / 720
        let tilt = Float(max(-85,min(85,(parameters["sunPathRotation"] ?? -28) + sunOffset))) * .pi / 180
        let above = sin(angle) >= 0 ? Float(1) : -1
        direction = simd_normalize(SIMD3(cos(angle)*above,max(0.10,abs(sin(angle))*cos(tilt)),abs(sin(angle))*sin(tilt)))
        self.shadows = shadows
        self.mapSize = (parameters["shadowMapResolution"] ?? 1024) < 1024 ? 512 : 1024
    }
    static let studio:[String:Double] = {
        var values:[String:Double] = ["SHADOW":1,"sunPathRotation":-28,"shadowMapResolution":1024]
        func add(_ phase:String,_ light:[Double],_ sky:[Double]) {
            for (g,components) in [("LIGHT",light),("AMBIENT",sky)] {
                for (c,v) in zip("RGBI",components) {values[g+"_"+phase+String(c)] = v}
            }
        }
        add("M",[255,210,165,1.04],[211,218,239,0.58])
        add("D",[255,246,224,1.08],[216,229,247,0.64])
        add("E",[255,172,111,1.06],[202,202,231,0.57])
        add("N",[169,193,239,0.56],[141,162,205,0.51])
        return values
    }()
}

@MainActor final class CanvasLighting: ObservableObject {
    private weak var model:StudioModel?
    private let defaults: UserDefaults
    @Published private(set) var enabled = false
    @Published private(set) var tuning = LightTuning()
    @Published private(set) var instance: Bool
    @Published private(set) var error = ""
    @Published private(set) var loading = false
    @Published private(set) var preparing = false
    @Published private(set) var useMetal: Bool
    @Published private(set) var rendererError = ""
    @Published private var library: [ImportedLighting]
    @Published private var selection: Int
    private var reading: Task<Void, Never>?
    private static let libraryKey = "builder.lighting.imports"

    init(model: StudioModel, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.model = model
        let id = defaults.integer(forKey: "builder.lighting.style")
        let data = defaults.data(forKey: Self.libraryKey)
        var packs = data.flatMap { try? JSONDecoder().decode([ImportedLighting].self, from: $0) }?.filter { $0.valid } ?? []
        let previous = defaults.data(forKey: "builder.lighting.parameters")
            .flatMap { try? JSONDecoder().decode(PackLighting.self, from: $0) }
        if data == nil, let previous {
            packs.append(ImportedLighting(id: 100, title: previous.name, look: .bsl, bsl: previous))
        }
        library = packs
        if data == nil, !packs.isEmpty, let saved = try? JSONEncoder().encode(packs) {
            defaults.set(saved, forKey: Self.libraryKey)
        }
        let migrated = data == nil && defaults.bool(forKey: "builder.lighting.usePack") && previous != nil
        let known = packs.contains { $0.id == id } || MetalLook.available.contains { $0.id == id }
        let restorePrevious = migrated && MetalProfile.active.isBuiltin
        selection = restorePrevious ? 100 : (known ? id : MetalLook.available[0].id)
        if restorePrevious { defaults.set(100, forKey: "builder.lighting.style") }
        useMetal = defaults.object(forKey: "builder.lighting.metal") as? Bool ?? true
        instance = defaults.object(forKey: "builder.lighting.preset") as? Bool ?? true
        restoreTuning()
    }

    var choices: [(Int,String)] {
        MetalLook.available.map { ($0.id, $0.name) } + library.map { ($0.id, $0.title) } + [(0, "基础光照")]
    }
    private var current: ImportedLighting? { library.first { $0.id == selection } }
    var canRemove: Bool { useMetal && current != nil }
    var style: MetalLook { current?.look ?? MetalLook.available.first { $0.id == selection } ?? .studio }
    private var pack: PackLighting? { current?.bsl }
    var hasInstance: Bool { pack?.hasInstance == true }
    private var parameters: [String: Double] { pack?.values(instance) ?? CanvasLightSample.studio }
    private var defaultShadows: Bool {
        if !useMetal || pack != nil { return parameters["SHADOW"] != 0 }
        return defaults.object(forKey: "builder.lighting.metalShadows") as? Bool ?? true
    }
    var shadows: Bool { tuning.shadows ?? defaultShadows }
    var isBSL: Bool { useMetal && style.id == 3 }
    private var tilt: Float {
        if let pack {
            return Float(max(-85, min(85, pack.values(instance)["sunPathRotation"] ?? Double(style.tilt))))
        }
        return style.id == 3 ? MetalProfile.active.sunPathRotation : style.tilt
    }
    private var baseline: [String: Float] {
        guard isBSL else { return [:] }
        return pack == nil ? MetalAdjustments.bslDefaults : PackLighting.controls(parameters)
    }
    private let adjustmentsWindow = AdjustmentWindow()
    private var request = UUID()
    @Published private(set) var enhancing = false
    func showAdjustments() {
        guard let model else { return }
        adjustmentsWindow.show(for: model)
    }
    func isModified(in environment: CanvasEnvironment) -> Bool {
        if !tuning.isNeutral || shadows != defaultShadows { return true }
        return useMetal && environment.hasCloudChanges(previewID)
    }
    func setLevels(_ levels: LightLevels) {
        guard levels != tuning.levels else { return }
        tuning.levels = levels
        saveTuning()
    }
    func enhance() {
        guard enabled, !enhancing, !preparing else { return }
        if !useMetal {
            tuning[.brightness] = 112
            saveTuning()
            return
        }
        guard let canvas = model?.canvas else { return }
        let token = UUID()
        request = token
        enhancing = true
        canvas.sampleHistogram { [weak self] sample in
            guard let self, self.request == token else { return }
            self.enhancing = false
            guard self.enabled, self.useMetal, let sample, sample.count > 0 else { return }
            self.tuning = self.tuning.enhanced(using: sample, bsl: self.isBSL)
            self.saveTuning()
        }
    }
    var previewID: Int { useMetal ? selection : 0 }
    private var tuningKey: String {
        "builder.lighting.controls." + String(previewID) + (hasInstance && instance && useMetal ? ".preset" : "")
    }
    private func restoreTuning() {
        if let data = defaults.data(forKey: tuningKey), let value = try? JSONDecoder().decode(LightTuning.self, from: data) {
            tuning = value
        } else {
            var settings = LightTuning()
            if let exposure = defaults.object(forKey:"builder.lighting.brightness") as? Double {
                settings[.brightness] = (exposure * 100).rounded()
            }
            if !useMetal { settings.shadows = defaults.object(forKey:"builder.lighting.shadowOverride") as? Bool }
            tuning = settings
        }
        tuning.baseline = baseline
    }
    private func saveTuning() {
        if let data = try? JSONEncoder().encode(tuning) { defaults.set(data, forKey: tuningKey) }
        refresh()
    }
    func set(_ parameter: LightParameter, _ value: Double) {
        guard value.isFinite, parameter.clamp(value) != tuning[parameter] else { return }
        tuning[parameter] = value
        saveTuning()
    }
    func setBSL(_ key: String, _ value: Double) {
        guard value.isFinite, tuning.baseline[key] != nil, tuning[bsl: key] != value else { return }
        tuning[bsl: key] = value
        saveTuning()
    }
    func resetTuning() {
        tuning = LightTuning()
        tuning.baseline = baseline
        if useMetal { model?.environment.resetClouds(previewID) }
        saveTuning()
    }
    var solarPosition: SIMD3<Float> {
        let minutes = model?.environment.minutes ?? 720
        if enabled && useMetal {
            let t = Float((minutes + 720) % 1440) / 1440
            let angle = (t + (0.5 - 0.5 * cos(t * .pi) - t) / 3) * 2 * .pi
            let tilt = self.tilt * .pi / 180
            return SIMD3(-sin(angle), cos(angle)*cos(tilt), -cos(angle)*sin(tilt))
        }
        let angle = Float(minutes - 360) * .pi / 720
        let tilt = Float(parameters["sunPathRotation"] ?? -28) * .pi / 180
        return SIMD3(cos(angle), sin(angle)*cos(tilt), sin(angle)*sin(tilt))
    }
    func environmentChanged() {
        if !enabled && model?.environment.backdrop != .skybox { enabled = true }
        refresh()
    }
    func setPreparing(_ value: Bool) { preparing = value }
    func setPreview(_ id: Int) { select(id, activate: true) }
    private func select(_ id: Int, activate: Bool) {
        guard choices.contains(where: { $0.0 == id }) else { return }
        rendererError = ""
        error = ""
        if id != 0 {
            selection = id
            defaults.set(id, forKey: "builder.lighting.style")
        }
        useMetal = id != 0
        defaults.set(useMetal, forKey: "builder.lighting.metal")
        restoreTuning()
        if activate && !enabled { toggle() } else { refresh() }
    }
    private func saveLibrary(_ packs: [ImportedLighting]) throws {
        let data = try JSONEncoder().encode(packs)
        defaults.set(data, forKey: Self.libraryKey)
        library = packs
    }
    func removeSelection() {
        guard canRemove else { return }
        let id = selection
        do {
            try saveLibrary(library.filter { $0.id != id })
            for suffix in ["", ".preset"] {
                defaults.removeObject(forKey: "builder.lighting.controls." + String(id) + suffix)
            }
            model?.environment.resetClouds(id)
            select(MetalLook.studio.id, activate: false)
        } catch { self.error = "无法更新光影列表。" }
    }
    func metalFailed(_ error: Error) {
        preparing = false
        guard useMetal else { return }
        NSLog("Builder Metal: %@", String(describing: error))
        rendererError = "Metal 预览不可用，已切换到基础光照。"
        useMetal = false
        restoreTuning()
        refresh()
    }
    func toggle() {
        enabled.toggle()
        if enabled {model?.inspector = true;model?.inspectorPage = "lighting"}
        refresh()
    }
    func metalOptions(minutes: Int, weather: Float) -> MetalOptions {
        let brightness = tuning[.brightness] / 100
        var settings = tuning.adjustments
        settings.weather = weather
        var look = style
        var exposure = Float(brightness)
        if pack != nil {
            settings.sunOffset = tilt - MetalProfile.active.sunPathRotation
            if MetalProfile.active.isBuiltin {
                look = PackLighting.preview(settings.bsl, minutes: minutes, tilt: tilt)
                exposure *= exp2(settings.bsl["EXPOSURE"] ?? 0)
                settings.bloom *= Float(min(4, max(0, parameters["BLOOM_STRENGTH"] ?? 1)))
            }
        }
        return MetalOptions(minutes: minutes, exposure: exposure,
                            shadows: shadows, style: look, adjustments: settings)
    }
    private func refresh() {
        if enhancing { request = UUID(); enhancing = false }
        guard let model else { return }
        let environment = model.environment
        let metal = enabled && useMetal
        if !metal { adjustmentsWindow.close() }
        let brightness = tuning[.brightness] / 100
        let weather = environment.weather.amount
        let options = metal ? metalOptions(minutes: environment.minutes, weather: weather) : nil
        model.canvas?.updateMetal(options)
        model.world.applyLight(enabled && !metal ? CanvasLightSample(
            minutes: environment.minutes, parameters: parameters, brightness: brightness,
            shadows: shadows, weather: weather, sunOffset: 0) : nil)
        model.canvas?.syncAtmosphere()
        model.canvas?.needsDisplay = true
    }
    func setShadows(_ value: Bool) { tuning.shadows = value; saveTuning() }
    func setInstance(_ value: Bool) {
        instance = value
        defaults.set(value, forKey: "builder.lighting.preset")
        restoreTuning()
        refresh()
    }
    var packDirectory:URL? {
        if let path = defaults.string(forKey:"builder.preview.instance") {
            let dir = URL(fileURLWithPath:path).appendingPathComponent("shaderpacks")
            if FileManager.default.fileExists(atPath:dir.path) {return dir}
        }
        for row in model?.state.rows("packs") ?? [] {
            var parent = URL(fileURLWithPath:row.text("path")).deletingLastPathComponent()
            while parent.path.count > 1 {
                let packs = parent.appendingPathComponent("shaderpacks")
                if FileManager.default.fileExists(atPath:packs.path) {return packs}
                parent.deleteLastPathComponent()
            }
        }
        return nil
    }
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.directoryURL = packDirectory;panel.canChooseDirectories = true
        panel.allowedContentTypes = [.zip,.plainText];panel.allowsMultipleSelection = false
        panel.prompt = "导入光影包";panel.message = "选择支持的光影包 ZIP，或 BSL 文件夹、配套的 .zip.txt 预设。"
        guard let window = model?.window else {return}
        panel.beginSheetModal(for:window) {response in
            if response == .OK, let url = panel.url {self.read(url)}
        }
    }
    func importLighting(_ data: Payload, name: String, sidecar: Bool, preferPreset: Bool) throws {
        let previous = library.first { $0.title == name }
        let id = previous?.id ?? ((library.map { $0.id }.max() ?? 99) + 1)
        let item = try ImportedLighting.parse(data, name: name, id: id, sidecar: sidecar)
        try saveLibrary(library.filter { $0.id != id } + [item])
        if preferPreset {
            instance = true
            defaults.set(true, forKey: "builder.lighting.preset")
        }
        setPreview(id)
    }
    func read(_ url:URL) {
        reading?.cancel();loading = true;error = ""
        reading = Task { @MainActor in
            do {
                let pack = url.pathExtension.lowercased() == "txt" ? url.deletingPathExtension() : url
                let input = try await Task.detached {
                    func limited(_ url:URL,_ maxBytes:Int) throws -> Data {
                        let h = try FileHandle(forReadingFrom:url)
                        defer {try? h.close()}
                        let data = try h.read(upToCount:maxBytes+1) ?? Data()
                        guard data.count<=maxBytes else {throw CocoaError(.fileReadTooLarge)}
                        return data
                    }
                    let files = FileManager.default
                    var directory:ObjCBool = false
                    guard files.fileExists(atPath:pack.path,isDirectory:&directory) else {throw CocoaError(.fileNoSuchFile)}
                    let side = URL(fileURLWithPath:pack.path+".txt")
                    let hasSide = files.fileExists(atPath:side.path)
                    let overrides = hasSide ? String(decoding:try limited(side,262144),as:UTF8.self) : ""
                    let settings = directory.boolValue ? String(decoding:try limited(pack.appendingPathComponent("shaders/lib/settings.glsl"),1048576),as:UTF8.self) : ""
                    let encoded = directory.boolValue ? "" : try limited(pack,24*1024*1024).base64EncodedString()
                    return (encoded,settings,overrides,hasSide)
                }.value
                try Task.checkCancellation()
                guard let web = model?.web else {throw CocoaError(.coderReadCorrupt)}
                let result = try await web.callAsyncJavaScript("return await window.builderLightingParameters(encoded,settings,overrides)",
                    arguments:["encoded":input.0,"settings":input.1,"overrides":input.2],in:nil,contentWorld:.page)
                try Task.checkCancellation()
                guard let data = result as? Payload else { throw CocoaError(.fileReadCorruptFile) }
                let name = pack.pathExtension.lowercased() == "zip" ? pack.deletingPathExtension().lastPathComponent : pack.lastPathComponent
                try importLighting(data, name: name, sidecar: input.3, preferPreset: url.pathExtension.lowercased() == "txt")
            } catch {
                if !Task.isCancelled {
                    self.error = (error as? CocoaError)?.code == .fileReadTooLarge
                        ? "文件过大。光影包最大为 24 MiB，预设文件最大为 256 KiB。"
                        : "无法导入。请检查光影包版本、文件内容或配套预设。"
                }
            }
            if !Task.isCancelled {loading = false}
        }
    }
}
struct CanvasLightingButton: View {
    @ObservedObject var lighting: CanvasLighting
    var body: some View {
        Button(action:lighting.toggle) {Image(systemName:lighting.enabled ? "sun.max.fill" : "sun.max")}
            .accessibilityLabel(lighting.enabled ? "关闭画布光影" : "打开画布光影")
            .help(lighting.enabled ? "关闭画布光影" : "打开画布光影")
            .accessibilityAddTraits(lighting.enabled ? .isSelected : [])
    }
}
struct InspectorPages: View {
    @ObservedObject var model: StudioModel
    var body: some View {
        VStack(spacing:0) {
            PanelTabs(items: [("inspector", "检查器", ""), ("lighting", "光影", "")], selection: $model.inspectorPage)
                .padding(.horizontal, 9).padding(.vertical, 10)
            if model.inspectorPage == "lighting" {CanvasLightingControls(lighting:model.lighting, environment:model.environment)}
            else {InspectorView(model:model)}
        }.font(.system(size: 13)).frame(maxHeight:.infinity,alignment:.top).modifier(EditorPanelSurface())
    }
}
