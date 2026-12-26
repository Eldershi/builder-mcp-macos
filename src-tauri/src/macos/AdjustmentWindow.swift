import SwiftUI
import AppKit

@MainActor final class AdjustmentWindow: NSObject, NSWindowDelegate {
    private weak var model: StudioModel?
    private var panel: NSPanel?
    private let readout = HistogramReadout()
    private let sky: Bool
    init(sky: Bool = false) { self.sky = sky; super.init() }

    func show(for model: StudioModel) {
        if let panel {
            panel.deminiaturize(nil)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        self.model = model
        let owner = model.window
        let screen = (owner?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x:0,y:0,width:1024,height:768)
        let host = owner?.frame ?? screen
        let height = min(sky ? (model.environment.cloudSource(model.lighting) == 0 ? 242 : 330) : 540,screen.height-48)
        let window = NSPanel(contentRect:NSRect(x:0,y:0,width:354,height:height),
                             styleMask:[.titled,.closable,.miniaturizable,.utilityWindow,.resizable],
                             backing:.buffered,defer:false)
        window.title = sky ? "调整云层" : "调整光影"
        window.isFloatingPanel = true
        window.hidesOnDeactivate = true
        window.collectionBehavior = [.fullScreenAuxiliary,.moveToActiveSpace]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width:330,height:min(sky ? 242 : 390,height))
        window.contentMaxSize = NSSize(width:480,height:sky ? 350 : 720)
        func install<V:View>(_ content: V) {
            let view = NSHostingView(rootView:content)
            view.sizingOptions = []
            window.contentView = view
        }
        if sky {
            install(SkyAdjustmentEditor(lighting:model.lighting,environment:model.environment))
        } else {
            install(AdjustmentEditor(lighting:model.lighting,environment:model.environment,readout:readout))
        }
        let left = min(screen.maxX-window.frame.width-8, max(screen.minX+8,host.minX+16))
        window.setFrameTopLeftPoint(NSPoint(x:left,y:min(screen.maxY-8,max(screen.minY+window.frame.height,host.midY+window.frame.height/2))))
        if !sky { window.setFrameAutosaveName("BuilderLightAdjustment") }
        panel = window
        if let owner {
            NotificationCenter.default.addObserver(self,selector:#selector(close),name:NSWindow.willCloseNotification,object:owner)
        }
        observe()
        window.makeKeyAndOrderFront(nil)
    }

    private func observe() {
        guard !sky else { return }
        model?.canvas?.observeHistogram { [weak self] sample in self?.readout.sample = sample }
    }
    @objc func close() { panel?.close() }
    func windowDidMiniaturize(_ notification: Notification) { if !sky { model?.canvas?.observeHistogram(nil) } }
    func windowDidDeminiaturize(_ notification: Notification) { observe() }
    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        if !sky { model?.canvas?.observeHistogram(nil) }
        panel?.delegate = nil
        panel = nil
        readout.sample = nil
        model = nil
    }
}

private struct SkyAdjustmentEditor: View {
    @ObservedObject var lighting: CanvasLighting
    @ObservedObject var environment: CanvasEnvironment
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            let id = environment.cloudSource(lighting)
            Text(id == 0 ? "方块云" : "光影云").fontWeight(.semibold)
            ScrollView {
                VStack(spacing:5) {
                    CloudControls(environment:environment,id:id,compact:true)
                }.id(id)
            }
            Button("重置") { environment.resetClouds(id) }
                .buttonStyle(AdjustmentButtonStyle())
                .disabled(!environment.hasCloudChanges(id))
        }.padding(14).font(.system(size:13))
    }
}

private struct AdjustmentEditor: View {
    @ObservedObject var lighting: CanvasLighting
    @ObservedObject var environment: CanvasEnvironment
    let readout: HistogramReadout
    @State private var section = "tone"
    @State private var source = "LIGHT_"
    @State private var phase = ""
    private var sections: [(String,String,String)] {
        var items = [("tone","调整",""),("color","颜色","")]
        if lighting.isBSL { items.append(("curve","曲线","")) }
        if environment.backdrop == .skybox { items.append(("cloud","云层","")) }
        return items
    }
    private func basic(_ key: LightParameter, tint: Color? = nil) -> some View {
        LightSlider(lighting:lighting,key:key,compact:true,tint:tint)
    }
    private func control(_ key:String, _ title:String, _ limits:ClosedRange<Double>, _ places:Int = 2, tint:Color? = nil) -> some View {
        PanelSlider(title:title,range:limits,value:Binding(get:{lighting.tuning[bsl:key]},set:{lighting.setBSL(key,$0)}),
                    decimals:places,unit:"",tint:tint,compact:true)
            .contextMenu { Button("还原"+title) { lighting.setBSL(key,Double(lighting.tuning.baseline[key] ?? 0)) } }
    }

