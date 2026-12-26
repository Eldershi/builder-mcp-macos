import SwiftUI

enum CloudSetting: String, CaseIterable {
    case useShader, amount, speed, height, scale, opacity, thickness, brightness, detail, rainVolume
    var title: String {
        switch self {
        case .useShader: "光影云"
        case .amount: "云量"
        case .speed: "移速"
        case .height: "高度"
        case .scale: "大小"
        case .opacity: "不透明度"
        case .thickness: "厚度"
        case .brightness: "亮度"
        case .detail: "细节"
        case .rainVolume: "雨声"
        }
    }
    var limit: ClosedRange<Double> {
        switch self {
        case .useShader: 0...1
        case .amount, .opacity, .rainVolume: 0...100
        case .speed: 0...300
        case .scale, .height: 25...250
        case .brightness, .thickness, .detail: 0...200
        }
    }
    func initial(_ id: Int) -> Double {
        switch self {
        case .useShader: 1
        case .amount: id == 0 ? 36 : 48
        case .opacity: id == 0 ? 88 : 100
        case .rainVolume: 32
        default: 100
        }
    }
}

struct CloudControls: View {
    @ObservedObject var environment: CanvasEnvironment
    let id: Int
    var compact: Bool = false
    var body: some View {
        let controls: [CloudSetting] = id == 0 ? [.amount,.height,.speed,.scale,.opacity] :
            [.amount,.height,.speed,.scale,.opacity,.thickness,.brightness,.detail]
        ForEach(controls, id: \.self) { key in
            PanelSlider(title: key.title, range: key.limit, value: Binding(
                get: { environment.cloud(id, key) }, set: { environment.setCloud(id, key, $0) }), compact: compact)
        }
    }
}

struct EnvironmentControls: View {
    @ObservedObject var environment: CanvasEnvironment
    @ObservedObject var lighting: CanvasLighting
    let model: StudioModel
    let addFloor: () -> Void
    @State private var targeting = false
    @Environment(\.colorScheme) private var scheme

    private func edit(_ tile: FloorTile) {
        model.sheet = StudioSheet(id: "floor", info: ["editFloor": tile.id])
    }
    private var backgrounds: some View {
        let current: CanvasBackdrop = environment.backdrop == .system ? (scheme == .dark ? .black : .white) : environment.backdrop
        let choices: [CanvasBackdrop] = [.skybox, .black, .white, .graphite, .mist, .sky, .midnight]
        return PreviewStrip(selection: current) {
            ForEach(choices, id: \.self) { item in
                PreviewButton(title: item.title, selected: current == item, action: { environment.setBackdrop(item) }) {
                    if let c = item.rgb(customColor: environment.customColor) {
                        Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
                    } else {
                        LinearGradient(colors: [Color(red:0.10, green:0.36, blue:0.83),
                                                Color(red:0.34, green:0.68, blue:0.99),
                                                Color(red:0.86, green:0.94, blue:1)],
                                       startPoint:.top, endPoint:.bottom)
                        RadialGradient(stops: [.init(color:.white, location:0.0),
                                               .init(color:.white, location:0.145),
                                               .init(color:Color(red:1,green:0.96,blue:0.75), location:0.165),
                                               .init(color:.white.opacity(0.48), location:0.28),
                                               .init(color:.white.opacity(0.0), location:1)],
                                       center: UnitPoint(x:0.32,y:0.36), startRadius:0, endRadius:29)
                    }
                }.id(item)
            }
        }
    }

