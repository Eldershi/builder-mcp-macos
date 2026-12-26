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

private struct PackLighting: Codable {
    var name:String
    var base, instance:[String:Double]
    var hasInstance:Bool
}

@MainActor final class CanvasLighting: ObservableObject {
    private weak var model:StudioModel?
    private let defaults = UserDefaults.standard
    @Published private(set) var enabled = false
    @Published private(set) var tuning = LightTuning()
    @Published private var imported:PackLighting?
    @Published private(set) var usePack:Bool
    @Published private(set) var instance:Bool
    @Published private(set) var error = ""
    @Published private(set) var loading = false
    @Published private(set) var preparing = false
    @Published private(set) var useMetal: Bool
    @Published private(set) var style: MetalLook
    @Published private(set) var rendererError = ""
    private var reading:Task<Void,Never>?
    init(model:StudioModel) {
        self.model = model
        let id = defaults.integer(forKey: "builder.lighting.style")
        style = MetalLook.available.first { $0.id == id } ?? .bsl
        useMetal = MetalProfile.bundled != nil && (defaults.object(forKey: "builder.lighting.metal") as? Bool ?? true)
        let savedPack = defaults.data(forKey:"builder.lighting.parameters").flatMap{try? JSONDecoder().decode(PackLighting.self,from:$0)}
        imported = savedPack
        usePack = savedPack != nil && defaults.bool(forKey:"builder.lighting.usePack")
        instance = defaults.object(forKey:"builder.lighting.preset") as? Bool ?? true
        restoreTuning()
    }
    var packName:String? {imported?.name}
    var hasInstance:Bool {usePack && imported?.hasInstance == true}
    private var parameters:[String:Double] {
        guard usePack, let imported else {return CanvasLightSample.studio}
        return instance ? imported.instance : imported.base
    }
    private var defaultShadows: Bool { useMetal ? defaults.bool(forKey:"builder.lighting.metalShadows") : parameters["SHADOW"] != 0 }
    var shadows: Bool { tuning.shadows ?? defaultShadows }
    var isBSL: Bool { previewID == 3 && !MetalAdjustments.bslDefaults.isEmpty }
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
    var previewID: Int { useMetal ? style.id : 0 }
    private var tuningKey: String { "builder.lighting.controls." + String(previewID) }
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
        guard value.isFinite, MetalAdjustments.bslDefaults[key] != nil, tuning[bsl: key] != value else { return }
        tuning[bsl: key] = value
        saveTuning()
    }
    func resetTuning() {
        tuning = LightTuning()
        if useMetal { model?.environment.resetClouds(previewID) }
        saveTuning()
    }
    var solarPosition: SIMD3<Float> {
        let minutes = model?.environment.minutes ?? 720
        if enabled && useMetal {
            let t = Float((minutes + 720) % 1440) / 1440
            let angle = (t + (0.5 - 0.5 * cos(t * .pi) - t) / 3) * 2 * .pi
            let tilt = (style.id == 3 ? MetalProfile.bundled?.sunPathRotation ?? style.tilt : style.tilt) * .pi / 180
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
    func setPreview(_ id: Int) {
        if let next = MetalLook.available.first(where: { $0.id == id }) {
            style = next
            defaults.set(next.id, forKey: "builder.lighting.style")
        }
        setMetal(id != 0)
        if !enabled { toggle() }
    }
    private func setMetal(_ value: Bool) {
        rendererError = ""
        useMetal = value && MetalProfile.bundled != nil
        defaults.set(useMetal, forKey: "builder.lighting.metal")
        restoreTuning()
        refresh()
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
    private func refresh() {
        if enhancing { request = UUID(); enhancing = false }
        guard let model else { return }
        let environment = model.environment
        let metal = enabled && useMetal
        if !metal { adjustmentsWindow.close() }
        let brightness = tuning[.brightness] / 100
        var settings = tuning.adjustments
        settings.weather = environment.weather.amount
        let options = MetalOptions(minutes: environment.minutes, exposure: Float(brightness),
                                   shadows: shadows, style: style, adjustments: settings)
        model.canvas?.updateMetal(metal ? options : nil)
        model.world.applyLight(enabled && !metal ? CanvasLightSample(
            minutes: environment.minutes, parameters: parameters, brightness: brightness,
            shadows: shadows, weather: settings.weather, sunOffset: 0) : nil)
        model.canvas?.syncAtmosphere()
        model.canvas?.needsDisplay = true
    }
    func setShadows(_ value: Bool) { tuning.shadows = value; saveTuning() }
    private func resetOverride() { tuning.shadows = nil; saveTuning() }
    func setSource(_ pack:Bool) {
        usePack = pack && imported != nil;defaults.set(usePack,forKey:"builder.lighting.usePack")
        resetOverride()
    }
    func setInstance(_ value:Bool) {
        instance = value;defaults.set(value,forKey:"builder.lighting.preset");resetOverride()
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
        panel.prompt = "导入参数";panel.message = "选择 BSL 光影包、解压目录或配套的 .zip.txt 预设。"
        guard let window = model?.window else {return}
        panel.beginSheetModal(for:window) {response in
            if response == .OK, let url = panel.url {self.read(url)}
        }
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
                guard let data = result as? Payload, let base = data["base"] as? [String:Double],
                      let saved = data["instance"] as? [String:Double] else {throw CocoaError(.fileReadCorruptFile)}
                let profile = PackLighting(name:pack.pathExtension.lowercased()=="zip" ? pack.deletingPathExtension().lastPathComponent : pack.lastPathComponent,
                                           base:base,instance:saved,hasInstance:input.3)
                let encoded = try JSONEncoder().encode(profile)
                imported = profile;defaults.set(encoded,forKey:"builder.lighting.parameters")
                if url.pathExtension.lowercased()=="txt" {setInstance(true)}
                setSource(true)
            } catch {if !Task.isCancelled {self.error = "未导入参数。请检查 BSL 光影包及配套预设。"}}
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
