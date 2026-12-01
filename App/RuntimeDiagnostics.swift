import Foundation

/// 将显式运行状态直接写入会话日志，不接收认证或网络密码。
final class RuntimeDiagnostics {
    static let shared = RuntimeDiagnostics()
    private init() {}
    func record(_ message: String) {
        let line = "[运行] " + message
        DiagnosticFileLog.shared.append(line)
        RecentEvents.shared.append(line)
    }
}

/// 最近事件环形缓冲，供 UI 内即时诊断与导出摘要，不落盘到额外文件。
final class RecentEvents {
    static let shared = RecentEvents()
    private let lock = NSLock()
    private var events: [String] = []
    private let capacity = 300

    func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        events.append(line)
        if events.count > capacity { events.removeFirst(events.count - capacity) }
    }

    /// 仅提取连接链路相关事件，便于快速定位失败阶段。
    func connectionSummary() -> String {
        lock.lock(); defer { lock.unlock() }
        let keys = ["0x4301", "会话请求", "iAP2", "认证", "识别", "CarPlay 可用", "控制连接", "首帧", "IPv4", "回连地址", "MFi", "停滞", "关键帧", "失败", "超时", "断开"]
        let filtered = events.filter { line in keys.contains { line.contains($0) } }
        return filtered.isEmpty ? "（暂无连接链路事件）" : filtered.suffix(80).joined(separator: "\n")
    }

    func all() -> String {
        lock.lock(); defer { lock.unlock() }
        return events.joined(separator: "\n")
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        events.removeAll()
    }
}

/// 按启动会话追加完整 UTF-8 日志；文件保留在 Documents/Logs，由用户导出或删除。
final class DiagnosticFileLog {
    static let shared = DiagnosticFileLog()
    let fileURL: URL
    private let lock = NSLock()
    private let formatter: ISO8601DateFormatter
    private var reportedFailure = false

    init(directory: URL? = nil) {
        formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let folder = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs", isDirectory: true)
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        fileURL = folder.appendingPathComponent("ford-carplay-\(stamp)-\(UUID().uuidString.prefix(8)).log")
    }

    /// 同步写入并关闭文件，减少锁屏挂起或异常退出时尚未落盘的记录。
    func append(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        do {
            let manager = FileManager.default
            var attributes: [FileAttributeKey: Any] = [:]
            #if os(iOS)
            // 首次解锁后，后续锁屏期间仍允许本应用追加日志。
            attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
            #endif
            try manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: attributes)
            if !manager.fileExists(atPath: fileURL.path) {
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
                let header = Data("ford carplay build=\(build) pid=\(ProcessInfo.processInfo.processIdentifier)\n".utf8)
                guard manager.createFile(atPath: fileURL.path, contents: header, attributes: attributes) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            let file = try FileHandle(forWritingTo: fileURL)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: Data("\(formatter.string(from: Date())) \(message)\n".utf8))
            reportedFailure = false
        } catch {
            if !reportedFailure { NSLog("[TDSCarKit] 日志文件写入失败：%@", error.localizedDescription) }
            reportedFailure = true
        }
    }
}
