import SwiftUI

enum LightParameter: String, CaseIterable {
    case brightness, bloom, contrast, saturation, warmth, red, green, blue
    var label: String {
        switch self {
        case .brightness: "亮度"
        case .bloom: "泛光"
        case .contrast: "对比度"
        case .saturation: "饱和度"
        case .warmth: "冷暖"
        case .red: "红"
        case .green: "绿"
        case .blue: "蓝"
        }
    }
    var limits: ClosedRange<Double> {
        switch self {
        case .brightness: 60...160
        case .contrast: 50...150
        case .warmth: -100...100
        default: 0...200
        }
    }
    var neutral: Double { self == .warmth ? 0 : 100 }
    func clamp(_ number: Double) -> Double { min(limits.upperBound, max(limits.lowerBound, number.rounded())) }
}

struct LightTuning: Codable, Equatable {
    private var values = [String: Double]()
    var shadows: Bool?
    subscript(_ field: LightParameter) -> Double {
        get { field.clamp(values[field.rawValue] ?? field.neutral) }
        set { values[field.rawValue] = field.clamp(newValue) }
    }
    subscript(bsl key: String) -> Double {
        get { values["bsl."+key] ?? Double(MetalAdjustments.bslDefaults[key] ?? 0) }
        set { values["bsl."+key] = newValue }
    }
    var levels: LightLevels {
        get { LightLevels(black: values["black"] ?? 0, midpoint: values["mid"] ?? 0.5, white: values["white"] ?? 1) }
        set {
            values["black"] = newValue.black
            values["mid"] = newValue.midpoint
            values["white"] = newValue.white
        }
    }
    var isNeutral: Bool {
        LightParameter.allCases.allSatisfy { self[$0] == $0.neutral } && levels == LightLevels() &&
        MetalAdjustments.bslDefaults.allSatisfy { abs(self[bsl:$0.key] - Double($0.value)) < 0.00001 }
    }
    var adjustments: MetalAdjustments {
        var controls = [String:Float]()
        for (key,value) in values where key.hasPrefix("bsl.") { controls[String(key.dropFirst(4))] = Float(value) }
        return MetalAdjustments(contrast: Float(self[.contrast] / 100), saturation: Float(self[.saturation] / 100),
                         warmth: Float(self[.warmth] / 100), bloom: Float(self[.bloom] / 100),
                         red:Float(self[.red]/100), green:Float(self[.green]/100), blue:Float(self[.blue]/100), levels:levels.uniforms, bsl:controls)
    }
}


extension LightTuning {
    func enhanced(using image: LightHistogram, bsl: Bool) -> LightTuning {
        guard image.count > 0 else { return self }
        let low = image.percentile(0.05), high = image.percentile(0.95)
        let median = max(0.04, image.percentile(0.5))
        // Reserve headroom when bright blocks already approach the white point.
        let gain = min(0.7, max(-0.7, min(log2(0.49 / median), log2(0.96 / max(0.1, high))) * 0.72))
        var result = self
        if bsl {
            result[bsl:"EXPOSURE"] = min(2, max(-2, ((self[bsl:"EXPOSURE"] + gain) * 100).rounded() / 100))
        } else {
            result[.brightness] = self[.brightness] * pow(2, gain)
        }
        let headroom = max(0, min(1, (0.97 - high) / 0.20))
        result[.contrast] = 100 + min(14, max(0, (0.76 - high + low) * 26)) * headroom
        result[.saturation] = 104 + 6 * headroom
        return result
    }
}

struct AdjustmentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(maxWidth:.infinity, minHeight:24)
            .contentShape(Rectangle())
            .background(.primary.opacity(configuration.isPressed ? 0.20 : 0.115),
                        in:RoundedRectangle(cornerRadius:6,style:.continuous))
            .opacity(enabled ? 1 : 0.4)
    }
}

struct AdjustmentActions: View {
    @ObservedObject var lighting: CanvasLighting
    @ObservedObject var environment: CanvasEnvironment
    var inWindow = false
    var body: some View {
        HStack(spacing:inWindow ? 20 : 6) {
            Button("增强",action:lighting.enhance)
                .disabled(!lighting.enabled || lighting.preparing || lighting.enhancing)
            if !inWindow && lighting.useMetal {
                Button(action:lighting.showAdjustments) {
                    Image(systemName:"slider.horizontal.3").frame(height:24)
                }.frame(width:40).accessibilityLabel("调整光影").help("调整光影…")
            }
            Button("重置",action:lighting.resetTuning)
                .disabled(!lighting.isModified(in:environment))
                .frame(maxWidth:inWindow || !lighting.useMetal ? .infinity : 78)
        }.buttonStyle(AdjustmentButtonStyle())
    }
}

