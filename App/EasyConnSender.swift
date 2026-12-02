import Foundation
import Network
import AVFoundation

/// 实验性 Windows 亿连明文子集：邀请后由仪表反向连接、按需拉取真实 CarPlay 视频。
final class EasyConnSender {
    enum ConnectionState { case disconnected, connecting, connected }
    private var connectionState = ConnectionState.disconnected
    var onConnectionState: ((ConnectionState) -> Void)?
    private final class Channel {
        let connection: NWConnection
        let port: UInt16
        var buffer = Data()
        var phase = 0
        var pending = 0
        var receivedPackets = 0
        var lastCommand: UInt32?
        var lastBodyLength = 0
        init(_ connection: NWConnection, port: UInt16) { self.connection = connection; self.port = port }
    }
    private let queue = DispatchQueue(label: "TDSCarKit.easyConn", qos: .userInitiated)
    private var listeners: [UInt16: NWListener] = [:]
    private var channels: [UUID: Channel] = [:]
    private var invitation: NWConnection?
    private var invitationBuffer = Data()
    private var generation = UUID()
    private var configurationID = UUID()
    private var host = ""
    private var invitationPort: UInt16 = 10930
    private var ready = Set<UInt16>()
    private var accepted = false
    private var started = false
    private var capture: EasyConnWire.Capture?
    private var h264: [Data] = []
    private var h264Bytes = 0
    // 独立于仪表连接保存当前完整 GOP，静止画面也可供后来加入的解码器起播。
    private var startupGOP: [Data] = []
    private var startupBytes = 0
    private var awaitingKeyframe = true
    private var dimensions = CMVideoDimensions(width: 0, height: 0)
    private var configuredDimensions = CMVideoDimensions(width: Int32(InstrumentVideoProfile.width), height: Int32(InstrumentVideoProfile.height))
    private var sourceDimensions = CMVideoDimensions(width: Int32(InstrumentVideoProfile.width), height: Int32(InstrumentVideoProfile.height))
    private var targetProfile = InstrumentVideoProfile.defaultTarget
    /// 手动帧率上限；0 表示自动（跟随车机请求）。
    private var preferredFPS = 0
    private let transcoder = InstrumentVideoTranscoder()
    private var inputFormatForLog: CMFormatDescription?
    private var lastPlaceholderInput: CMSampleBuffer?
    private var encodedFrames = 0
    private var encodedBytes = 0
    private var encodingStarted = ProcessInfo.processInfo.systemUptime
    private var sourceFormat: CMFormatDescription?
    private var usingPlaceholder = false
    private var received = 0
    private var sent = 0
    private var sentBytes = 0
    private var lastStatus = TimeInterval(0)
    private var lastStatisticsLog = TimeInterval(0)
    private var touchLogCount = 0
    private var lastTouchLogTime = TimeInterval(0)
    private var heartbeat: DispatchSourceTimer?
    private var pathMonitor: NWPathMonitor?
    private var hotspotLostAt: TimeInterval?
    private var statusText = "等待开始 H.264 投屏"
    private let slots = DispatchSemaphore(value: 6)
    var onLog: ((String) -> Void)?
    var onStatus: ((String, Bool) -> Void)?
    var onNeedsKeyframe: (() -> Void)?
    var onNegotiatedCapture: ((EasyConnWire.Capture) -> Void)?
    var onTouch: ((UInt16, UInt16, Bool) -> Void)?
    var onWeatherRequest: ((@escaping (Result<Data, Error>) -> Void) -> Void)?
    private var weatherPending = false

