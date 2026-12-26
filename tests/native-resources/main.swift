import AppKit
import CryptoKit
import Foundation

func testRegisteredArchives() throws {
    let fs = FileManager.default
    let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fs.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fs.removeItem(at: root) }

    let source = root.appendingPathComponent("test.zip")
    let data = Data([0, 1, 2, 3])
    try data.write(to: source)
    func registration(_ kind: String, path: String, corrupt: Bool = false, linked: Bool = false) throws -> String {
        let id = "1700000000000-" + UUID().uuidString.lowercased()
        let folder = root.appendingPathComponent(id)
        try fs.createDirectory(at: folder, withIntermediateDirectories: false)
        let info = ["id":corrupt ? "bad" : id, "path":path, "kind":kind]
        let metadata = folder.appendingPathComponent("pack.json")
        let target = linked ? root.appendingPathComponent("outside.json") : metadata
        try JSONEncoder().encode(info).write(to: target)
        if linked { try fs.createSymbolicLink(at: metadata, withDestinationURL: target) }
        return id
    }

    let valid = try registration("zip", path: source.path)
    let invalid = try [
        registration("jar", path: source.path), registration("folder", path: source.path),
        registration("zip", path: "relative.zip"), registration("zip", path: source.path, corrupt: true),
        registration("zip", path: source.path, linked: true), "../test", source.path,
    ]
    let expected = SHA256.hash(data:data).map {String(format:"%02x", $0)}.joined()
    let signatures = PackFingerprints.registered([valid, valid] + invalid, in: root)
    precondition(signatures == [valid:expected])
    try Data([3, 2, 1, 0]).write(to: source)
    let changed = PackFingerprints.registered([valid], in: root)
    precondition(changed.count == 1 && changed[valid] != expected)
    try fs.removeItem(at: source)
    precondition(PackFingerprints.registered([valid], in: root).isEmpty)
}

func testRainLoop() {
    let wav = RainAudio.wave()
    precondition(wav.count == 44 + 12 * 24_000 * 2)
    let pcm = wav.dropFirst(44).withUnsafeBytes { bytes in
        stride(from: 0, to: bytes.count, by: 2).map {
            Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self)))
        }
    }
    let peak = pcm.map { abs($0) }.max() ?? 0
    precondition((1..<32_767).contains(peak))
    let rms = sqrt(Double(pcm.reduce(0) { $0 + $1 * $1 }) / Double(pcm.count))
    precondition(abs(pcm.first! - pcm.last!) < Int(3 * rms))
    precondition((0.005...0.04).contains(rms * 0.32 / 32_768))
    let sound = NSSound(data: wav)
    precondition(sound?.duration == 12)
}

try testRegisteredArchives()
testRainLoop()
print("Registered pack fingerprints and rain audio OK")
