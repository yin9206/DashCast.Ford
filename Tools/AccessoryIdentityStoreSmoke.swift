import Foundation

@main
enum AccessoryIdentityStoreSmoke {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Bundle/Identity", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let fallback = documents.appendingPathComponent("Identity", isDirectory: true)
        try manager.createDirectory(at: bundle, withIntermediateDirectories: true)
        try manager.createDirectory(at: documents, withIntermediateDirectories: true)

        // 1. 无内置、无文档：报错并创建用户可见目录。
        do {
            _ = try AccessoryIdentityStore.resolve(bundled: bundle, documents: documents)
            fatalError("missing identity accepted")
        } catch {
            precondition(manager.fileExists(atPath: fallback.path), "user-visible folder must be created")
        }

        // 2. 仅文档完整：使用文档目录（本地覆盖/回退）。
        for name in AccessoryIdentityStore.fileNames {
            try Data([1, 2, 3]).write(to: fallback.appendingPathComponent(name))
        }
        let docs = try AccessoryIdentityStore.resolve(bundled: bundle, documents: documents)
        precondition(docs.0 == fallback && docs.1 == .documents, "documents identity must be used when bundle is empty")

        // 3. 仅内置完整：使用内置目录。
        for name in AccessoryIdentityStore.fileNames {
            try? manager.removeItem(at: fallback.appendingPathComponent(name))
        }
        for name in AccessoryIdentityStore.fileNames {
            try Data([4]).write(to: bundle.appendingPathComponent(name))
        }
        let bundled = try AccessoryIdentityStore.resolve(bundled: bundle, documents: documents)
        precondition(bundled.0 == bundle && bundled.1 == .bundled, "bundled identity must be used when documents are empty")

        // 4. 文档与内置都完整：文档优先（用户显式覆盖）。
        for name in AccessoryIdentityStore.fileNames {
            try Data([1, 2, 3]).write(to: fallback.appendingPathComponent(name))
        }
        let override = try AccessoryIdentityStore.resolve(bundled: bundle, documents: documents)
        precondition(override.0 == fallback && override.1 == .documents, "documents must override bundled identity")

        // 5. 无效证书：load 必须失败。
        do {
            _ = try AccessoryIdentityStore.load(from: override.0)
            fatalError("invalid identity must fail validation")
        } catch { }

        print("PASS: bundled identity, documents override, missing-file checks and invalid certificate rejection")
    }
}
