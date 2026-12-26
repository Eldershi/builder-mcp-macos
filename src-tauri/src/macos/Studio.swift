import SwiftUI
import AppKit
import WebKit
import SceneKit

typealias Payload = [String: Any]
extension Dictionary where Key == String, Value == Any {
    func text(_ key: String, _ fallback: String = "") -> String { self[key] as? String ?? fallback }
    func integer(_ key: String) -> Int { (self[key] as? NSNumber)?.intValue ?? 0 }
    func flag(_ key: String) -> Bool { self[key] as? Bool ?? false }
    func rows(_ key: String) -> [Payload] { self[key] as? [Payload] ?? [] }
    func object(_ key: String) -> Payload { self[key] as? Payload ?? [:] }
    func numbers(_ key: String) -> [Double] { self[key] as? [Double] ?? [] }
}
struct StudioSheet: Identifiable {
    let id: String
    var info: Payload = [:]
}
struct PaletteItem: Identifiable {
    let id: String
    let name: String
    let favorite: Bool
}
final class BlockArt: ObservableObject {
    @Published var image: NSImage? {didSet {cachedLightSelection=nil}}
    private var cachedLightSelection: Bool?
    var lightSelection: Bool? {
        if let cachedLightSelection {return cachedLightSelection}
        guard let image else{return nil}
        cachedLightSelection=Self.lightBacking(for:image)
        return cachedLightSelection
    }
    var requested = false
}
@MainActor
final class StudioModel: NSObject, ObservableObject, WKScriptMessageHandler {
    var web: WKWebView?
    weak var window: NSWindow?
    @Published var state: Payload = [:]
    @Published var palette: [PaletteItem] = []
    @Published var namespaces: [String] = []
    @Published var sheet: StudioSheet? { didSet { if sheet != nil { lookInput.stop() } } }
    @Published var errorMessage: String? { didSet { if errorMessage != nil { lookInput.stop() } } }
    @Published var titlebarHeight: CGFloat = 0
    @Published var library = true
    @Published var inspector = true
    @Published var inspectorPage = "inspector"
    lazy var environment = CanvasEnvironment(model: self)
    lazy var lighting = CanvasLighting(model:self)
    @Published private(set) var gridVisible = true
    func toggleGrid() {
        gridVisible.toggle()
        world.setGridVisible(gridVisible)
        canvas?.needsDisplay = true
        send("grid", ["visible":gridVisible])
    }
    @Published var search = ""
    @Published var searchFocus = 0
    @Published var revision = -1
    @Published var versions: [(String,Int)] = []
    var dyes: [String] = []
    var art: [String:BlockArt] = [:]
    var fallback: NSImage?
    let world = StudioWorld()
    let pointer = StudioPointer()
    weak var canvas: CanvasSurface?
    private var keyMonitor: Any?
    private let lookInput = FlightInput()
    @Published private(set) var freeView = false
    func toggleFreeView() {
        if lookInput.active { lookInput.stop(); return }
        guard let window, let canvas, sheet == nil, errorMessage == nil, !state.isEmpty,
              !state.flag("locked"), !state.flag("adding") else { return }
        canvas.cancelPointer()
        let started = lookInput.start(in:window,canvas:canvas, onStep:{ [weak self] step in
            self?.send("freeStep",step)
        },onEnd:{ [weak self] in
            self?.freeView = false
            self?.send("freeEnd")
        })
        if started {
            freeView = true
            send("freeBegin")
        } else if window.isKeyWindow && NSApp.isActive {
            errorMessage = "无法开始自由视角，请点按画布后再试。"
        }
    }
    fileprivate var resourceStartup = true
    private var indexingActivity: NSObjectProtocol? = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiatedAllowingIdleSystemSleep], reason: "加载建筑编辑器资源")
    func thumbnail(_ name: String) -> BlockArt {
        if let existing = art[name] { return existing }
        let value = BlockArt()
        if name == "minecraft:cobblestone" { value.image = fallback }
        art[name] = value
        return value
    }
    func requestArt(_ name: String, id: String) {
        let cell = thumbnail(id)
        guard !cell.requested, revision >= 0 else { return }
        cell.requested = true
        send("preview", ["name":name,"id":id,"revision":revision])
    }
    func send(_ name: String, _ args: Payload = [:]) {
        if ["choose","slot","tool","dropSlot","all","frame"].contains(name), let canvas {
            window?.makeFirstResponder(canvas)
        }
        if freeView && ["click","hover","camera"].contains(name) { return }
        var payload = args
        if ["camera","view","frame","projection","freeBegin","freeStep","freeEnd"].contains(name) {
            payload["floorY"] = world.cameraFloor
            if name == "view" || name == "frame" {
                payload["animate"] = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
        web?.callAsyncJavaScript("return window.builderAction?.(name, args)", arguments:["name":name,"args":payload], in:nil, in:.page) { [weak self] result in
            if case let .failure(e) = result { self?.errorMessage = e.localizedDescription }
        }
    }
    func present(_ name: String) { sheet = StudioSheet(id:name) }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? Payload else {return}
        switch body.text("type") {
        case "packProgressMetrics": PackFingerprintHandler.record(body)
        case "packStartup":
            resourceStartup = false
            if let indexingActivity {
                ProcessInfo.processInfo.endActivity(indexingActivity)
                self.indexingActivity = nil
            }
            if let window { web?.configuration.preferences.inactiveSchedulingPolicy = window.occlusionState.contains(.visible) ? .none : .throttle }
            PackFingerprintHandler.record(body)
        case "setup":
            if !gridVisible { send("grid", ["visible": false]) }
            versions = (body["versions"] as? [[Any]] ?? []).compactMap { row in
                guard row.count==2, let name=row[0] as? String, let value=row[1] as? Int else{return nil}
                return (name,value)
            }
            dyes = body["colors"] as? [String] ?? []
            if let data=Data(base64Encoded:body.text("cobblestone")) {fallback=NSImage(data:data)}
        case "pointer": pointer.update(body)
        case "state":
            if freeView {
                let previous = state.rows("tabs").first { $0.flag("active") }?.text("id")
                let current = body.rows("tabs").first { $0.flag("active") }?.text("id")
                if body.flag("locked") || previous != current { lookInput.stop() }
            }
            pointer.update(body)
            state=body
            world.fitLighting(minimum:body.numbers("boundsMin"),size:body.numbers("bounds"))
            let title=body.text("title","Builder MCP")
            if window?.title != title {window?.title=title}
            window?.isDocumentEdited=body.flag("dirty")
        case "palette":
            let next=body.integer("revision")
            if next != revision {art.removeAll();revision=next}
            namespaces=body["namespaces"] as? [String] ?? []
            palette=body.rows("items").map { PaletteItem(id:$0.text("id"),name:$0.text("name"),favorite:$0.flag("favorite")) }
        case "preview":
            if body.integer("revision")==revision,let bytes=Data(base64Encoded:body.text("png")) {thumbnail(body.text("id")).image=NSImage(data:bytes)}
        case "failure","error": errorMessage=body.text("message")
        case "brushProperties": present("brush")
        case "prompt": sheet=StudioSheet(id:body.text("kind"),info:body)
        default: world.receive(body)
        }
    }
    func bindKeys() {
        keyMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] e in
            guard let self, e.window === self.window, self.sheet == nil, self.errorMessage == nil else {return e}
            let editing=e.window?.firstResponder is NSTextView
            let key=e.charactersIgnoringModifiers?.lowercased() ?? ""
            let flags=e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if self.lookInput.active {
                if flags.contains(.command) { self.lookInput.stop() } else { return e }
            }
            if flags.contains(.command) {
                if editing && ["a","c","v","z","x"].contains(key) {return e}
                if flags.contains(.shift) {
                    switch key {
                    case "p":self.present("packs")
                    case "m":self.present("mcp")
                    case "e","s": self.present("export")
                    case "z": self.send("redo")
                    default:return e
                    }
                } else {
                    switch key {
                    case ",":self.present("project")
                    case "n","o","s","w","z","y","c","v","a":
                        let commands=["n":"new","o":"open","s":"save","w":"close","z":"undo","y":"redo","c":"copy","v":"paste","a":"all"]
                        if let action=commands[key] { self.send(action) }
                    default:return e
                    }
                }
                return nil
            }
            if e.keyCode == 53 && (editing || self.state.flag("adding")) {
                self.window?.makeFirstResponder(self.canvas)
                self.send("escape",["editing":editing]);return nil
            }
            if !flags.isDisjoint(with:[.option,.control]) {return e}
            if e.keyCode == 122 {self.present("help");return nil}
            if editing {return e}
            if e.keyCode == 48, !flags.contains(.shift), !self.state.flag("adding"),
               !self.state.flag("locked"), e.window?.firstResponder === self.canvas {
                if !e.isARepeat { self.toggleFreeView() }
                return nil
            }
            if e.keyCode == 53 {self.send("escape");return nil}
            if e.keyCode == 51 || e.keyCode == 117 {self.send("delete");return nil}
            if let n=Int(key), (1...9).contains(n) {self.send("slot",["index":n-1]);return nil}
            if key == "/" {self.library=true;self.searchFocus+=1;return nil}
            if key == "f" {self.send("frame");return nil}
            if let t=["v":"select","b":"box","p":"place","r":"replace","e":"erase","g":"fill","i":"pick"][key] {
                self.send("tool",["name":t]);return nil
            }
            return e
        }
    }
    @objc func menuAction(_ sender: NSMenuItem) {
        guard let action=sender.representedObject as? String else {return}
        if ["project","packs","mcp","help","export"].contains(action) {present(action)} else {send(action)}
    }
    func installMenus() {
        guard let menu=NSApp.mainMenu else{return}
        let item=NSMenuItem(title:"建筑",action:nil,keyEquivalent:""), group=NSMenu(title:"建筑")
        for (title,action) in [("新建建筑","new"),("打开建筑…","open"),("保存建筑","save"),("导出…","export"),("关闭建筑","close"),("项目设置…","project"),("资源包管理…","packs"),("MCP 设置…","mcp"),("操作快捷键…","help")] {
            let entry=group.addItem(withTitle:title,action:#selector(menuAction(_:)),keyEquivalent:"")
            entry.target=self;entry.representedObject=action
        }
        item.submenu=group;menu.insertItem(item,at:min(3,menu.items.count))
    }
}
@MainActor private final class EngineHost: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityChildren() -> [Any]? { [] }
}

