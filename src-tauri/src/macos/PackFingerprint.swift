import Foundation
import CryptoKit
import WebKit

/// The web view can request fingerprints of registered archives by ID only.
/// Directory packs stay on the PackStore read path, including its file filters.
enum PackFingerprints {
    private struct Registration: Decodable {
        let id, kind, path: String
    }

    static func registered(_ ids: [String], in root: URL) -> [String: String] {
        var result = [String: String]()
        let ids = Set(ids)
        for id in ids {
            guard id.utf8.count == 50, id.dropFirst(13).first == "-",
                  id.prefix(13).utf8.allSatisfy({ (48...57).contains($0) }),
                  UUID(uuidString: String(id.dropFirst(14)))?.uuidString.lowercased() == String(id.dropFirst(14))
            else { continue }
            let folder = root.appendingPathComponent(id)
            let json = folder.appendingPathComponent("pack.json")
            guard let directory = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  directory.isDirectory == true, directory.isSymbolicLink != true,
                  let record = try? json.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  record.isRegularFile == true, record.isSymbolicLink != true, (record.fileSize ?? 0) <= 131072,
                  let bytes = try? Data(contentsOf: json),
                  let entry = try? JSONDecoder().decode(Registration.self, from: bytes),
                  entry.id == id, ["zip", "jar"].contains(entry.kind), entry.path.hasPrefix("/")
            else { continue }
            let url = URL(fileURLWithPath: entry.path)
            guard url.pathExtension.lowercased() == entry.kind else { continue }
            result[id] = try? digest(url)
        }
        return result
    }

    private static func digest(_ url: URL) throws -> String? {
        let limit = 384 * 1024 * 1024
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= limit else { return nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var total = 0
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            total += data.count
            guard total <= size else { return nil }
            hash.update(data: data)
        }
        guard total == size else { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor final class PackFingerprintHandler: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.scheme == "tauri",
              let ids = message.body as? [String], ids.count <= 4096,
              let app = Bundle.main.bundleIdentifier,
              let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent(app).appendingPathComponent("resource-packs")
        else { replyHandler([String: String](), nil); return }
        Task {
            let known = await Task.detached(priority: .userInitiated) {
                PackFingerprints.registered(ids, in: root)
            }.value
            replyHandler(known, nil)
        }
    }

    static func record(_ info: [String: Any]) {
        guard let app = Bundle.main.bundleIdentifier,
              let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent(app) else { return }
        let keys = ["count", "loaded", "blocks", "hits", "writes", "signatures", "bytes",
                    "elapsedMs", "catalogMs", "signatureMs", "diskMs", "restoreMs",
                    "indexMs", "storeMs", "cacheAvailable", "cacheErrors"]
        var metrics = [String: Int]()
        for key in keys { metrics[key] = (info[key] as? NSNumber)?.intValue }
        metrics["timestamp"] = Int(Date().timeIntervalSince1970)
        metrics["build"] = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
        let filename = info["type"] as? String == "packStartup" ? "pack-startup.json" : "pack-progress.json"
        Task.detached(priority: .utility) { [metrics] in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys, .prettyPrinted]) {
                try? data.write(to: folder.appendingPathComponent(filename), options: .atomic)
            }
        }
    }
}
