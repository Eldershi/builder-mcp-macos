import SwiftUI
import UniformTypeIdentifiers
import simd

private let toolList=[
    ("select","选择","cursorarrow"),("box","框选","rectangle.dashed"),("place","放置","plus.app"),
    ("replace","替换方块","arrow.left.arrow.right"),("erase","擦除","eraser.fill"),
    ("fill","批量放置","square.stack.3d.up.fill"),("pick","吸取方块","eyedropper.halffull")
]
extension View {
    @ViewBuilder func studioGlass<S:Shape>(_ shape:S)->some View {
        if #available(macOS 26.0,*) {self.glassEffect(.regular,in:shape)}
        else {self.background(.regularMaterial,in:shape)}
    }
}
struct EditorPanelSurface: ViewModifier {
    @Environment(\.colorScheme) var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius:18)
        content.background {
            ZStack {
                Color.clear.studioGlass(shape)
                shape.fill((scheme == .dark ? Color.black : Color.white).opacity(scheme == .dark ? 0.65 : 0.56))
            }
        }
    }
}
struct ArtView:View {
    let name:String, imageID:String, model:StudioModel
    @ObservedObject var art:BlockArt
    init(_ name:String,_ model:StudioModel, imageID:String? = nil){
        let id = imageID ?? name
        self.name=name;self.imageID=id;self.model=model;self.art=model.thumbnail(id)
    }
    var body:some View {
        Group {if let image=art.image {Image(nsImage:image).resizable().interpolation(.none).scaledToFit()} else {Color.clear}}
        .accessibilityHidden(true).onAppear{model.requestArt(name, id:imageID)}
    }
}
struct RoundAction<Content:View>:View {
    let label:String, selected:Bool, action:()->Void
    @ViewBuilder var content:()->Content
    var body:some View {
        Button(action:action){content().frame(width:34,height:34).background(selected ? Color.accentColor:Color.clear,in:Circle()).contentShape(Circle())}
            .buttonStyle(.plain).accessibilityLabel(label).help(label)
            .accessibilityAddTraits(selected ? .isSelected:[])
    }
}
struct StudioWorkspace:View {
    @ObservedObject var model:StudioModel
    @Environment(\.colorScheme) var scheme
    @StateObject private var emptyPreview = BlockArt()
    @AppStorage("builder.workspace.showHotbar") private var showHotbar = true
    @State private var statusHint = ""
    var body:some View {
        GeometryReader { geo in
            let left=model.library ? min(280,max(224,geo.size.width*0.19)) : 0
            let right=model.inspector ? min(280,max(240,geo.size.width*0.19)) : 0
            ZStack {
                BuildingCanvas(model:model)
                    .overlay(alignment:.top) {
                        ZStack {
                            Color.clear.studioGlass(Rectangle())
                            Rectangle().fill((scheme == .dark ? Color.black : Color.white).opacity(0.64))
                        }
                        .frame(height:model.titlebarHeight).clipped()
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .ignoresSafeArea()
                VStack(spacing:5) {
                    if model.state.rows("tabs").count>1 {tabs}
                    HStack(spacing:0) {
                        if model.library {BlockLibrary(model:model).frame(width:left-12).padding(.horizontal,6)}
                        ZStack {
                            VStack {HStack{Spacer();AxesWidget(world:model.world, model:model, canvasHeight:geo.size.height)};Spacer()}
                            if !model.freeView { HStack{Spacer();toolRail} }
                            VStack(spacing:5){Spacer()
                                if (showHotbar && model.state.flag("adding")) || !model.state.text("progress").isEmpty {Text(model.state.flag("adding") ? "从方块库选一种材料" : model.state.text("progress")).font(.caption).padding(5).background(.regularMaterial,in:Capsule())}
                                if !statusHint.isEmpty && !model.state.flag("adding") && model.state.text("progress").isEmpty {
                                    Text(statusHint).font(.caption).padding(.horizontal,9).padding(.vertical,4)
                                        .background(.regularMaterial,in:Capsule()).allowsHitTesting(false)
                                }
                                if model.freeView {
                                    Text("自由视角　·　Esc 退出").font(.system(size:12,weight:.medium))
                                        .padding(.horizontal,12).padding(.vertical,6)
                                        .background(.regularMaterial,in:Capsule())
                                        .allowsHitTesting(false)
                                } else if showHotbar { hotbar }
                            }
                        }.padding(8)
                        if model.inspector {InspectorPages(model:model).frame(width:right-12).padding(.horizontal,6)}
                    }
                }.padding(.vertical,6)
                if model.freeView {
                    Circle().fill(.white).frame(width:5,height:5)
                        .overlay(Circle().stroke(.black.opacity(0.72), lineWidth:1))
                        .allowsHitTesting(false).accessibilityHidden(true)
                        .ignoresSafeArea()
                }
                if model.state.isEmpty {ProgressView("正在打开建筑编辑器").padding(20).background(.regularMaterial,in:RoundedRectangle(cornerRadius:16))}
            }
        }
        .frame(minWidth:860,minHeight:520)
        .task(id: model.revision) {
            if model.revision > 0 { await model.environment.reloadTiles(revision: model.revision) }
        }
        .task(id:model.state.text("status")) {
            statusHint=model.state.text("status")
            do {try await Task.sleep(for:.seconds(2.4));statusHint=""} catch {}
        }
        .onChange(of:showHotbar){ _, visible in if !visible { model.send("cancelAdd") } }
        .toolbar {toolbar}
        .toolbarBackground(.hidden,for:.windowToolbar)
        .navigationTitle(model.state.text("title","Builder MCP"))
        .sheet(item:$model.sheet){ sheet in
            if sheet.id == "floor" { FloorPickerSheet(model: model) }
            else { StudioForms(model:model,sheet:sheet).id(sheet.id) }
        }
        .alert("Builder MCP",isPresented:Binding(get:{model.errorMessage != nil},set:{if !$0{model.errorMessage=nil}})){
            Button("好"){model.errorMessage=nil}
        } message:{Text(model.errorMessage ?? "")}
        .onDrop(of:[UTType.fileURL],isTargeted:nil){ providers in
            Task { @MainActor in
                var paths=[String]()
                for provider in providers {
                    let item:URL?=await withCheckedContinuation { cont in
                        provider.loadItem(forTypeIdentifier:UTType.fileURL.identifier,options:nil){ raw,_ in
                            let url=(raw as? URL) ?? (raw as? Data).flatMap{URL(dataRepresentation:$0,relativeTo:nil)}
                            cont.resume(returning:url)
                        }
                    }
                    if let path=item?.path{paths.append(path)}
                }
                if !paths.isEmpty {model.send("files",["paths":paths])}
            }
            return !providers.isEmpty
        }
    }
    @ToolbarContentBuilder var toolbar:some ToolbarContent {
        ToolbarItemGroup(placement:.navigation){
            Menu {Toggle("方块库",isOn:$model.library);Toggle("检查器",isOn:$model.inspector);Toggle("物品栏",isOn:$showHotbar)} label:{Image(systemName:"rectangle.split.3x1")}.help("面板显示").accessibilityLabel("面板显示")
            Menu {
                menuButton("自由视角","viewfinder") {
                    DispatchQueue.main.async { model.toggleFreeView() }
                }.disabled(model.state.flag("locked") || model.state.flag("adding"))
                Divider()
                menuButton("斜视角","cube.plane.bottom.right.detached"){model.send("view",["name":"angled"])}
                menuButton("等轴视角","cube.transparent"){model.send("view",["name":"isometric"])}
                menuButton("平视","horizon"){model.send("view",["name":"level"])}
                menuButton("查看天空","cloud.sun"){
                    model.environment.viewSky()
                }.disabled(model.state.flag("locked"))
                Divider()
                Picker("投影",selection:Binding(get:{model.state.text("projection","perspective")},set:{model.send("projection",["name":$0])})){
                    Text("透视").tag("perspective");Text("正交").tag("orthographic")
                }
            } label:{Image(systemName:"rotate.3d")}.help("拖动画布旋转，⇧ 拖动平移，Tab 进入自由视角").accessibilityLabel("视角")
            CanvasLightingButton(lighting:model.lighting)
            iconButton("聚焦建筑","scope"){model.send("frame")}
            iconButton(model.gridVisible ? "隐藏网格":"显示网格","grid"){model.toggleGrid()}
        }
        ToolbarItemGroup(placement:.primaryAction){
            Menu {
                menuButton("撤销","arrow.uturn.backward"){model.send("undo")}.disabled(!model.state.flag("undo"))
                menuButton("重做","arrow.uturn.forward"){model.send("redo")}.disabled(!model.state.flag("redo"))
                Divider();menuButton("复制选区","document.on.document"){model.send("copy")}.disabled(model.state.integer("selected")==0)
                menuButton("粘贴选区","document.on.clipboard"){model.send("paste")}.disabled(!model.state.flag("canPaste"))
                Button("选择全部"){model.send("all")};Button("操作快捷键…"){model.present("help")}
            } label:{Image(systemName:"arrow.uturn.backward")}.accessibilityLabel("编辑")
            Menu {
                Button(model.state.flag("recording") ? "结束录制":"录制操作"){model.send("record")}.disabled(model.state.flag("locked"))
                Button(model.state.flag("locked") ? "停止回放":"回放操作"){model.send("replay")}.disabled(!model.state.flag("canReplay") || model.state.flag("recording"))
            } label:{Image(systemName:model.state.flag("recording") ? "stop.circle":"record.circle")}.accessibilityLabel("录制与回放")
            iconButton("MCP 设置","point.3.filled.connected.trianglepath.dotted"){model.present("mcp")}
            Menu {
                Button("新建建筑"){model.send("new")};Button("打开建筑…"){model.send("open")};Button("保存建筑"){model.send("save")}
                Divider();formatButtons(model);Divider();Button("导出透明 PNG…"){model.send("png")}.disabled(model.state.integer("blockCount")==0)
            } label:{Image(systemName:"square.and.arrow.up.on.square")}.accessibilityLabel("文件与导出")
        }
    }
    var tabs:some View {
        ScrollView(.horizontal,showsIndicators:false){HStack{
            ForEach(model.state.rows("tabs"),id:\.selfID){row in HStack(spacing:4){
                Button(row.text("name")+(row.flag("dirty") ? " •":"")){model.send("tab",["id":row.text("id")])}
                iconButton("关闭 "+row.text("name"),"xmark"){model.send("close",["id":row.text("id")])}
            }.buttonStyle(.plain).padding(.horizontal,9).padding(.vertical,4).background(row.flag("active") ? Color.secondary.opacity(0.17):Color.clear,in:Capsule())}
        }}.padding(.horizontal)
    }
    var toolRail:some View {
        VStack(spacing:2){ForEach(toolList,id:\.0){tool in
            RoundAction(label:tool.1,selected:model.state.text("tool")==tool.0,action:{model.send("tool",["name":tool.0])}){
                Image(systemName:tool.2).foregroundStyle(model.state.text("tool")==tool.0 ? AnyShapeStyle(.white):AnyShapeStyle(.primary))}
            .disabled(["place","replace","fill"].contains(tool.0) && model.state.text("brush").isEmpty)
        }}.padding(4).studioGlass(Capsule()).disabled(model.state.flag("locked"))
    }
    var hotbar:some View {
        let slots=model.state.rows("slots")
        return HStack(spacing:1){
            ForEach(slots,id:\.slotIndex){slot in
                let index=slot.integer("slot")
                HotbarButton(art:model.thumbnail(slot.text("previewID")),label:slot.text("label"),selected:model.state.integer("selectedSlot")==index,action:{model.send("slot",["index":index])}){
                    ArtView(slot.text("name"),model,imageID:slot.text("previewID")).id(String(model.revision)+slot.text("previewID")).frame(width:27,height:27)}
                .draggable("slot:"+String(index))
                .dropDestination(for:String.self){ tokens,_ in drop(tokens,index:index)}
                .contextMenu{Button("移出快捷栏"){model.send("removeSlot",["index":index])}}
            }
            if slots.count<9 {HotbarButton(art:emptyPreview,label:"添加方块到快捷栏",selected:model.state.flag("adding"),action:{
                model.library=true;model.send("add");model.searchFocus+=1
            }){Image(systemName:"plus").foregroundStyle(Color.primary)}.dropDestination(for:String.self){tokens,_ in drop(tokens,index:-1)}}
        }.padding(4).studioGlass(Capsule()).disabled(model.state.flag("locked"))
    }
    func drop(_ tokens:[String],index:Int)->Bool {
        guard let token=tokens.first else{return false}
        if token.hasPrefix("slot:"),let from=Int(token.dropFirst(5)),index>=0 {model.send("dropSlot",["from":from,"index":index]);return true}
        if token.hasPrefix("block:"){model.send("dropSlot",["name":String(token.dropFirst(6)),"index":index]);return true}
        return false
    }
}
extension Dictionary where Key==String,Value==Any {
    var selfID:String{text("id")}
    var slotIndex:Int{integer("slot")}
    var fieldKey:String{text("key")}
}
func iconButton(_ label:String,_ symbol:String,action:@escaping ()->Void)->some View {
    Button(action:action){Image(systemName:symbol)}.help(label).accessibilityLabel(label)
}
func menuButton(_ label:String,_ symbol:String,action:@escaping ()->Void)->some View {
    Button(action:action){Label(label,systemImage:symbol)}
}
@MainActor @ViewBuilder func formatButtons(_ model:StudioModel)->some View {
    ForEach(structureFormats, id: \.extensionName) { format in
        Button(format.label + "…") { model.sheet = StudioSheet(id: "export", info: ["initialFormat": format.extensionName]) }
            .disabled(model.state.integer("blockCount") == 0)
    }
}
struct BlockLibrary:View {
    @ObservedObject var model:StudioModel
    @State private var filters=false
    @FocusState private var searchFocused:Bool
    let columns=Array(repeating:GridItem(.flexible(),spacing:4),count:3)
    var body:some View {
        VStack(spacing:8){
            HStack {Text("方块库").font(.headline);Spacer()
                Button{model.send("filter",["favorites": !model.state.flag("favoritesOnly")])}label:{Image(systemName:model.state.flag("favoritesOnly") ? "bookmark.fill":"bookmark")}.buttonStyle(.plain).accessibilityLabel("只显示收藏方块")
                Text(model.palette.count.formatted()).font(.caption).foregroundStyle(.secondary)
            }.padding([.top,.horizontal],12)
            ScrollView {
                LazyVGrid(columns:columns,spacing:5){
                    ForEach(model.palette){block in
                        ZStack(alignment:.topLeading){
                            Button{model.send("choose",["name":block.id])}label:{
                                VStack(spacing:2){ArtView(block.id,model).id(model.revision).frame(height:38)
                                    Text(block.name).font(.caption2).lineLimit(2).multilineTextAlignment(.center).frame(height:26,alignment:.top)}
                                .frame(maxWidth:.infinity).padding(.vertical,4)
                                .background(model.state.text("brush")==block.id ? Color.accentColor.opacity(0.23):Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:9))
                            }.buttonStyle(.plain).help(block.name+"\n"+block.id).draggable("block:"+block.id)
                            iconButton("收藏 "+block.name,block.favorite ? "bookmark.fill":"bookmark"){model.send("favorite",["name":block.id])}.font(.caption2).buttonStyle(.plain).padding(4)
                        }
                    }
                }.padding(5)
                if model.palette.isEmpty {Text(model.state.flag("packBusy") ? "正在加载方块…" : "没有匹配的方块").font(.caption).foregroundStyle(.secondary).padding()}
            }.frame(maxHeight:.infinity).background(.primary.opacity(0.035),in:RoundedRectangle(cornerRadius:10)).padding(.horizontal,6)
            HStack(spacing:5){
                HStack{Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索方块或 ID",text:$model.search).textFieldStyle(.plain).focused($searchFocused)
                        .onChange(of:model.search){_,v in model.send("filter",["query":v])}
                }.padding(.horizontal,10).frame(height:30).studioGlass(Capsule())
                Button {filters.toggle()} label: {
                    Image(systemName:"line.3.horizontal.decrease")
                        .foregroundStyle(filtersActive ? Color.accentColor : Color.primary)
                        .frame(width:30,height:30).contentShape(Circle())
                }.buttonStyle(.plain).studioGlass(Circle()).accessibilityLabel("筛选方块").help("类别、来源模组与画布高亮")
                    .popover(isPresented:$filters){filterPanel}
            }.padding([.bottom,.horizontal],9)
        }.modifier(EditorPanelSurface()).disabled(model.state.flag("locked"))
        .onChange(of:model.searchFocus){_,_ in searchFocused=true}
    }
    private var filtersActive:Bool {
        model.state.text("category","all") != "all" || !model.state.text("modId").isEmpty || model.state.flag("highlight")
    }
    var filterPanel:some View {
        Form {
            Section("材料筛选") {
            Picker("类别",selection:Binding(get:{model.state.text("category","all")},set:{model.send("filter",["category":$0])})){
                ForEach([("all","全部"),("stone","石材"),("wood","木材"),("nature","自然"),("decor","装饰")],id:\.0){Text($0.1).tag($0.0)}
            }
            Picker("来源模组",selection:Binding(get:{model.state.text("modId")},set:{model.send("filter",["modId":$0])})){
                Text("全部模组").tag("");ForEach(model.namespaces,id:\.self){Text($0).tag($0)}
            }
            }
            Section("画布") {
                Toggle("高亮匹配方块",isOn:Binding(get:{model.state.flag("highlight")},set:{model.send("filter",["highlight":$0])})).toggleStyle(.checkbox)
            }
            Button("清除筛选条件") {
                model.search = ""
                model.send("filter",["query":"","category":"all","modId":"","favorites":false])
            }.buttonBorderShape(.capsule)
        }.formStyle(.grouped).frame(width:305,height:238)
    }
}
