import Foundation

/// 帧投递诊断：车机按需拉帧（10920/0x0072），集中统计三个核心指标——
/// 实际发帧率、空取帧次数、请求到写入完成的平均响应耗时。
/// 统计由发送端在取帧路径打点；写入完成回调与诊断摘要导出可能处于不同队列，因此内部加锁。
final class FrameDeliveryDiagnostics {
    static let shared = FrameDeliveryDiagnostics()

    /// 发帧率滑动窗口长度（秒）。
    private let window: TimeInterval
    private let lock = NSLock()

    /// 最近窗口内成功发出的非空帧时间戳（uptime）。
    private var deliveredTimes: [TimeInterval] = []
    private var totalPulls = 0
    private var emptyPulls = 0
    private var responseSamples = 0
    private var totalResponseTime: TimeInterval = 0
    private var lastResponse: TimeInterval = -1

    init(window: TimeInterval = 10) { self.window = window }

    /// 会话重建或视频重置时清空，避免跨会话累加。
    func reset() {
        lock.lock(); defer { lock.unlock() }
        deliveredTimes.removeAll()
        totalPulls = 0; emptyPulls = 0
        responseSamples = 0; totalResponseTime = 0; lastResponse = -1
    }

    /// 收到一次取帧请求。empty 表示编码队列无帧、将回空包。
    func notePull(empty: Bool) {
        lock.lock(); defer { lock.unlock() }
        totalPulls += 1
        if empty { emptyPulls += 1 }
    }

    /// 取帧响应写入网络完成。记录响应耗时；非空帧计入发帧率窗口。
    func noteDelivered(requestAt: TimeInterval, deliveredAt: TimeInterval, empty: Bool) {
        lock.lock(); defer { lock.unlock() }
        let latency = max(0, deliveredAt - requestAt)
        responseSamples += 1
        totalResponseTime += latency
        lastResponse = latency
        if !empty {
            deliveredTimes.append(deliveredAt)
            trimLocked(now: deliveredAt)
        }
    }

    var totalPullCount: Int { lock.lock(); defer { lock.unlock() }; return totalPulls }
    var emptyPullCount: Int { lock.lock(); defer { lock.unlock() }; return emptyPulls }
    var averageResponseTime: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return responseSamples > 0 ? totalResponseTime / Double(responseSamples) : -1
    }

    /// 实际发帧率：最近窗口内非空帧的投递速率（不含空取帧）。
    func framesPerSecond(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        lock.lock(); defer { lock.unlock() }
        return framesPerSecondLocked(now: now)
    }

    /// 结构化摘要，供诊断导出与周期日志使用。
    func summary(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String {
        lock.lock(); defer { lock.unlock() }
        trimLocked(now: now)
        let fps = framesPerSecondLocked(now: now)
        let rate = totalPulls > 0 ? Double(emptyPulls) / Double(totalPulls) * 100 : 0
        let average = responseSamples > 0 ? totalResponseTime / Double(responseSamples) : -1
        return String(format: "帧投递 实际发帧率=%.1f fps 取帧=%d 空取=%d(%.1f%%) 平均响应=%@ 最近=%@",
                      fps, totalPulls, emptyPulls, rate, Self.milliseconds(average), Self.milliseconds(lastResponse))
    }

    private func framesPerSecondLocked(now: TimeInterval) -> Double {
        trimLocked(now: now)
        guard deliveredTimes.count >= 2, let first = deliveredTimes.first else { return 0 }
        let span = now - first
        guard span > 0 else { return 0 }
        return Double(deliveredTimes.count - 1) / span
    }

    private func trimLocked(now: TimeInterval) {
        let cutoff = now - window
        while let first = deliveredTimes.first, first < cutoff { deliveredTimes.removeFirst() }
    }

    private static func milliseconds(_ value: TimeInterval) -> String {
        value < 0 ? "无" : String(format: "%.0f ms", value * 1000)
    }
}
