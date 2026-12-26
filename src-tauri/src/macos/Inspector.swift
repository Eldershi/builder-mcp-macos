import SwiftUI

struct InspectorView:View {
    @ObservedObject var model:StudioModel
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    if model.state.integer("selected")>0 {
                        heading("选中方块")
                        Text(model.state.text("label").isEmpty ? "已选中多种方块":model.state.text("label")).font(.body)
                        ForEach(model.state.rows("properties"),id:\.fieldKey){p in PropertyEditor(field:p){model.send("selectionProperty",["key":p.fieldKey,"value":$0])}}
                        if !model.state.text("entityKind").isEmpty {Button(entityTitle(model.state.text("entityKind"))+"…"){model.present("entity")}}
                        Divider()
                        heading("选区变换")
                        TransformFields(model:model)
                        Divider()
                    }
                    EnvironmentControls(environment: model.environment, lighting: model.lighting, model: model) { model.present("floor") }
                    Divider()
                    HStack {
                        heading("工作平面")
                        Spacer()
                        AxisField(label:"工作平面",value:Binding(get:{model.state.integer("layer")},set:{model.send("layer",["value":$0])}),range:-1000000...1000000)
                            .frame(width: 104)
                    }
                }.padding(.horizontal,12).padding(.bottom,12)
            }.frame(maxHeight:.infinity)
            Divider()
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text("资源包").font(.system(size:13,weight:.semibold))
                    Text("\(model.state.rows("packs").count) 个").foregroundStyle(.secondary)
                    Spacer()
                    Button("管理…"){model.present("packs")}.accessibilityLabel("管理资源包")
                }
                if !model.state.text("packProgress").isEmpty {
                    Text(model.state.text("packProgress")).foregroundStyle(.secondary).lineLimit(2)
                }
            }.padding(.horizontal,12).padding(.vertical,9)
        }.buttonBorderShape(.capsule).disabled(model.state.flag("locked"))
    }
    func heading(_ title:String)->some View {Text(title).font(.system(size:13,weight:.semibold))}
}
func entityTitle(_ kind:String)->String {["banner":"旗帜图案","jigsaw":"拼图方块参数","chest":"箱子战利品"][kind] ?? "方块实体"}
struct PropertyEditor:View {
    let field:Payload, change:(String)->Void
    @State private var draft=""
    var body:some View {
        let values=field["options"] as? [String] ?? [],key=field.fieldKey,current=field.text("value")
        if values.isEmpty {
            TextField(key,text:$draft,prompt:Text("混合值")).textFieldStyle(.plain).padding(.horizontal,9).panelValueField().onSubmit{change(draft)}
                .onAppear{draft=current}.onChange(of:current){_,v in draft=v}
        } else {
            let choices = (values.contains(current) ? [] : [current]) + values
            HStack {
                Text(key).lineLimit(1)
                Spacer(minLength:4)
                PanelMenu(label:key,choices:choices.map { ($0,$0.isEmpty ? "混合值":$0) },
                          value:Binding(get:{current},set:change))
                    .fixedSize().disabled(values.count==1 && current==values.first)
            }
        }
    }
}
struct InspectorToolGroup<Content: View>: View {
    let width: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 0) { content() }
            .buttonStyle(ToolStyle(width: width))
            .frame(height: 26)
            .background(.secondary.opacity(0.12), in: Capsule())
            .clipShape(Capsule())
    }

    private struct ToolStyle: ButtonStyle {
        let width: CGFloat
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.system(size: 13, weight: .medium))
                .frame(width: width, height: 26).contentShape(Rectangle())
                .background(.primary.opacity(configuration.isPressed ? 0.12 : 0))
                .opacity(enabled ? 1 : 0.34)
        }
    }
}

struct AxisField: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    private var bounded: Binding<Int> {
        Binding(get: {value}, set: {value = min(range.upperBound, max(range.lowerBound, $0))})
    }
    var body: some View {
        HStack(spacing: 3) {
            TextField(label, value: bounded, format: .number.grouping(.never))
                .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                .monospacedDigit().padding(.horizontal, 6).frame(maxWidth: .infinity).panelValueField()
            Stepper(label, value: bounded, in: range).labelsHidden().controlSize(.regular).fixedSize()
        }.accessibilityElement(children: .contain)
    }
}

struct TransformFields: View {
    @ObservedObject var model: StudioModel
    @State private var origin = [0,0,0]
    @State private var size = [1,1,1]
    var body: some View {
        let box = model.state.object("selection")
        let currentOrigin = box["min"] as? [Int] ?? [], currentSize = box["size"] as? [Int] ?? []
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Color.clear.frame(width: 12, height: 1)
                Text("原点").frame(maxWidth: .infinity, alignment: .leading)
                Text("尺寸").frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(0..<3) { index in
                let axis = ["X","Y","Z"][index]
                HStack(spacing: 6) {
                    Text(axis).frame(width: 12)
                    AxisField(label: "原点 "+axis, value: $origin[index], range: -1000000...1000000)
                    AxisField(label: "尺寸 "+axis, value: $size[index], range: 1...1000000)
                }
            }
            HStack {
                InspectorToolGroup(width: 42) {
                    iconButton("应用移动和缩放","arrow.up.and.down.and.arrow.left.and.right") {
                        model.send("transform",["origin":origin,"size":size])
                    }
                    Divider().frame(height: 14)
                    iconButton("左转 90°","rotate.left") { model.send("rotate",["value":-90]) }
                    Divider().frame(height: 14)
                    iconButton("右转 90°","rotate.right") { model.send("rotate",["value":90]) }
                }
                Spacer()
                InspectorToolGroup(width: 26) {
                    iconButton("删除选区","trash") { model.send("delete") }
                }
            }.padding(.top, 3)
        }
        .onChange(of:currentOrigin,initial:true) { _,v in if v.count==3 { origin=v } }
        .onChange(of:currentSize,initial:true) { _,v in if v.count==3 { size=v } }
    }
}

final class StudioPointer: ObservableObject {
    @Published var position: [Int] = []
    func update(_ payload: Payload) {
        let next = payload["cursor"] as? [Int] ?? []
        if next != position { position = next }
    }
}