    private var currentPhase: String {
        switch environment.minutes {
        case 313..<447: "M"
        case 447..<994: "D"
        case 994..<1128: "E"
        default: "N"
        }
    }
    private var prefix: String {
        source + (["LIGHT_", "AMBIENT_"].contains(source) ? (phase.isEmpty ? currentPhase : phase) : "")
    }
    private var palette: some View {
        VStack(spacing:5) {
            HStack(spacing:6) {
                PanelMenu(label:"光源",choices:[("LIGHT_","直射光"),("AMBIENT_","环境光"),("BLOCKLIGHT_","方块光"),("MINLIGHT_","最低光照")],value:$source,full:true)
                if source == "LIGHT_" || source == "AMBIENT_" {
                    PanelMenu(label:"调色时段",choices:[("","当前"),("M","清晨"),("D","白天"),("E","黄昏"),("N","夜间")],value:$phase).fixedSize()
                }
                Circle().fill(Color(red:lighting.tuning[bsl:prefix+"R"]/255,green:lighting.tuning[bsl:prefix+"G"]/255,blue:lighting.tuning[bsl:prefix+"B"]/255))
                    .frame(width:21,height:21).accessibilityHidden(true)
            }
            Group {
                control(prefix+"R","红",0...255,0,tint:.red)
                control(prefix+"G","绿",0...255,0,tint:.green)
                control(prefix+"B","蓝",0...255,0,tint:.blue)
                control(prefix+"I","强度",source == "MINLIGHT_" ? 0...1 : 0.05...4)
            }.id(prefix)
        }
    }

    @ViewBuilder private var details: some View {
        switch section {
        case "color":
            basic(.red,tint:.red)
            basic(.green,tint:.green)
            basic(.blue,tint:.blue)
            if lighting.isBSL { Divider().padding(.vertical,4); palette }
        case "curve" where lighting.isBSL:
            control("TONEMAP_LOWER_CURVE","暗部曲线",0.5...1.5)
            control("TONEMAP_UPPER_CURVE","亮部曲线",0.5...1.5)
            Divider().padding(.vertical,4)
            control("TONEMAP_WHITE_CURVE","白点曲线",1...4)
            control("TONEMAP_WHITE_PATH","白点过渡",0...4)
            control("VIGNETTE_STRENGTH","暗角",0...1.41)
        case "cloud" where environment.backdrop == .skybox:
            ShaderCloudToggle(environment:environment,id:lighting.previewID).padding(.leading,26)
            CloudControls(environment:environment,id:lighting.previewID,compact:true)
                .disabled(environment.cloud(lighting.previewID,.useShader) == 0)
        default:
            MainLightSlider(lighting:lighting,compact:true)
            basic(.contrast)
            basic(.saturation)
            Divider().padding(.vertical,4)
            basic(.warmth)
            if lighting.isBSL {
                control("VIBRANCE","自然饱和度",0...2)
                basic(.brightness)
            }
            if ![21,24].contains(lighting.style.id) { basic(.bloom) }
            if lighting.isBSL { control("BLOOM_RADIUS","泛光半径",1...3,0) }
        }
    }

    var body: some View {
        VStack(spacing:12) {
            LightLevelsView(readout:readout,levels:Binding(get:{ lighting.tuning.levels },set:lighting.setLevels))
                .padding(.horizontal,14)
            Divider()
            PanelTabs(items:sections,selection:$section)
            ScrollView {
                VStack(alignment:.leading,spacing:5) { details }
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.vertical,2)
            }.id(section)
            AdjustmentActions(lighting:lighting,environment:environment,inWindow:true)
        }
        .padding(.horizontal,18).padding(.vertical,15)
        .font(.system(size:13))
        .disabled(!lighting.enabled || !lighting.useMetal)
        .onChange(of:lighting.previewID) { _,_ in section = "tone"; readout.sample = nil }
        .onChange(of:environment.backdrop) { _,mode in
            if mode != .skybox && section == "cloud" { section = "tone" }
        }
    }
}
