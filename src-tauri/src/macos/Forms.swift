import SwiftUI
import UniformTypeIdentifiers

let structureFormats: [(extensionName: String, label: String)] = [
    ("nbt", "Create 蓝图与 Java 版结构 (.nbt)"),
    ("litematic", "Litematica 投影 (.litematic)"),
    ("schem", "WorldEdit 蓝图 (.schem)"),
    ("mcstructure", "基岩版结构 (.mcstructure)")
]

struct StudioForms:View {
    @ObservedObject var model:StudioModel
    let sheet:StudioSheet
    @Environment(\.dismiss) var dismiss
    @State private var name=""
    @State private var version=0
    @State private var format="litematic"
    @State private var pickingPack = false
    @State private var pickKind = "archive"
    @State private var port=0
    @State private var advanced = false
    @State private var selectedPack: String?
    @State private var entity=[String:String]()
    @State private var patterns=[BannerPattern]()
    var title:String {
        ["packs":"全局资源包","project":"项目设置","mcp":"MCP 设置","help":"操作快捷键","brush":"方块属性","entity":entityTitle(model.state.text("entityKind")),"unsaved":"保存更改？","format":"选择保存格式","export":"导出建筑"][sheet.id] ?? "Builder MCP"
    }
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            Text(title).font(.title2.bold()).padding(.horizontal,22).padding(.top,18).padding(.bottom,12)
            Group {
                switch sheet.id {
                case "project":
                    Form { Section("建筑文档") {
                        TextField("项目名称",text:$name)
                    } }
                case "mcp": mcpForm
                case "help": help
                case "packs": packs
                case "brush":
                    Form { Section(model.state.text("brushLabel","方块状态")) {
                        ForEach(model.state.rows("brushOptions"),id:\.fieldKey){p in
                            PropertyEditor(field:p){model.send("brushProperty",["key":p.fieldKey,"value":$0])}
                        }
                    } }
                case "entity": entityForm
                case "unsaved","format","export":
                    Form {
                        if sheet.id=="unsaved" { Text("在"+sheet.info.text("operation")+"前保存「"+sheet.info.text("name")+"」的修改？") }
                        if sheet.info.text("format").isEmpty {
                            Picker("文件格式",selection:$format){
                                ForEach(structureFormats, id: \.extensionName) { item in
                                    Text(item.label).tag(item.extensionName)
                                }
                                if sheet.id=="export" {Text("透明 PNG 图片").tag("png")}
                            }
                        }
                        if sheet.id=="export" && format != "mcstructure" && format != "png" {
                            Picker("Java 版导出版本",selection:$version){
                                if !model.versions.contains(where:{$0.1==version}){Text(String(version)).tag(version)}
                                ForEach(model.versions,id:\.1){Text($0.0).tag($0.1)}
                            }
                        }
                    }
                default: EmptyView()
                }
            }.formStyle(.grouped).frame(maxWidth:.infinity,maxHeight:.infinity)
            Divider()
            HStack {
                if sheet.id=="unsaved" {Button("不保存",role:.destructive){answer("discard")}}
                Spacer()
                if ["project","entity","unsaved","format","export"].contains(sheet.id) {
                    Button("取消",role:.cancel){answer("cancel")}.keyboardShortcut(.cancelAction)
                    Button(["project","entity"].contains(sheet.id) ? "应用" : sheet.id=="export" ? "导出" : "保存"){apply()}
                        .keyboardShortcut(.defaultAction)
                        .disabled(sheet.id=="project" && name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                } else {Button("完成"){dismiss()}.keyboardShortcut(.defaultAction)}
            }.padding(.horizontal,20).padding(.vertical,12)
        }
        .frame(width:sheet.id=="packs" ? 600 : sheet.id=="mcp" ? 510 : 440,
               height:min(preferredHeight,(model.window?.screen?.visibleFrame.height ?? 760)-86))
        .fileImporter(isPresented:$pickingPack, allowedContentTypes: pickKind == "archive"
            ? [UTType.zip,UTType(filenameExtension:"jar") ?? .data] : [.folder],
            allowsMultipleSelection:pickKind == "archive") { result in
                switch result {
                case .success(let urls):
                    do {
                        if pickKind=="instance", let root=urls.first {
                            let paths=try InstanceResourcePacks.sources(at:root)
                            model.send("import",["kind":"instance","paths":paths])
                        } else {
                            model.send("import", ["kind":pickKind,"paths":urls.map(\.path)])
                        }
                    } catch { model.errorMessage=error.localizedDescription }
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError {model.errorMessage=error.localizedDescription}
                }
            }
        .buttonBorderShape(.capsule)
        .interactiveDismissDisabled(["unsaved","format"].contains(sheet.id))
        .onAppear {
            if sheet.id=="export", let initial=sheet.info["initialFormat"] as? String { format=initial }
            name=model.state.text("name");version=model.state.integer("dataVersion");port=model.state.object("mcp").integer("port")
            let data=model.state.object("entity")
            entity=data.compactMapValues{value in value is String || value is NSNumber ? String(describing:value):nil}
            patterns=data.rows("patterns").map{BannerPattern(pattern:$0.text("pattern"),color:$0.text("color"))}
        }
    }
    func answer(_ choice:String) {
        if ["unsaved","format"].contains(sheet.id){model.send("prompt",["choice":choice,"format":format])}
        dismiss()
    }
    func apply(){
        switch sheet.id {
        case "project":model.send("metadata",["name":name,"version":version])
        case "export":
            if format=="png"{model.send("png")}else{model.send("exportCopy",["format":format,"version":version])}
        case "entity":
            var value:Payload=entity
            let kind=model.state.text("entityKind")
            if kind=="banner"{value=["patterns":patterns.map{["pattern":$0.pattern,"color":$0.color]}]}
            if kind=="jigsaw"{
                for key in ["placement_priority","selection_priority"] {
                    guard let n=Int32(entity[key] ?? "") else{model.errorMessage="优先级需要 32 位整数。";return}
                    value[key]=Int(n)
                }
            }
            if value.text("lootTableSeed").isEmpty{value.removeValue(forKey:"lootTableSeed")}
            model.send("entity",["value":kind=="chest" && value.text("lootTable").isEmpty ? NSNull() as Any:value as Any])
        default:answer("save");return
        }
        dismiss()
    }
    var preferredHeight: CGFloat {
        switch sheet.id {
        case "packs": return 505
        case "mcp": return advanced ? 550 : 432
        case "help": return 525
        case "entity": return model.state.text("entityKind") == "chest" ? 255 : 445
        case "brush": return min(508, max(216, 158 + CGFloat(model.state.rows("brushOptions").count)*43))
        case "export": return 266
        case "unsaved","format": return 225
        default: return 245
        }
    }
    func copyText(_ value:String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value,forType:.string)
    }
    var mcpForm:some View {
        let config=model.state.object("mcp"),url=config.text("url"),error=config.text("error")
        let ready = !url.isEmpty && error.isEmpty
        return Form {
            Section("本机连接") {
                LabeledContent("服务状态",value:ready ? "已就绪" : error.isEmpty ? "正在连接…" : "连接失败")
                if !error.isEmpty {Text(error).foregroundStyle(.red).textSelection(.enabled)}
                LabeledContent("服务器地址") {
                    Text(url.isEmpty ? "—" : url).font(.callout.monospaced()).textSelection(.enabled)
                    iconButton("复制地址","document.on.document"){copyText(url)}.buttonStyle(.borderless).disabled(!ready)
                }
            }
            Section("访问权限") {
                Picker("客户端可以",selection:Binding(get:{model.state.text("mcpAccess","disabled")},set:{model.send("mcp",["access":$0])})) {
                    Text("不允许访问").tag("disabled");Text("读取建筑").tag("read_only");Text("读取和编辑建筑").tag("read_write")
                }.disabled(!ready)
                Toggle("允许客户端在本次使用中导入资源包",isOn:Binding(get:{model.state.flag("allowMcpPackImport")},set:{model.send("mcp",["allowPackImport":$0])})).toggleStyle(.checkbox)
                    .disabled(!ready || model.state.text("mcpAccess") != "read_write")
            }
            Section {
                DisclosureGroup("连接选项",isExpanded:$advanced) {
                    LabeledContent("本机端口") {
                        TextField("端口",value:$port,format:.number.grouping(.never)).labelsHidden().frame(width:70)
                        Button("应用"){model.send("mcp",["port":port])}
                            .disabled(!(1...65535).contains(port) || port==config.integer("port"))
                    }
                    LabeledContent("Codex") {
                        Button("复制配置命令"){copyText("codex mcp add buildermcp --url "+url)}.disabled(!ready)
                    }
                }
            }
        }.onChange(of:config.integer("port")){ _, next in if next>0 {port=next} }
    }
    func pick(_ kind:String){pickKind=kind;pickingPack=true}
    var packs:some View {
        let items=model.state.rows("packs"),ids=items.map{$0.selfID},active=items.first{$0.selfID==selectedPack}
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("加载顺序").font(.headline);Text(String(items.count)).foregroundStyle(.secondary)
                Spacer()
                Menu("导入…") {
                    Button("选取 ZIP 或 JAR 文件…"){pick("archive")}
                    Button("选取解包目录…"){pick("folder")}
                    Button("扫描压缩包文件夹…"){pick("archive-folder")}
                    Divider()
                    Button("从整合包实例导入…"){pick("instance")}
                }.fixedSize().disabled(model.state.flag("packBusy"))
            }
            Text("上方资源优先。选择资源包后可调整顺序、重新加载或移除。").font(.caption).foregroundStyle(.secondary)
            List(selection:$selectedPack) {
                ForEach(items,id:\.selfID){pack in
                    HStack {
                        Text(pack.text("name")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if !pack.text("error").isEmpty {Text("加载失败").foregroundStyle(.red)}
                        else if !pack.flag("loaded"){Text("待加载").foregroundStyle(.secondary)}
                    }.frame(minHeight:22).tag(pack.selfID)
                }
                .onMove { offsets, destination in
                    var order=ids; order.move(fromOffsets:offsets,toOffset:destination);model.send("order",["ids":order])
                }
            }.listStyle(.inset(alternatesRowBackgrounds:true))
             .overlay { if items.isEmpty {ContentUnavailableView("尚未导入资源包",systemImage:"shippingbox")} }
             .disabled(model.state.flag("packBusy"))
            HStack {
                ControlGroup {
                    iconButton("提高优先级","chevron.up"){if let id=selectedPack{movePack(ids,id,-1)}}.disabled(active==nil || ids.first==selectedPack)
                    iconButton("降低优先级","chevron.down"){if let id=selectedPack{movePack(ids,id,1)}}.disabled(active==nil || ids.last==selectedPack)
                }.fixedSize()
                Spacer()
                Button("重新加载"){if let id=selectedPack{model.send("reload",["id":id])}}.disabled(active==nil)
                Button("移除"){if let id=selectedPack{model.send("removePack",["id":id]);selectedPack=nil}}.disabled(active==nil)
            }.disabled(model.state.flag("packBusy"))
            if model.state.flag("packBusy") {
                HStack {ProgressView().controlSize(.small);Text(model.state.text("packProgress","正在加载…")).lineLimit(2)}
                    .font(.caption)
            } else if let active {
                Text(active.text("error").isEmpty ? active.text("path") : active.text("error")).font(.caption)
                    .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(active.text("path"))
            }
        }.padding(.horizontal,20).padding(.bottom,14)
    }
    func movePack(_ ids:[String],_ id:String,_ delta:Int){
        var order=ids;guard let i=ids.firstIndex(of:id),ids.indices.contains(i+delta)else{return}
        order.swapAt(i,i+delta);model.send("order",["ids":order])
    }
    var help:some View {
        let tools = [("选择 / 多选","V / ⇧ 点按"),("框选 / 批量放置","B / G"),
                     ("放置 / 替换 / 擦除 / 吸取","P / R / E / I"),("工作材料 / 搜索方块","1–9 / /")]
        let camera = [("旋转视角","拖动画布或坐标轴，双指滑动"),("平移","⇧ 拖动或 ⇧ 双指滑动"),
                      ("指针处缩放","滚轮或双指捏合"),("平视 / 查看天空","工具栏的「视角」菜单"),("聚焦建筑","F")]
        let editing = [("撤销 / 重做","⌘Z / ⇧⌘Z"),("复制 / 粘贴选区","⌘C / ⌘V"),("全选 / 删除","⌘A / Delete")]
        let documents = [("新建 / 打开 / 保存 / 关闭","⌘N / ⌘O / ⌘S / ⌘W"),("项目设置 / 导出","⌘, / ⇧⌘E"),
                         ("资源包 / MCP 设置","⇧⌘P / ⇧⌘M")]
        return Form {
            Section("建筑工具") {ForEach(tools,id:\.0){row in LabeledContent(row.0,value:row.1)}}
            Section("视角") {ForEach(camera,id:\.0){row in LabeledContent(row.0,value:row.1)}}
            Section("自由视角") {
                LabeledContent("进入 / 退出",value:"画布中按 Tab，或按 Esc 退出")
                LabeledContent("移动 / 转头",value:"W A S D / 移动鼠标")
                LabeledContent("上升 / 下降",value:"空格 / ⇧")
            }
            Section("编辑") {ForEach(editing,id:\.0){row in LabeledContent(row.0,value:row.1)}}
            Section("文档与设置") {ForEach(documents,id:\.0){row in LabeledContent(row.0,value:row.1)}}
        }
    }
    @ViewBuilder var entityForm:some View {
        let kind=model.state.text("entityKind")
        if kind=="banner"{
            Form { Section("图案顺序") {
                ForEach($patterns){$p in
                    HStack {
                        TextField("图案 ID",text:$p.pattern).labelsHidden().accessibilityLabel("图案 ID")
                        Picker("颜色",selection:$p.color){ForEach(model.dyes,id:\.self){Text($0).tag($0)}}.labelsHidden().fixedSize()
                        iconButton("移除图案","minus.circle"){patterns.removeAll{$0.id==p.id}}.buttonStyle(.borderless)
                    }
                }
                Button("添加图案"){patterns.append(BannerPattern(pattern:"minecraft:stripe_top",color:"white"))}.disabled(patterns.count>=16)
            } }
        }else{
            let fields = kind=="chest" ? [("lootTable","战利品表 ID"),("lootTableSeed","战利品种子")]:[("name","名称"),("target","目标名称"),("pool","目标池"),("final_state","替换为"),("joint","连接方式"),("selection_priority","选择优先级"),("placement_priority","放置优先级")]
            Form{ForEach(fields,id:\.0){f in
                let binding=Binding(get:{entity[f.0] ?? ""},set:{entity[f.0]=$0})
                if f.0=="joint"{Picker(f.1,selection:binding){Text("对齐").tag("aligned");Text("可滚动").tag("rollable")}}
                else {TextField(f.1,text:binding)}
            }}
        }
    }
}
struct BannerPattern:Identifiable {let id=UUID();var pattern:String,color:String}