    func start(host: String, invitationPort: UInt16 = 10930, sourceWidth: Int = InstrumentVideoProfile.width, sourceHeight: Int = InstrumentVideoProfile.height, maximumFPS: Int = 0) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            do {
                self.host = try EasyConnInvitation.ipv4(host)
                guard (16...4096).contains(sourceWidth), (16...4096).contains(sourceHeight) else {
                    throw EasyConnWire.Failure.invalid("配置的视频尺寸不受支持：\(sourceWidth)×\(sourceHeight)")
                }
                // maximumFPS=0 表示自动：跟随车机请求，默认 InstrumentVideoProfile.maximumFPS。
                let clampedFPS = maximumFPS > 0 ? max(15, min(60, maximumFPS)) : 0
                self.preferredFPS = clampedFPS
                let initialTarget = InstrumentVideoProfile.Target(width: sourceWidth, height: sourceHeight,
                                                                  maximumFPS: clampedFPS > 0 ? clampedFPS : InstrumentVideoProfile.maximumFPS)
                self.targetProfile = initialTarget
                self.transcoder.configure(initialTarget)
                self.configuredDimensions = CMVideoDimensions(width: Int32(initialTarget.width), height: Int32(initialTarget.height))
                self.sourceDimensions = self.configuredDimensions
                self.log("初始视频输出：\(initialTarget.width)×\(initialTarget.height)，编码上限 \(initialTarget.maximumFPS) fps，目标码率 \(initialTarget.bitrate) bit/s，H.264 Baseline（协商后按车机请求动态适配）。")
                guard invitationPort > 0 else { throw EasyConnWire.Failure.invalid("仪表邀请端口无效") }
                self.invitationPort = invitationPort
                self.log("连接诊断：仪表目标=\(self.host):\(invitationPort)，手机监听=10922/10921/10920，进程=\(ProcessInfo.processInfo.processIdentifier)，会话=\(self.generation.uuidString.prefix(8))")
                self.setConnectionState(.connecting)
                let run = self.generation
                self.status("正在准备手机投屏端口…", running: true)
                // 对照 MyCarplay 1.9.1 build58 的「正等待旧监听释放」：断开后立即重连时，
                // 旧 NWListener 释放有延迟，端口可能短暂占用；这里带退避重试而不是直接失败。
                for port: UInt16 in [10922, 10921, 10920] {
                    self.openListener(port: port, run: run, attempt: 1)
                }
                // 对照 build58 的 fordHotspotMonitor：会话期间监控 Wi-Fi 通路，热点丢失/恢复都有记录。
                let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
                monitor.pathUpdateHandler = { [weak self] path in
                    self?.queue.async { [weak self] in self?.handlePathChangeOnQueue(path) }
                }
                monitor.start(queue: self.queue)
                pathMonitor = monitor
                self.queue.asyncAfter(deadline: .now() + 25) { [weak self] in
                    guard let self, self.generation == run, self.connectionState != .connected else { return }
                    self.fail("协商超时：请确认仪表正在等待连接、两端同网且防火墙允许访问。")
                }
            } catch { self.fail(error.localizedDescription) }
        }
    }
    /// 打开单个投屏端口；构造失败或地址被占用时按 0.5/1/1.5 秒退避重试，等待旧监听释放。
    private func openListener(port: UInt16, run: UUID, attempt: Int) {
        guard generation == run, listeners[port] == nil else { return }
        let listener: NWListener
        do {
            listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        } catch {
            retryOrFail(port: port, run: run, attempt: attempt, message: "端口 \(port) 创建监听失败：\(error.localizedDescription)")
            return
        }
        listeners[port] = listener
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, self.generation == run else { return }
            if case .ready = state {
                if attempt > 1 { self.log("手机端口 \(port) 第 \(attempt) 次尝试后监听就绪。") }
                self.ready.insert(port)
                if self.ready.count == 3 { self.invite(run: run) }
            } else if case .failed(let error) = state {
                if attempt < 4, Self.isAddressBusy(error) {
                    self.retryOrFail(port: port, run: run, attempt: attempt,
                                     message: "手机端口 \(port) 暂不可用，正等待旧监听释放…（重试 \(attempt)/3）")
                } else {
                    self.fail("手机端口 \(port) 无法监听：\(error.localizedDescription)")
                }
            }
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0, port: port, run: run) }
        listener.start(queue: self.queue)
    }
    /// 端口监听失败后的退避重试：0.5s × attempt 递增，最多 3 次重试后放弃并报错。
    private func retryOrFail(port: UInt16, run: UUID, attempt: Int, message: String) {
        guard attempt < 4 else { fail("手机端口 \(port) 多次重试后仍无法监听。"); return }
        log(message)
        if let old = listeners[port] { old.cancel(); listeners[port] = nil }
        queue.asyncAfter(deadline: .now() + Double(attempt) * 0.5) { [weak self] in
            guard let self, self.generation == run, self.listeners[port] == nil else { return }
            self.openListener(port: port, run: run, attempt: attempt + 1)
        }
    }
    private static func isAddressBusy(_ error: NWError) -> Bool {
        if case .posix(let code) = error { return code == .EADDRINUSE || code == .EACCES }
        return false
    }
    /// Wi-Fi 通路变化只记录转换事件；不主动断会话，真实 TCP 断开仍由各通道自行上报。
    private func handlePathChangeOnQueue(_ path: NWPath) {
        guard connectionState != .disconnected else { return }
        if path.status == .unsatisfied || path.status == .requiresConnection {
            guard hotspotLostAt == nil else { return }
            hotspotLostAt = ProcessInfo.processInfo.systemUptime
            log("车机 Wi-Fi 已丢失；会话状态保留，网络恢复后若 TCP 已断开需重新发起投屏。")
            status("网络已断开", running: false, summary: "连接异常")
        } else if let lost = hotspotLostAt {
            hotspotLostAt = nil
            let seconds = ProcessInfo.processInfo.systemUptime - lost
            log(String(format: "车机网络已恢复（丢失 %.0f 秒）；TCP 会话若已断开请重新开始投屏。", seconds))
        }
    }
    func stop() { queue.async { [weak self] in self?.stopOnQueue(); self?.status("仪表已断开", running: false) } }
    private func stopOnQueue() {
        if !listeners.isEmpty || !channels.isEmpty {
            log("发起连接清理：监听端口=\(listeners.keys.sorted())，反向通道=\(channels.count)，邀请连接=\(invitation != nil)")
        }
        generation = UUID(); configurationID = UUID(); weatherPending = false
        setConnectionState(.disconnected)
        heartbeat?.cancel(); heartbeat = nil
        pathMonitor?.cancel(); pathMonitor = nil; hotspotLostAt = nil
        invitation?.cancel(); invitation = nil; invitationBuffer = Data()
        listeners.values.forEach { $0.cancel() }; listeners = [:]; ready = []
        channels.values.forEach { $0.connection.cancel() }; channels = [:]
        capture = nil
        h264 = []; h264Bytes = 0; awaitingKeyframe = true; accepted = false; started = false
        received = 0; sent = 0; sentBytes = 0; lastStatus = 0; lastStatisticsLog = 0
        transcoder.reset(); inputFormatForLog = nil
        encodedFrames = 0; encodedBytes = 0; encodingStarted = ProcessInfo.processInfo.systemUptime
        FrameDeliveryDiagnostics.shared.reset()
    }
    private func status(_ message: String, running: Bool = true, summary: String? = nil) {
        statusText = message
        // 首页只展示连接结果；完整协商信息和帧数仍保留在诊断快照及日志中。
        let display = summary ?? (running ? (connectionState == .connected ? "连接正常" : "连接中") : "未连接")
        DispatchQueue.main.async { [weak self] in self?.onStatus?(display, running) }
    }
    private func setConnectionState(_ state: ConnectionState) {
        guard state != connectionState else { return }
        connectionState = state
        let run = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.queue.sync(execute: { self.generation == run && self.connectionState == state }) else { return }
            self.onConnectionState?(state)
        }
        if state == .connected { status(statusText) }
    }
    func connectionSnapshot() -> ConnectionState { queue.sync { connectionState } }
    func snapshot() -> (String, Bool) { queue.sync { (statusText, !listeners.isEmpty) } }
    private func log(_ message: String) {
        DiagnosticFileLog.shared.append("[亿连] " + message)
        DispatchQueue.main.async { [weak self] in self?.onLog?("亿连：" + message) }
    }
    /// 只记录包头元数据和有限的协商状态，不输出业务正文、密钥或视频载荷。
    private func channelDiagnostic(_ id: UUID, _ channel: Channel) -> String {
        let command = channel.lastCommand.map { String(format: "0x%08X", $0) } ?? "无"
        return "channel=\(id.uuidString.prefix(8)) port=\(channel.port) phase=\(channel.phase) packets=\(channel.receivedPackets) lastCmd=\(command) lastBytes=\(channel.lastBodyLength) buffered=\(channel.buffer.count)"
    }
    private func expectedControlCommand(_ phase: Int) -> String {
        switch phase {
        case 0: return "0x0030 版本协商（可选），或 0x0010 视频配置"
        case 1: return "0x0010 视频配置"
        case 2: return "0x0070 启动视频"
        default: return "控制协商已完成；拉帧应使用 10920/0x0072"
        }
    }
    private func fail(_ message: String) {
        let channels = self.channels.sorted { $0.value.port < $1.value.port }.map { channelDiagnostic($0.key, $0.value) }.joined(separator: "；")
        log("断开快照：会话=\(generation.uuidString.prefix(8)) target=\(host):\(invitationPort) accepted=\(accepted) started=\(started) capture=\(capture != nil) readyPorts=\(ready.sorted())；\(channels.isEmpty ? "无反向通道" : channels)")
        RuntimeDiagnostics.shared.record("亿连会话结束 uptime=\(ProcessInfo.processInfo.systemUptime)：\(message)")
        stopOnQueue(); log(message); status(message, running: false, summary: "连接异常")
    }
    func healthSummary() -> String {
        queue.sync {
            let pulls = channels.values.filter { $0.port == 10920 }.reduce(0) { $0 + $1.receivedPackets }
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(0.001, now - encodingStarted)
            let rate = String(format: "%.1f fps / %.0f bit/s", Double(encodedFrames) / elapsed, Double(encodedBytes * 8) / elapsed)
            return "亿连连接=\(channels.count) 视频拉帧请求=\(pulls) 视频包=\(sent) 待发视频=\(h264Bytes)B 编码输出=\(encodedFrames)帧 运行均值=\(rate)\n\(FrameDeliveryDiagnostics.shared.summary(now: now))"
        }
    }
    /// 仅记录 SPS 中的尺寸、编码档次和等级编号，不记录图像或完整参数集。
    private func logSourceFormat(_ format: CMFormatDescription, origin: String) {
        let size = CMVideoFormatDescriptionGetDimensions(format)
        var pointer: UnsafePointer<UInt8>?; var count = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
            parameterSetPointerOut: &pointer, parameterSetSizeOut: &count, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
        let codec: String
        if status == noErr, let pointer, count >= 4 {
            codec = "profile_idc=\(pointer[1]) constraints=\(pointer[2]) level_idc=\(pointer[3])"
        } else { codec = "SPS 档次信息不可用" }
        log("视频源格式：来源=\(origin) 实际=\(size.width)×\(size.height) \(codec)")
        if let capture, Int(size.width) != capture.width || Int(size.height) != capture.height {
            log("原始输入尺寸=\(size.width)×\(size.height)，车机请求=\(capture.width)×\(capture.height)；经解码、等比缩放和重新编码后输出 \(targetProfile.width)×\(targetProfile.height)。")
        }
    }
    private func needKeyframe() { transcoder.requestKeyframe(); DispatchQueue.main.async { [weak self] in self?.onNeedsKeyframe?() } }
    /// 车机触点所在的「屏幕显示坐标空间」尺寸估计。可能与视频编码尺寸不同：
    /// 车机屏幕物理分辨率常常大于它请求的视频尺寸，触点按屏幕坐标上报。
    /// 会话内一旦由越界触点推断出更大的空间就锁定，避免同一会话坐标基准来回跳变。
    private var touchSpaceWidth = 0
    private var touchSpaceHeight = 0
    /// 坐标空间扩张上限（覆盖 4K），防止异常越界触点把基准撑到荒谬值污染后续所有映射。
    private static let maxTouchSpace = 4096

    /// 将已解析的车机触点映射回 CarPlay 逻辑坐标并转发到接收端。
    /// 基准空间取「视频编码尺寸」「福特触控空间」「已锁定屏幕空间」的较大者；
    /// 只有当触点明确超出该基准时才按观测上界扩张并锁定，保证屏幕分辨率大于视频尺寸时仍能映射而不丢点。
    private func relayTouch(_ touch: EasyConnWire.TouchEvent) {
        let encodeW = capture?.width ?? targetProfile.width
        let encodeH = capture?.height ?? targetProfile.height
        let baseW = max(encodeW, EasyConnWire.fordTouchBounds.width)
        let baseH = max(encodeH, EasyConnWire.fordTouchBounds.height)
        // 基准至少覆盖已知候选；触点明确超出时才扩张（正常触点不触发，避免基准漂移）。
        touchSpaceWidth = max(touchSpaceWidth, baseW)
        touchSpaceHeight = max(touchSpaceHeight, baseH)
        if touch.x >= touchSpaceWidth || touch.y >= touchSpaceHeight {
            let limit = Self.maxTouchSpace
            touchSpaceWidth = min(max(touchSpaceWidth, touch.x + 1, baseW), limit)
            touchSpaceHeight = min(max(touchSpaceHeight, touch.y + 1, baseH), limit)
        }
        let source = inputFormatForLog.map { CMVideoFormatDescriptionGetDimensions($0) } ?? sourceDimensions
        guard let mapped = EasyConnWire.mapTouch(x: touch.x, y: touch.y, captureWidth: touchSpaceWidth, captureHeight: touchSpaceHeight,
                                                 sourceWidth: Int(source.width), sourceHeight: Int(source.height)) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if touchLogCount < 10 || (touch.phase != .move && now - lastTouchLogTime >= 2) {
            touchLogCount += 1; lastTouchLogTime = now
            let action = touch.phase == .down ? "按下" : touch.phase == .move ? "移动" : "抬起"
            log("车机触控 \(action) (\(touch.x),\(touch.y)) → CarPlay (\(mapped.x),\(mapped.y)) [屏幕空间=\(touchSpaceWidth)×\(touchSpaceHeight) 视频=\(encodeW)×\(encodeH) 源=\(source.width)×\(source.height)]")
        }
        DispatchQueue.main.async { [weak self] in self?.onTouch?(mapped.x, mapped.y, touch.isDown) }
    }
    private func invite(run: UUID) {
        guard invitation == nil else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: invitationPort)!, using: .tcp)
        invitation = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.generation == run else { return }
            if case .ready = state {
                let body = try! JSONSerialization.data(withJSONObject: ["phoneType": "iPhone", "packageName": "local.tds.carkit"])
                connection.send(content: EasyConnWire.business(0x70000010, body), completion: .contentProcessed { [weak self] error in
                    guard let self, self.generation == run else { return }
                    if let error { self.fail("邀请发送失败：\(error.localizedDescription)") }
                    else { self.readInvitation(connection, run: run) }
                })
            } else if case .failed(let error) = state { self.fail("邀请连接失败：\(error.localizedDescription)") }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.generation == run, !self.accepted else { return }
            self.fail("仪表未确认邀请，请检查 TCP \(self.invitationPort) 和本地网络权限。")
        }
    }
    private func readInvitation(_ connection: NWConnection, run: UUID) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self, self.generation == run else { return }
            do {
                if let data { self.invitationBuffer.append(data) }
                guard self.invitationBuffer.count <= 65536 else { throw EasyConnWire.Failure.invalid("邀请应答过长") }
                if let packet = try EasyConnWire.next(&self.invitationBuffer, business: true) {
                    self.log(String(format: "邀请应答 cmd=0x%08X bytes=%d", packet.command, packet.body.count))
                    let json = try JSONSerialization.jsonObject(with: packet.body) as? [String: Any]
                    guard packet.command == 0x70000011, json?["status"] as? Bool == true else { throw EasyConnWire.Failure.invalid("仪表拒绝了连接邀请") }
                    self.accepted = true; connection.cancel(); self.invitation = nil
                    self.log("仪表已接受邀请，等待反向协商；尚不代表收到视频。")
                    if !self.started { self.status("仪表已接受，等待投屏协商…") }
                } else if done || error != nil { self.fail("邀请应答截断或连接断开") }
                else { self.readInvitation(connection, run: run) }
            } catch { self.fail(error.localizedDescription) }
        }
    }
    private func accept(_ connection: NWConnection, port: UInt16, run: UUID) {
        guard generation == run, case .hostPort(let peer, _) = connection.endpoint,
              "\(peer)" == host, channels.values.filter({ $0.port == port }).count < (port == 10922 ? 2 : 1) else { connection.cancel(); return }
        let id = UUID(); channels[id] = Channel(connection, port: port)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.generation == run else { return }
            if case .ready = state {
                self.log("仪表已连接手机端口 \(port)，对端=\(connection.endpoint)，channel=\(id.uuidString.prefix(8))，初始 phase=0")
                if port == 10920 && self.started { self.setConnectionState(.connected) }
                self.read(id, run: run)
            }
            else if case .failed(let error) = state { self.fail("通道 \(port) 连接失败：\(error)。请返回应用后重新连接仪表。") }
        }
        connection.start(queue: queue)
    }
    private func read(_ id: UUID, run: UUID) {
        guard let channel = channels[id] else { return }
        channel.connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self, self.generation == run else { return }
            do {
                if let data { channel.buffer.append(data) }
                guard channel.buffer.count <= 65536 else { throw EasyConnWire.Failure.invalid("请求缓冲区过长") }
                while let packet = try EasyConnWire.next(&channel.buffer, business: channel.port == 10922) {
                    try self.handle(packet, id: id)
                }
                if done || error != nil { self.fail("通道 \(channel.port) 已断开；请重新开始连接。") }
                else { self.read(id, run: run) }
            } catch {
                let headerLength = channel.port == 10922 ? 16 : 8
                let header = channel.buffer.count >= headerLength
                    ? channel.buffer.prefix(headerLength).map { String(format: "%02X", $0) }.joined(separator: " ") : "不足完整包头"
                self.log("通道解析或处理失败：\(self.channelDiagnostic(id, channel))，pendingHeader=\(header)，原因=\(error.localizedDescription)")
                self.fail(error.localizedDescription)
            }
        }
    }
    private func send(_ data: Data, id: UUID, onDelivered: ((TimeInterval) -> Void)? = nil) {
        guard let channel = channels[id] else { return }
        guard channel.pending + data.count <= 8 * 1024 * 1024 else { fail("仪表读取过慢，发送队列已清理，请重新连接。"); return }
        channel.pending += data.count
        if channel.port == 10921, data.count >= 8 {
            log(String(format: "控制应答排队 channel=%@ port=%d phase=%d cmd=0x%04X bytes=%u", String(id.uuidString.prefix(8)), Int(channel.port), channel.phase, EasyConnWire.integer(data, 0, 2), EasyConnWire.integer(data, 2, 2)))
        } else if channel.port == 10922, data.count >= 16 {
            let command = EasyConnWire.integer(data, 0)
            if [UInt32(0x10001), 0x10011, 0x20001].contains(command) {
                log(String(format: "业务握手应答排队 channel=%@ phase=%d cmd=0x%08X bytes=%d", String(id.uuidString.prefix(8)), channel.phase, command, data.count - 16))
            }
        }
        let run = generation
        channel.connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, self.generation == run else { return }
            channel.pending -= data.count
            if let error {
                self.fail("写入失败：\(error.localizedDescription)")
            } else {
                onDelivered?(ProcessInfo.processInfo.systemUptime)
            }
        })
    }
    private func handle(_ packet: EasyConnWire.Packet, id: UUID) throws {
        guard let channel = channels[id] else { return }
        let command = packet.command
        channel.receivedPackets += 1; channel.lastCommand = command; channel.lastBodyLength = packet.body.count
        let previousPhase = channel.phase
        defer {
            if channel.phase != previousPhase {
                log("协商阶段变化：channel=\(id.uuidString.prefix(8)) port=\(channel.port) phase=\(previousPhase) → \(channel.phase)")
            }
        }
        if channel.port == 10921 {
            log(String(format: "控制协商收包 channel=%@ port=%d phase=%d cmd=0x%04X bytes=%d expected=%@", String(id.uuidString.prefix(8)), Int(channel.port), channel.phase, command, packet.body.count, expectedControlCommand(channel.phase)))
        } else if channel.port == 10922 && (channel.phase == 0 || command == 0x10010) {
            log(String(format: "业务握手收包 channel=%@ phase=%d cmd=0x%08X bytes=%d extra=0x%08X", String(id.uuidString.prefix(8)), channel.phase, command, packet.body.count, packet.extra))
        } else if channel.port == 10920 && channel.receivedPackets == 1 {
            log(String(format: "首次视频拉帧 channel=%@ cmd=0x%04X bytes=%d started=%@ capture=%@", String(id.uuidString.prefix(8)), command, packet.body.count, String(started), String(capture != nil)))
        }
        if channel.port == 10922 {
            if channel.phase == 0 {
                guard command == 0x10000 || command == 0x20000 else { throw EasyConnWire.Failure.invalid("业务握手顺序错误") }
                channel.phase = command == 0x10000 ? 1 : 2
                send(EasyConnWire.business(command + 1, extra: packet.extra), id: id)
                if channel.phase == 2 { startHeartbeat(id) }
            } else if command == 0x10010, channel.phase == 1 {
                _ = try JSONSerialization.jsonObject(with: packet.body)
                log(EasyConnWire.buttonCapabilityDiagnostic(packet.body))
                log("按键通道诊断：标准业务 0x00010350 已接入学习；0x00010600 扩展封装与 0x00010760 BLE HID 状态会记录；尚未监听系统蓝牙 HID/媒体按键。")
                // 使用标准端口和原始 Annex B 载荷；不声明官方 iOS RV 的 phoneOs 字段。
                let info = try JSONSerialization.data(withJSONObject: ["phoneType": "iPhone", "phoneName": "ford carplay", "packageName": "local.tds.carkit", "supportFunction": 0, "token": 0] as [String: Any])
                send(EasyConnWire.business(0x10011, info, extra: packet.extra), id: id)
            } else if command == 0x10630 {
                guard packet.body.isEmpty else {
                    send(EasyConnWire.business(0x80000020, Data("{\"errCode\":-2147483647}".utf8), extra: packet.extra), id: id)
                    log("天气请求载荷不是标准空请求，未查询。"); return
                }
                send(EasyConnWire.business(0x10631, extra: packet.extra), id: id)
                guard !weatherPending else { log("天气请求已应答，合并正在进行的查询。"); return }
                weatherPending = true
                let run = generation
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.queue.sync(execute: { self.generation == run }) else { return }
                    let complete: (Result<Data, Error>) -> Void = { [weak self] result in
                        self?.queue.async { [weak self] in
                            guard let self, self.generation == run else { return }
                            self.weatherPending = false
                            switch result {
                            case .success(let body):
                                guard body.count <= 65536, (try? JSONSerialization.jsonObject(with: body)) is [String: Any] else {
                                    self.log("天气结果格式异常，未发送。"); return
                                }
                                // 官方 SDK 将 P2C 主动消息放入 0x00020000 反向业务连接的发送队列。
                                guard let target = self.channels.first(where: { $0.value.port == 10922 && $0.value.phase == 2 })?.key else {
                                    self.log("天气已取得，但反向业务通道未就绪；等待下次仪表请求。"); return
                                }
                                self.send(EasyConnWire.business(0x20340, body), id: target)
                                self.log("天气结果已提交反向业务通道 cmd=0x00020340 bytes=\(body.count)；仪表是否显示以实机为准。")
                            case .failure(let error): self.log("天气查询失败：" + error.localizedDescription)
                            }
                        }
                    }
                    if let provider = self.onWeatherRequest { provider(complete) }
                    else { complete(.failure(EasyConnWire.Failure.invalid("天气服务尚未初始化"))) }
                }
            } else if command == 0x70000000 { send(EasyConnWire.business(0x70000001, extra: packet.extra), id: id) }
            else if command != 0x70000001 {
                if command == 0x40010, let touch = EasyConnWire.touchEvent(from: packet) {
                    relayTouch(touch)
                    return
                }
                let observation = EasyConnWire.observeBusiness(packet)
                log(observation.message)
                if let reply = observation.reply {
                    let body = reply == 0x80000020 ? Data("{\"errCode\":-2147483647}".utf8) : Data()
                    send(EasyConnWire.business(reply, body, extra: packet.extra), id: id)
                }
            }
        } else if channel.port == 10921 {
            if command == 64, packet.body.isEmpty {
                send(EasyConnWire.control(65), id: id)
            } else if command == 48, channel.phase == 0 {
                channel.phase = 1; send(EasyConnWire.control(49, EasyConnWire.little(5002) + EasyConnWire.little(1)), id: id)
            } else if command == 16, channel.phase == 0 || channel.phase == 1 {
                // 实际车机/仪表可省略版本查询，直接发送同一格式的视频配置。
                if channel.phase == 0 { log("仪表未查询版本，直接发送视频配置；按直接配置流程继续协商。") }
                log("视频配置字段：" + EasyConnWire.captureDiagnostic(packet.body))
                let config = try EasyConnWire.Capture(packet.body)
                // 帧率协商：手动档位作为上限（车机请求更高取较小值），自动档跟随车机请求。
                let negotiatedFPS: Int
                if preferredFPS > 0 {
                    negotiatedFPS = config.framesPerSecond > 0 ? min(config.framesPerSecond, preferredFPS) : preferredFPS
                } else {
                    negotiatedFPS = config.framesPerSecond > 0 ? config.framesPerSecond : InstrumentVideoProfile.maximumFPS
                }
                let negotiatedBitrate = config.bitrate > 0 ? config.bitrate : nil
                let negotiated = InstrumentVideoProfile.Target(width: config.width, height: config.height,
                                                               maximumFPS: negotiatedFPS, bitrate: negotiatedBitrate)
                let sizeChanged = dimensions.width != Int32(negotiated.width) || dimensions.height != Int32(negotiated.height)
                targetProfile = negotiated
                transcoder.configure(negotiated)
                configuredDimensions = CMVideoDimensions(width: Int32(negotiated.width), height: Int32(negotiated.height))
                capture = config; configurationID = UUID(); h264 = []; h264Bytes = 0; awaitingKeyframe = true
                // 分辨率可能随新配置变化，清空触点空间估计，让下一触点按新尺寸重新锁定。
                touchSpaceWidth = 0; touchSpaceHeight = 0
                if sizeChanged {
                    startupGOP = []; startupBytes = 0
                    dimensions = CMVideoDimensions(width: 0, height: 0); sourceFormat = nil
                    if usingPlaceholder, let placeholderInput = lastPlaceholderInput {
                        if let output = try transcoder.process(placeholderInput, keyframe: true, forceOutput: true) {
                            try storeEncoded(output.sample, keyframe: output.keyframe)
                            awaitingKeyframe = false
                            log("占位画面已按车机协商尺寸重新编码：\(negotiated.width)×\(negotiated.height)，码率 \(negotiated.bitrate) bit/s。")
                        }
                    }
                } else if !startupGOP.isEmpty {
                    h264 = startupGOP; h264Bytes = startupBytes; awaitingKeyframe = false
                    let origin = usingPlaceholder ? "占位" : "真实 CarPlay"
                    log("已准备当前\(origin)画面供车机起播：\(startupGOP.count) 个 H.264 样本 / \(startupBytes) 字节。")
                }
                let reply = config.makeReply(width: negotiated.width, height: negotiated.height)
                if config.supportExtendedProtocol != 0 {
                    log("仪表声明扩展能力=\(config.supportExtendedProtocol)，本端应答 supportExtendProtocol=0，使用普通 H.264 配置。")
                }
                channel.phase = 2; send(EasyConnWire.control(17, reply), id: id)
                log("车机请求：\(config.width)×\(config.height)，fps=\(config.framesPerSecond)（0 为按需拉帧），码率=\(config.bitrate) bit/s。")
                log("已协商 H.264 Baseline：\(negotiated.width)×\(negotiated.height)；编码上限 \(negotiated.maximumFPS) fps，目标码率 \(negotiated.bitrate) bit/s，逐帧发送重新编码的视频。")
                if dimensions.width == 0 { log("尚无真实视频样本，暂按协商尺寸应答；首个样本到达后会记录实际尺寸。") }
                DispatchQueue.main.async { [weak self] in self?.onNegotiatedCapture?(config) }
                needKeyframe()
            } else if command == 112, channel.phase == 2 {
                started = true; channel.phase = 3; send(EasyConnWire.control(113), id: id)
                status("已协商，等待仪表拉取真实 CarPlay 视频…")
            } else if command == 32, channel.phase >= 3 {
                // 车机屏幕触摸事件上报：车机声明 supportScreenTouch=true / touchMode=1 时，
                // 用户点按仪表屏会在控制通道 phase=3 发来 0x0020（实测 18 字节触点数据）。
                // 旧逻辑把它当「不支持的命令」抛出，一点屏幕整个会话就断；现在解析并转发到
                // CarPlay 输入，解析不出也只是记录原始字节，不影响会话。
                // 只做格式校验，坐标空间归一化统一在 relayTouch（会话级自适应）。
                if let touch = EasyConnWire.screenTouchEvent(from: packet) {
                    relayTouch(touch)
                } else if touchLogCount < 10 {
                    touchLogCount += 1
                    log(String(format: "车机屏幕触摸事件格式待确认 bytes=%d 原始字节=%@；已忽略（不影响会话）。", packet.body.count, EasyConnWire.rawTouchDiagnostic(packet.body)))
                }
            } else {
                let detail = String(format: "cmd=0x%04X bytes=%d phase=%d expected=%@", command, packet.body.count, channel.phase, expectedControlCommand(channel.phase))
                throw EasyConnWire.Failure.invalid("控制命令或配置顺序不支持：" + detail)
            }
        } else {
            guard command == 114, packet.body.isEmpty, started, capture != nil else { throw EasyConnWire.Failure.invalid("视频请求需在协商启动之后") }
            let requestAt = ProcessInfo.processInfo.systemUptime
            let frame = h264.isEmpty ? Data() : h264.removeFirst()
            h264Bytes -= frame.count
            guard frame.count <= EasyConnWire.maxPayload else { throw EasyConnWire.Failure.invalid("视频帧超过 4MB") }
            let isEmptyFrame = frame.isEmpty
            FrameDeliveryDiagnostics.shared.notePull(empty: isEmptyFrame)
            send(EasyConnWire.little(UInt32(frame.count)) + frame, id: id) { deliveredAt in
                FrameDeliveryDiagnostics.shared.noteDelivered(requestAt: requestAt, deliveredAt: deliveredAt, empty: isEmptyFrame)
            }
            guard channels[id] != nil else { return }
            if !isEmptyFrame { sent += 1; sentBytes += frame.count }
            reportStatistics()
        }
    }
    private func startHeartbeat(_ id: UUID) {
        heartbeat?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 4, repeating: 4)
        timer.setEventHandler { [weak self] in self?.send(EasyConnWire.business(0x70000000), id: id) }
        heartbeat = timer; timer.resume()
    }
    func enqueue(_ sample: CMSampleBuffer, keyframe: Bool) {
        guard slots.wait(timeout: .now()) == .success else {
            queue.async { [weak self] in
                guard let self else { return }
                self.startupGOP = []; self.startupBytes = 0
                self.h264 = []; self.h264Bytes = 0; self.awaitingKeyframe = true
                self.transcoder.reset(); self.needKeyframe()
            }
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.slots.signal() }
            if self.usingPlaceholder {
                guard keyframe else { self.needKeyframe(); return }
                self.resetVideoOnQueue()
                self.log("占位画面切换为仪表专用转码的 CarPlay 视频。")
            }
            guard let format = CMSampleBufferGetFormatDescription(sample) else { return }
            let changed = self.inputFormatForLog.map { !CMFormatDescriptionEqual($0, otherFormatDescription: format) } ?? true
            if changed { self.logSourceFormat(format, origin: "CarPlay 输入") }
            self.inputFormatForLog = format
            self.received += 1
            do {
                if self.transcoder.needsInputKeyframe && !keyframe { self.needKeyframe(); return }
                if let output = try self.transcoder.process(sample, keyframe: keyframe) {
                    try self.storeEncoded(output.sample, keyframe: output.keyframe)
                }
            } catch {
                self.startupGOP = []; self.startupBytes = 0
                self.h264 = []; self.h264Bytes = 0; self.awaitingKeyframe = true
                self.transcoder.reset(); self.log("视频转码失败：\(error.localizedDescription)"); self.needKeyframe()
            }
        }
    }
    /// 输出队列保留完整参考帧链；每次拉帧只返回一个访问单元。
    private func storeEncoded(_ sample: CMSampleBuffer, keyframe: Bool) throws {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw EasyConnWire.Failure.invalid("编码帧缺少格式") }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        guard size.width == Int32(targetProfile.width), size.height == Int32(targetProfile.height) else {
            throw EasyConnWire.Failure.invalid("转码输出尺寸错误：\(size.width)×\(size.height)，期望 \(targetProfile.width)×\(targetProfile.height)")
        }
        if sourceFormat == nil { logSourceFormat(format, origin: "车机 Baseline 编码输出") }
        sourceFormat = format; dimensions = size
        let annex = try Self.annexB(sample, keyframe: keyframe)
        encodedFrames += 1; encodedBytes += annex.count
        if keyframe { startupGOP = []; startupBytes = 0 }
        if keyframe || !startupGOP.isEmpty {
            if startupBytes + annex.count <= EasyConnWire.maxPayload && startupGOP.count < 120 {
                startupGOP.append(annex); startupBytes += annex.count
            } else { startupGOP = []; startupBytes = 0; needKeyframe() }
        }
        guard !listeners.isEmpty, capture != nil else { return }
        if awaitingKeyframe && !keyframe { return }
        if h264Bytes + annex.count > EasyConnWire.maxPayload || h264.count >= 120 {
            h264 = []; h264Bytes = 0; awaitingKeyframe = true; needKeyframe()
            if !keyframe { return }
        }
        awaitingKeyframe = false; h264.append(annex); h264Bytes += annex.count
    }
    private func reportStatistics() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastStatus >= 2 else { return }
        lastStatus = now
        let fps = FrameDeliveryDiagnostics.shared.framesPerSecond(now: now)
        status("实际 \(String(format: "%.1f", fps)) fps · 收帧 \(received) · 已发 \(sent) 帧 / \(sentBytes / 1024) KB\(sent == 0 ? " · 等待真实视频" : "")")
        if now - lastStatisticsLog >= 10 {
            lastStatisticsLog = now
            log("收到 CarPlay \(received) 帧，已提交发送 \(sent) 个视频包 / \(sentBytes) 字节；\(FrameDeliveryDiagnostics.shared.summary(now: now))")
        }
    }
    func resetVideo() {
        queue.async { [weak self] in self?.resetVideoOnQueue() }
    }
    private func resetVideoOnQueue() {
        h264 = []; h264Bytes = 0; awaitingKeyframe = true
        dimensions = CMVideoDimensions(width: 0, height: 0); sourceFormat = nil
        startupGOP = []; startupBytes = 0; usingPlaceholder = false
        inputFormatForLog = nil; lastPlaceholderInput = nil; transcoder.reset()
        touchSpaceWidth = 0; touchSpaceHeight = 0
    }
    /// 占位帧不受实时视频丢帧限流影响；缓存供首次协商，只向已启动接收端发送一次。
    func enqueuePlaceholder(_ sample: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                self.resetVideoOnQueue()
                self.lastPlaceholderInput = sample
                self.transcoder.configure(self.targetProfile)
                guard let output = try self.transcoder.process(sample, keyframe: true, forceOutput: true) else {
                    throw EasyConnWire.Failure.invalid("占位画面未产生编码输出")
                }
                self.usingPlaceholder = true
                try self.storeEncoded(output.sample, keyframe: output.keyframe)
                self.awaitingKeyframe = false
                self.log("未开启 CarPlay：\(self.targetProfile.width)×\(self.targetProfile.height) Baseline 占位关键帧已缓存，目标码率 \(self.targetProfile.bitrate) bit/s，仅等待拉取一次。")
            } catch { self.log("占位帧准备失败：\(error.localizedDescription)") }
        }
    }
    static func annexB(_ sample: CMSampleBuffer, keyframe: Bool) throws -> Data {
        guard let format = CMSampleBufferGetFormatDescription(sample), let block = CMSampleBufferGetDataBuffer(sample) else { throw EasyConnWire.Failure.invalid("缺少压缩样本") }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0, length < EasyConnWire.maxPayload - 65536 else { throw EasyConnWire.Failure.invalid("H.264 样本过大") }
        var bytes = Data(count: length)
        guard bytes.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }) == noErr else { throw EasyConnWire.Failure.invalid("样本复制失败") }
        var result = Data()
        if keyframe {
            for index in 0...1 {
                var pointer: UnsafePointer<UInt8>?; var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer else { throw EasyConnWire.Failure.invalid("缺少 SPS/PPS") }
                result.append(Data([0, 0, 0, 1])); result.append(pointer, count: size)
            }
        }
        var offset = 0
        while offset < bytes.count {
            guard bytes.count - offset >= 4 else { throw EasyConnWire.Failure.invalid("AVCC 长度头截断") }
            let size = (0..<4).reduce(0) { ($0 << 8) | Int(bytes[offset + $1]) }; offset += 4
            guard size > 0, size <= bytes.count - offset else { throw EasyConnWire.Failure.invalid("AVCC NAL 长度错误") }
            result.append(Data([0, 0, 0, 1])); result.append(bytes.subdata(in: offset..<offset + size)); offset += size
        }
        // 为流式 Annex B 解析器提供当前 AU 的结束边界，不必等待下一张画面变化。
        // AUD 的 primary_pic_type=7 适用于任意图片类型；不添加、复制或重新编码画面。
        result.append(Data([0, 0, 0, 1, 0x09, 0xf0]))
        return result
    }
}
