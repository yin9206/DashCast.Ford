import Foundation

/// MFi 认证文件来源。内置证书为首选，应用文档目录作为覆盖/回退。
enum IdentitySource: String {
    case bundled = "安装包内置"
    case documents = "应用文件夹 Identity"
}

/// 解析 MFi 三件套目录。
///
/// 加载优先级（与 My Carplay 等可工作版本一致，避免用户手工摆放文件）：
/// 1. 应用文档目录 Identity —— 用户显式覆盖，便于替换证书做 A/B 验证；
/// 2. 安装包内置 Identity —— 开箱即用，安装后无需任何文件操作。
///
/// 两套文件禁止混用：一旦选定目录，三份文件必须同时存在，否则视为配置错误。
enum AccessoryIdentityStore {
    static let fileNames = ["certificate.p7b", "leaf.cer", "private.x963"]

    static func bundledDirectory() -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Identity", isDirectory: true)
    }

    static func documentsDirectory(create: Bool = false) throws -> URL {
        let folder = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Identity", isDirectory: true)
        if create { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        return folder
    }

    /// 返回 (目录, 来源)。内置目录存在任意一份文件即被视为有效候选；
    /// 若文档目录完整则优先文档目录，否则回退到内置目录。
    static func resolve() throws -> (URL, IdentitySource) {
        let manager = FileManager.default
        let bundled = bundledDirectory()
        let bundledComplete = bundled.map { dir in fileNames.allSatisfy { manager.fileExists(atPath: dir.appendingPathComponent($0).path) } } ?? false
        let documents = try documentsDirectory(create: false)
        let documentsComplete = fileNames.allSatisfy { manager.fileExists(atPath: documents.appendingPathComponent($0).path) }

        if documentsComplete { return (documents, .documents) }
        if bundledComplete, let bundled { return (bundled, .bundled) }

        // 没有任何完整的一套：汇总缺失项给出可操作的诊断。
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let bundledMissing = bundled.map { dir in fileNames.filter { !manager.fileExists(atPath: dir.appendingPathComponent($0).path) } } ?? fileNames
        let documentsMissing = fileNames.filter { !manager.fileExists(atPath: documents.appendingPathComponent($0).path) }
        let detail = "安装包内置缺少：\(bundledMissing.isEmpty ? "无" : bundledMissing.joined(separator: "、"))；" +
            "文档目录缺少：\(documentsMissing.isEmpty ? "无" : documentsMissing.joined(separator: "、"))。"
        throw NSError(domain: "AccessoryIdentityStore", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "认证文件不完整。\(detail)请将三份文件一起放入「文件 App → ford carplay → Identity」，或重装 App 使用内置证书。"])
    }

    private static func validate(folder: URL, source: IdentitySource) throws {
        let manager = FileManager.default
        let missing = fileNames.filter { !manager.fileExists(atPath: folder.appendingPathComponent($0).path) }
        guard !missing.isEmpty else { return }  // 完整，交由调用方采用
        let advice = source == .bundled
            ? "安装包内置文件不完整，请重装 App，或用文档目录 Identity 覆盖。"
            : "请将三份文件一起放入应用文件夹的 Identity 目录，与 Logs 同级。"
        throw NSError(domain: "AccessoryIdentityStore", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "认证文件不完整（\(source.rawValue)）：缺少 \(missing.joined(separator: "、"))。\(advice)"])
    }

    /// 兼容旧调用：返回目录，不区分来源。
    static func directory(bundled: URL?, documents: URL) throws -> URL {
        _ = bundled
        let manager = FileManager.default
        let documentsComplete = fileNames.allSatisfy { manager.fileExists(atPath: documents.appendingPathComponent($0).path) }
        if documentsComplete { return documents }
        if let resolved = try? resolve(), resolved.1 == .bundled { return resolved.0 }
        try validate(folder: documents, source: .documents)
        return documents
    }

    static func load(from folder: URL) throws -> AccessoryIdentity {
        let manager = FileManager.default
        let missing = fileNames.filter { !manager.fileExists(atPath: folder.appendingPathComponent($0).path) }
        if !missing.isEmpty {
            throw NSError(domain: "AccessoryIdentityStore", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "认证文件缺失：\(missing.joined(separator: "、"))"])
        }
        return try AccessoryIdentity(certificateChain: Data(contentsOf: folder.appendingPathComponent("certificate.p7b")),
            leafCertificate: Data(contentsOf: folder.appendingPathComponent("leaf.cer")),
            privateKeyX963: Data(contentsOf: folder.appendingPathComponent("private.x963")))
    }
}