    private var floors: some View {
        PreviewStrip(selection: environment.floorID) {
            ForEach(environment.tiles) { tile in
                PreviewButton(title: tile.title, selected: tile.id == environment.floorID, action: { environment.select(tile) }) {
                    Color.secondary.opacity(0.12)
                    if let image = tile.image {
                        // A full top-down repeat stays centered, with neighboring tiles continuing at either edge.
                        HStack(spacing:0) {
                            ForEach(0..<3) { _ in
                                Image(nsImage:image).resizable().interpolation(.none).scaledToFill().frame(width:45,height:45)
                            }
                        }.fixedSize()
                    } else if environment.pending.contains(tile.id) {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName:tile.unavailable ? "exclamationmark.triangle" : "nosign").foregroundStyle(.secondary)
                    }
                }.id(tile.id).contextMenu {
                    if tile.custom {
                        Button("编辑地板…") { edit(tile) }
                        Button("移除地板",role:.destructive) { environment.remove(tile) }
                    }
                }
            }
        }.background(targeting ? Color.accentColor.opacity(0.24) : .clear, in:RoundedRectangle(cornerRadius:9))
            .dropDestination(for: String.self) { values, _ in environment.drop(values.first) }
                isTargeted: { targeting = $0 }
    }
    private var conditions: some View {
        VStack(alignment:.leading,spacing:11) {
            Text("环境").fontWeight(.semibold)
            DayTimeControl(minutes: Binding(get: { environment.minutes }, set: environment.setTime))
            HStack(spacing: 18) {
                Text("天气")
                PanelTabs(items:[(SkyCondition.clear,"晴朗","sun.max.fill"),(.cloudy,"多云","cloud.sun.fill"),(.rainy,"阴雨","cloud.rain.fill")],
                          selection:Binding(get:{environment.weather},set:environment.setWeather))
            }
            if environment.weather == .rainy {
                PanelSlider(title:"雨声", range:0...100, value:Binding(get:{environment.cloud(-1,.rainVolume)},set:{environment.setCloud(-1,.rainVolume,$0)}))
            }

        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            Text("背景").fontWeight(.semibold)
            backgrounds
            if environment.backdrop == .skybox {
                let id = environment.cloudSource(lighting)
                if id == 0 {
                    PanelSlider(title:"云量",range:0...100,value:Binding(
                        get:{environment.cloud(0,.amount)},set:{environment.setCloud(0,.amount,$0)}))
                }
                HStack(spacing:6) {
                    Button("查看天空",action:environment.viewSky)
                        .disabled(model.state.flag("locked"))
                    Button(action:environment.editClouds) {
                        Image(systemName:"slider.horizontal.3")
                    }.frame(width:40).accessibilityLabel("调整云层").help(id == 0 ? "调整方块云…" : "调整光影云…")
                    Button("重置") { environment.resetClouds(id) }
                        .frame(maxWidth:72).disabled(!environment.hasCloudChanges(id)).help("重置云层")
                }.buttonStyle(AdjustmentButtonStyle())
            }
            Divider()
            HStack {
                Text("地板").fontWeight(.semibold)
                Spacer()
                InspectorToolGroup(width: environment.floor.custom ? 36 : 26) {
                    if environment.floor.custom {
                        iconButton("编辑地板","pencil") { edit(environment.floor) }
                        Divider().frame(height: 14)
                    }
                    iconButton("添加地板","plus",action:addFloor)
                }.disabled(model.revision <= 0)
            }
            floors
            if environment.floor.patch != nil {
                FloorSizeControl(environment: environment)
            }
            Divider()
            conditions
        }
    }
}

private struct PreviewStrip<ID: Hashable, Content: View>: View {
    let selection: ID
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8, content:content)
            }
            .scrollIndicators(.never).frame(height:45)
            .onAppear { proxy.scrollTo(selection) }
            .onChange(of:selection) { _, selected in
                withAnimation(.easeOut(duration:0.18)) { proxy.scrollTo(selected) }
            }
        }
    }
}

private struct PreviewButton<Content: View>: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius:8,style:.continuous)
        Button(action:action) {
            ZStack(content:content)
                .frame(width:70,height:45).clipShape(shape).contentShape(shape)
                .overlay(alignment:.bottomTrailing) {
                    if selected {
                        Image(systemName:"checkmark").font(.system(size:9,weight:.bold)).foregroundStyle(.white)
                            .frame(width:16,height:16).background(.black.opacity(0.65),in:Circle()).padding(4)
                    }
                }
        }.buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FloorSizeControl: View {
    @ObservedObject var environment: CanvasEnvironment
    @State private var lastWidth = 16
    @State private var draft: String?
    @FocusState private var editing: Bool

    private var choices: [Int] { environment.sizes.filter { $0 > 0 } }
    private var width: Int { environment.effectiveSize }

    private func nearest(_ request: Int) -> Int {
        choices.min { abs($0 - request) < abs($1 - request) } ?? 0
    }

    private var automatic: Binding<Bool> {
        Binding(get: { width == 0 }, set: { on in
            draft = nil
            if on { lastWidth = width }
            environment.setSize(on ? 0 : nearest(lastWidth))
        })
    }

    private func commit() {
        defer { draft = nil }
        guard width > 0, let text = draft, let input = Int(text.trimmingCharacters(in:.whitespaces)) else { return }
        let next = nearest(max(1,input))
        if next != width { environment.setSize(next) }
    }

    var body: some View {
        Toggle("自动调整大小",isOn: automatic).toggleStyle(.checkbox).disabled(choices.isEmpty)
        if let index = choices.firstIndex(of: width) {
            HStack(spacing: 3) {
                Text("大小")
                Spacer()
                TextField("地板大小",text:Binding(get: { draft ?? String(width) },set: { draft = $0 }))
                    .textFieldStyle(.plain).monospacedDigit().multilineTextAlignment(.trailing)
                    .focused($editing).padding(.horizontal,6).frame(width:56).panelValueField()
                    .onSubmit { commit(); editing = false }
                    .onChange(of:editing) { _,active in if !active { commit() } }
                    .onChange(of:width) { _,_ in draft = nil }
                    .help("按重复单元对齐地板边长")
                Stepper("地板大小",value:Binding(get: {index},set: { i in
                    guard choices.indices.contains(i) else { return }
                    draft = nil
                    environment.setSize(choices[i])
                }),in:0...(choices.count - 1))
                    .labelsHidden().controlSize(.regular).fixedSize()
                    .accessibilityValue(String(width))
            }
        }
    }
}