struct LightSlider: View {
    @ObservedObject var lighting: CanvasLighting
    let key: LightParameter
    var compact = false
    var tint: Color? = nil
    var body: some View {
        let offset: Double = key == .saturation || key == .contrast ? 100 : 0
        PanelSlider(title:key.label, range:(key.limits.lowerBound - offset)...(key.limits.upperBound - offset),
                    value:Binding(get:{lighting.tuning[key] - offset},set:{lighting.set(key,$0 + offset)}),
                    tint:tint, compact:compact)
            .contextMenu { Button("还原"+key.label) { lighting.set(key,key.neutral) } }
    }
}

struct MainLightSlider: View {
    @ObservedObject var lighting: CanvasLighting
    var compact = false
    var body: some View {
        if lighting.isBSL {
            PanelSlider(title:"曝光",range:-2...2,
                        value:Binding(get:{lighting.tuning[bsl:"EXPOSURE"]},set:{lighting.setBSL("EXPOSURE",$0)}),
                        decimals:2,unit:"",compact:compact)
                .contextMenu { Button("还原曝光") { lighting.setBSL("EXPOSURE", Double(MetalAdjustments.bslDefaults["EXPOSURE"] ?? 0)) } }
        } else {
            LightSlider(lighting:lighting,key:.brightness,compact:compact)
        }
    }
}

struct ShaderCloudToggle: View {
    @ObservedObject var environment: CanvasEnvironment
    let id: Int
    var body: some View {
        Toggle("光影云",isOn:Binding(get:{environment.cloud(id,.useShader)>0},
                                 set:{environment.setCloud(id,.useShader,$0 ? 1 : 0)})).toggleStyle(.checkbox)
    }
}

struct CanvasLightingControls: View {
    @ObservedObject var lighting: CanvasLighting
    @ObservedObject var environment: CanvasEnvironment

    private var package: some View {
        let choices = [(0,"基础光照")] + MetalLook.available.sorted { $0.name < $1.name }.map { ($0.id, $0.name) }
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Toggle("画布光影",isOn:Binding(get:{lighting.enabled},set:{_ in lighting.toggle()}))
                    .fontWeight(.semibold)
                Spacer()
                if lighting.preparing && lighting.enabled && lighting.useMetal { ProgressView().controlSize(.small) }
            }
            if MetalProfile.bundled != nil {
                PanelMenu(label:"光影包",choices:choices,value:Binding(get:{lighting.previewID},set:lighting.setPreview),full:true)
            }
            HStack(spacing:16) {
                Toggle("方块投影",isOn:Binding(get:{lighting.shadows},set:lighting.setShadows))
                if lighting.useMetal && environment.backdrop == .skybox {
                    ShaderCloudToggle(environment:environment,id:lighting.previewID)
                }
            }.disabled(!lighting.enabled)
            if !lighting.rendererError.isEmpty { Text(lighting.rendererError).foregroundStyle(.secondary) }
        }
    }

    private var importedSettings: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("参数来源").fontWeight(.semibold)
                Spacer()
                if lighting.loading { ProgressView().controlSize(.small) }
                iconButton("导入 BSL 参数","square.and.arrow.down",action:lighting.chooseFile)
            }
            if let name = lighting.packName {
                PanelMenu(label:"参数来源",choices:[(false,"画布默认"),(true,name)],value:Binding(get:{lighting.usePack},set:lighting.setSource),full:true)
            }
            if !lighting.error.isEmpty { Text(lighting.error).foregroundStyle(.secondary) }
            if lighting.hasInstance {
                Toggle("沿用实例预设",isOn:Binding(get:{lighting.instance},set:lighting.setInstance)).toggleStyle(.checkbox)
            }
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                package
                if !lighting.useMetal { importedSettings }
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    Text("调整").fontWeight(.semibold)
                    MainLightSlider(lighting:lighting)
                    if lighting.useMetal { LightSlider(lighting:lighting,key:.saturation) }
                    AdjustmentActions(lighting:lighting,environment:environment).padding(.top,3)
                }.disabled(!lighting.enabled).id(lighting.previewID)
            }.padding(.horizontal,12).padding(.bottom,12)
        }.toggleStyle(.checkbox)
    }
}
