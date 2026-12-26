import Foundation

enum InstanceResourcePacks {
    private static func contents(of directory: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath:directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isDirectoryKey],options:.skipsHiddenFiles)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func hasAssets(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath:folder.appendingPathComponent("assets").path,isDirectory:&isDirectory) && isDirectory.boolValue
    }

    private static func packSources(_ directory: URL, order: [String]) throws -> [URL] {
        let entries = try contents(of:directory).filter { ["zip","jar"].contains($0.pathExtension.lowercased()) || hasAssets($0) }
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.lastPathComponent,$0) })
        let ordered = Set(order)
        return entries.filter { !ordered.contains($0.lastPathComponent) } + order.compactMap { byName[$0] }
    }

    static func sources(at root: URL) throws -> [String] {
        let paxi = root.appendingPathComponent("config/paxi")
        let orderFile = paxi.appendingPathComponent("resourcepack_load_order.json")
        var order: [String] = []
        if FileManager.default.fileExists(atPath:orderFile.path) {
            struct Order: Decodable { let loadOrder: [String] }
            order = try JSONDecoder().decode(Order.self,from:Data(contentsOf:orderFile)).loadOrder
        }
        let generated = try contents(of:root.appendingPathComponent("dynamic-resource-pack-cache")).filter(hasAssets)
        var paths = generated + (try packSources(paxi.appendingPathComponent("resourcepacks"),order:order))
        let options = root.appendingPathComponent("options.txt")
        var enabled: [String] = []
        if FileManager.default.fileExists(atPath:options.path) {
            let text = try String(contentsOf:options,encoding:.utf8)
            if let line = text.components(separatedBy:.newlines).first(where:{$0.hasPrefix("resourcePacks:")}) {
                let names = try JSONDecoder().decode([String].self,from:Data(line.dropFirst("resourcePacks:".count).utf8))
                enabled = names.filter{$0.hasPrefix("file/")}.map{String($0.dropFirst(5))}
            }
        }
        paths += try packSources(root.appendingPathComponent("resourcepacks"),order:enabled)
        let kube = root.appendingPathComponent("kubejs")
        if hasAssets(kube) { paths.append(kube) }
        guard !paths.isEmpty else {
            throw NSError(domain:"BuilderStudio",code:1,userInfo:[NSLocalizedDescriptionKey:"所选实例没有可导入的资源包。请选择包含 resourcepacks 或 config/paxi 的游戏目录。"])
        }
        var seen = Set<String>()
        return paths.map(\.path).filter{seen.insert($0).inserted}
    }
}
