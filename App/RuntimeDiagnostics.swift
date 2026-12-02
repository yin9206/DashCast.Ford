import Foundation

/// 将显式运行状态直接写入会话日志，不接收认证或网络密码。
final class RuntimeDiagnostics {
    static let shared = RuntimeDiagnostics()
    private init() {}

    /// 结构化指标，补齐 MyCarplay 诊断中可见但原先只散落在文本日志里的统计维度。
    private struct Metrics {
        var sessionsStarted = 0
        var sessionRequests = 0
        var controlConnections = 0
        var firstFrames = 0
        var totalFirstFrameDelay: TimeInterval = 0
        var lastFirstFrameDelay: TimeInterval = -1
        var keyframeRequests = 0
        var stallRecoveries = 0
        var longestStall: TimeInterval = 0
        var interruptionCount = 0
        var interruptionStartedAt: TimeInterval?
        var longestInterruption: TimeInterval = 0
        var lastInterruptionDuration: TimeInterval = 0
        var failures: [String: Int] = [:]
        var lastFailureCategory = ""
        var cooldownUntil: TimeInterval = 0
    }
    private let metricsLock = NSLock()
    private var metrics = Metrics()

    func record(_ message: String) {
        let line = "[运行] " + message
        DiagnosticFileLog.shared.append(line)
        RecentEvents.shared.append(line)
    }

    // MARK: - 会话与恢复统计

    func noteSessionStart() {
        metricsLock.lock(); defer { metricsLock.unlock() }
        metrics.sessionsStarted += 1
    }
    func noteSessionRequest() {
        metricsLock.lock(); defer { metricsLock.unlock() }
        metrics.sessionRequests += 1
    }
    func noteControlConnected() {
        metricsLock.lock(); defer { metricsLock.unlock() }
        metrics.controlConnections += 1
    }
    func noteFirstFrame(delay: TimeInterval) {
        metricsLock.lock(); defer { metricsLock.unlock() }
        guard delay >= 0 else { return }  // 控制连接时间戳缺失时不算有效首帧，避免污染平均值
        metrics.firstFrames += 1
        metrics.lastFirstFrameDelay = delay
        metrics.totalFirstFrameDelay += delay
    }
    func noteKeyframeRequest() {
        metricsLock.lock(); defer { metricsLock.unlock() }
        metrics.keyframeRequests += 1
    }
    func noteStallRecovery(age: TimeInterval) {
        metricsLock.lock(); defer { metricsLock.unlock() }
        metrics.stallRecoveries += 1
        metrics.longestStall = max(metrics.longestStall, age)
    }
    /// 失败后给一次短冷却窗口：仅用于诊断提示，不阻止用户主动重试。
    func noteSessionFailure(category: String) {
        metricsLock.lock(); defer { metricsLock.unlock() }
        metrics.failures[category, default: 0] += 1
        metrics.lastFailureCategory = category
        metrics.cooldownUntil = ProcessInfo.processInfo.systemUptime + (category == "iOS回连失败" ? 20 : 5)
    }
    func remainingCooldown() -> TimeInterval {
        metricsLock.lock(); defer { metricsLock.unlock() }
        return max(0, metrics.cooldownUntil - ProcessInfo.processInfo.systemUptime)
    }

    // MARK: - 音频中断统计

    func noteAudioInterruptionBegan() {
        metricsLock.lock(); defer { metricsLock.unlock() }
        // 系统偶尔连续投递 began，未收到 end 前只计一次。
        guard metrics.interruptionStartedAt == nil else { return }
        metrics.interruptionCount += 1
        metrics.interruptionStartedAt = ProcessInfo.processInfo.systemUptime
    }
    @discardableResult
    func noteAudioInterruptionEnded() -> TimeInterval? {
        metricsLock.lock(); defer { metricsLock.unlock() }
        guard let began = metrics.interruptionStartedAt else { return nil }
        let duration = max(0, ProcessInfo.processInfo.systemUptime - began)
        metrics.longestInterruption = max(metrics.longestInterruption, duration)
        metrics.lastInterruptionDuration = duration
        metrics.interruptionStartedAt = nil
        return duration
    }

    /// 供设置页「导出诊断摘要」直接展示，无需从长日志里人工数事件。
    func summary() -> String {
        metricsLock.lock(); defer { metricsLock.unlock() }
        let m = metrics
        let average = m.firstFrames > 0 ? m.totalFirstFrameDelay / Double(m.firstFrames) : -1
        let failures = m.failures.isEmpty ? "无" : m.failures.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ",")
        let ongoing = m.interruptionStartedAt.map { Self.duration($0 < 0 ? -1 : ProcessInfo.processInfo.systemUptime - $0) } ?? "无"
        let cooldown = max(0, m.cooldownUntil - ProcessInfo.processInfo.systemUptime)
        return """
        会话统计 启动=\(m.sessionsStarted) 0x4301请求=\(m.sessionRequests) 控制连接=\(m.controlConnections) 首帧=\(m.firstFrames) 平均首帧=\(Self.duration(average)) 上次首帧=\(Self.duration(m.lastFirstFrameDelay))
        恢复统计 关键帧请求=\(m.keyframeRequests) 停滞恢复=\(m.stallRecoveries) 最长停滞=\(Self.duration(m.longestStall))
        \(FrameDeliveryDiagnostics.shared.summary())
        音频中断 次数=\(m.interruptionCount) 最长=\(Self.duration(m.longestInterruption)) 最近=\(Self.duration(m.lastInterruptionDuration)) 进行中=\(ongoing)
        会话失败 \(failures) 最近=\(m.lastFailureCategory.isEmpty ? "无" : m.lastFailureCategory) 冷却剩余=\(Self.duration(cooldown))
        """
    }
    private static func duration(_ value: TimeInterval) -> String {
        value < 0 ? "无" : String(format: "%.1fs", value)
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
        // 同时覆盖中文 UI 文案与底层英文/十六进制事件，避免握手阶段被过滤掉。
        let keys = ["0x4301", "0x4300", "0xAA05", "0x1D02", "会话请求", "iAP2", "availability", "authentication", "identification",
                    "认证", "识别", "CarPlay 可用", "控制连接", "control connected", "首帧", "IPv4", "回连地址", "MFi", "停滞", "关键帧", "失败", "超时", "断开",
                    "音频中断", "路由变化", "Audio health", "rejected", "underruns", "拒绝", "恢复", "会话", "MFi 身份",
                    "帧投递", "实际发帧率", "空取", "平均响应", "视频包"]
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