@MainActor private final class StudioWindowController: NSHostingController<StudioWorkspace> {
    override func viewDidLayout() {
        super.viewDidLayout()
        guard let window=view.window, let content=window.contentView else {return}
        let top=content.convert(content.bounds,to:nil).maxY
        let height=max(0,top-window.contentLayoutRect.maxY)
        let model=rootView.model
        if abs(model.titlebarHeight-height)>0.25 {
            DispatchQueue.main.async { model.titlebarHeight=height }
        }
    }
}
@MainActor private var activeStudio: StudioModel?
@_cdecl("builder_attach_workspace")
public func attachWorkspace(_ webPointer: UnsafeMutableRawPointer, _ windowPointer: UnsafeMutableRawPointer) {
    MainActor.assumeIsolated {
        let web=Unmanaged<WKWebView>.fromOpaque(webPointer).takeUnretainedValue()
        let window=Unmanaged<NSWindow>.fromOpaque(windowPointer).takeUnretainedValue()
        if activeStudio?.web === web {return}
        let model=StudioModel()
        activeStudio=model;model.web=web;model.window=window
        web.configuration.userContentController.add(model,name:"builderNative")
        web.configuration.userContentController.addScriptMessageHandler(PackFingerprintHandler(), contentWorld: .page, name: "builderPackFingerprints")
    let controller=StudioWindowController(rootView:StudioWorkspace(model:model))
        let openedFrame=window.frame
        web.configuration.preferences.inactiveSchedulingPolicy = .none
        let scheduling = {
            web.configuration.preferences.inactiveSchedulingPolicy = (model.resourceStartup || window.occlusionState.contains(.visible)) ? .none : .throttle
        }
        NotificationCenter.default.addObserver(forName:NSWindow.didChangeOcclusionStateNotification,object:window,queue:.main) { _ in scheduling() }
        scheduling()
        web.removeFromSuperview()
        window.contentViewController=controller
        // The document engine shares the editor's visibility and scheduling.
        // It contains no controls, does not accept input, and sits below the opaque canvas.
        web.autoresizingMask = []
        let host = EngineHost(frame: NSRect(x:10,y:10,width:2,height:2))
        host.setAccessibilityElement(false)
        host.setAccessibilityHidden(true)
        web.frame = host.bounds
        host.addSubview(web)
        controller.view.addSubview(host, positioned:.below, relativeTo:nil)
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent=true
        window.toolbarStyle = .unified
        web.setAccessibilityElement(false);web.setAccessibilityHidden(true)
        window.setFrame(openedFrame,display:false)
        model.installMenus();model.bindKeys()
        window.makeKeyAndOrderFront(nil)
    }
}
