import Foundation

/// Main-queue session for the direct accessory transport.
final class SameDeviceProbe {
    private let transport = DirectAccessoryTransport()
    private let authQueue = DispatchQueue(label: "TDSCarKit.iap2.auth", qos: .userInitiated)
    private var parser = IAP2Parser()
    private var generation = UUID()
    private var metadataSubscribed = false
    private var active = false
    private var linked = false
    private var authenticated = false
    private var identified = false
    private var sequence: UInt8 = 0x10
    private var acknowledgement: UInt8 = 0
    private var lastPayloadSequence: UInt8?
    private var session: UInt8 = 1
    private var identity: AccessoryAuthenticating?
    private var configuration: ReceiverConfiguration?
    private var messageBytes = Data()
    private var requested = false
    private var controlConnected = false
    private var expectsLocalControl = true
    private var sessionRequestedAt: TimeInterval = 0
    private var retryCount = 0
    /// 会话请求次数上限。日志证据：iOS 首次不回连时，连续密集重试均无效，
    /// 反而会让 CarPlay 守护进程进入退化状态。因此把 3 次密集重试压缩为 2 次稀疏重试。
    private let maxSessionRetries = 2
    var onLog: ((String) -> Void)?
    var onFinished: ((String) -> Void)?
    var onStage: ((String) -> Void)?
    var onPlayback: ((CarPlayMusicControl.Playback?) -> Void)?

    func start(configuration: ReceiverConfiguration, identity: AccessoryAuthenticating, expectsLocalControl: Bool = true) {
        stop(); active = true; self.identity = identity; self.configuration = configuration
        self.expectsLocalControl = expectsLocalControl
        let run = generation
        transport.onData = { [weak self] data in self?.receive(data) }
        do {
            // Use transport type 2 for a Wi-Fi accessory connection.
            try transport.start(withIdentifier: configuration.deviceID, transportType: 2)
            stage("Local accessory endpoint created (transport 2); establishing iAP2")
            try transport.send(IAP2Packet.presence)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, self.active, self.generation == run else { return }
                do {
                    let syn = IAP2Packet(control: 0x80, sequence: self.sequence, acknowledgement: 0, session: 0,
                        payload: Data([1, 5, 8, 0, 7, 0xd0, 0, 0xfa, 3, 3, 1, 0, 1]))
                    try self.transport.send(syn.encoded())
                } catch { self.finish("本机数据发送失败：\(error.localizedDescription)") }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self, self.active, self.generation == run, !self.requested else { return }
                self.finish("连接启动超时（链路=\(self.linked)，认证=\(self.authenticated)，识别=\(self.identified)）")
            }
            // 控制连接超时：根据是否发出过 0x4301 给出分层诊断，而不是笼统提示。
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
                guard let self, self.active, self.generation == run, self.expectsLocalControl, !self.controlConnected else { return }
                if !self.requested {
                    self.finish("iOS 未下发 CarPlay 会话请求（0x4300），请确认 iPhone 已信任本机并忽略旧车记录后重试。")
                } else {
                    let waited = self.sessionRequestedAt > 0 ? Int(ProcessInfo.processInfo.systemUptime - self.sessionRequestedAt) : 45
                    self.finish("已发出 \(self.retryCount + 1) 次会话请求，等待 \(waited) 秒仍未收到控制连接。SSID/密码/信道已正确时，通常是 iOS CarPlay 会话进入停滞：请彻底关闭 App、锁屏 1–2 分钟、开关 Wi-Fi 后再试（详见诊断日志）。")
                }
            }
        } catch { finish("本机传输连接失败：\(error.localizedDescription)") }
    }
    func stop() {
        if active && metadataSubscribed { try? send(IAP2Message(id: 0x5002, parameters: [])) }
        metadataSubscribed = false
        onPlayback?(nil)
        active = false; generation = UUID(); transport.stop(); transport.onData = nil; parser = IAP2Parser()
        identity = nil; configuration = nil; messageBytes = Data(); sequence = 0x10; acknowledgement = 0
        session = 1; lastPayloadSequence = nil; linked = false; authenticated = false; identified = false; requested = false; controlConnected = false
        sessionRequestedAt = 0; retryCount = 0
    }
    func didConnectControl() {
        guard active else { return }
        controlConnected = true
        stage("CarPlay control connected; negotiating session")
    }
    private func requestSession(_ configuration: ReceiverConfiguration) throws {
        let wifi = try AccessoryMessages.WiFi(ssid: configuration.ssid, password: configuration.password, channel: configuration.wifiChannel)
        try send(AccessoryMessages.startSession(address: configuration.address, port: configuration.port,
            deviceID: configuration.deviceID, wifi: wifi))
    }
    private func stage(_ message: String) { onLog?(message); onStage?(message) }
    private func finish(_ message: String) { onLog?(message); stop(); onFinished?(message) }
    private func ack() throws {
        try transport.send(IAP2Packet(control: 0x40, sequence: sequence, acknowledgement: acknowledgement, session: 0).encoded())
    }
    private func send(_ message: IAP2Message) throws {
        sequence &+= 1
        try transport.send(IAP2Packet(control: 0x40, sequence: sequence, acknowledgement: acknowledgement,
            session: session, payload: message.encoded()).encoded())
        onLog?(String(format: "TX iAP2 message 0x%04X", message.id))
    }
    private func receive(_ data: Data) {
        guard active else { return }
        do {
            for event in try parser.append(data) {
                switch event {
                case .presence: onLog?("Local iOS service answered iAP2 presence detect")
                case .packet(let packet):
                    acknowledgement = packet.sequence
                    if packet.control & 0x20 != 0 { throw ProtocolError.malformed("iOS reset the iAP2 link") }
                    if packet.control & 0x80 != 0 {
                        guard packet.payload.count >= 13 else { throw ProtocolError.malformed("short iAP2 SYN") }
                        session = packet.payload[packet.payload.startIndex + 10]
                        linked = true; try ack(); stage("Local iAP2 link connected; awaiting accessory authentication")
                        continue
                    }
                    guard linked, packet.session == session, !packet.payload.isEmpty else { continue }
                    try ack()
                    if lastPayloadSequence == packet.sequence { continue }
                    lastPayloadSequence = packet.sequence
                    guard messageBytes.count + packet.payload.count <= 65535 else { throw ProtocolError.limitExceeded("iAP2 control reassembly") }
                    messageBytes.append(packet.payload)
                    while messageBytes.count >= 6 {
                        let count = Int(messageBytes[messageBytes.startIndex + 2]) * 256 + Int(messageBytes[messageBytes.startIndex + 3])
                        guard count >= 6 else { throw ProtocolError.malformed("control length") }
                        guard messageBytes.count >= count else { break }
                        let message = try IAP2Message.parse(Data(messageBytes.prefix(count)))
                        messageBytes = Data(messageBytes.dropFirst(count))
                        try handle(message)
                        if !active { return }
                    }
                }
            }
        } catch { finish("本机配件会话失败：\(error.localizedDescription)") }
    }
    private func handle(_ message: IAP2Message) throws {
        guard let identity, let configuration else { return }
        onLog?(String(format: "RX iAP2 message 0x%04X", message.id))
        switch message.id {
        case 0xaa00:
            let run = generation
            authQueue.async { [weak self] in
                let result = Result { try identity.iap2CertificateParameters() }
                DispatchQueue.main.async {
                    guard let self, self.active, self.generation == run else { return }
                    switch result {
                    case .success(let params):
                        do {
                            try self.send(IAP2Message(id: 0xaa01, parameters: params.map { IAP2Parameter(id: $0.id, value: $0.value) }))
                        } catch { self.finish("发送配件证书失败：\(error.localizedDescription)") }
                    case .failure(let error):
                        self.finish("读取配件证书失败：\(error.localizedDescription)")
                    }
                }
            }
        case 0xaa02:
            guard let challenge = message.parameters.first(where: { $0.id == 0 })?.value else { throw ProtocolError.malformed("missing authentication challenge") }
            let run = generation
            authQueue.async { [weak self] in
                let result = Result { try identity.sign(challenge: challenge) }
                DispatchQueue.main.async {
                    guard let self, self.active, self.generation == run else { return }
                    switch result {
                    case .success(let signature):
                        do {
                            try self.send(IAP2Message(id: 0xaa03, parameters: [IAP2Parameter(id: 0, value: signature)]))
                        } catch { self.finish("发送认证签名失败：\(error.localizedDescription)") }
                    case .failure(let error):
                        self.finish("认证签名失败：\(error.localizedDescription)")
                    }
                }
            }
        case 0xaa04: finish("iOS 拒绝了配件认证（0xAA04）")
        case 0xaa05: authenticated = true; stage("iOS accepted accessory authentication")
        case 0x1d00: try send(AccessoryMessages.identification(name: configuration.name, deviceID: configuration.deviceID))
        case 0x1d02:
            identified = true; stage("iOS accepted accessory identification; waiting for CarPlay availability")
            if !metadataSubscribed {
                do {
                    try send(CarPlayMusicControl.subscription()); metadataSubscribed = true
                    onLog?("已订阅手机音乐播放状态。")
                } catch { onLog?("音乐状态订阅失败：\(error.localizedDescription)；继续 CarPlay 会话。") }
            }
        case 0x5001:
            guard authenticated, identified else { return }
            do {
                if let state = try CarPlayMusicControl.playback(in: message) {
                    onPlayback?(state); onLog?("手机音乐播放状态：\(state.title)")
                }
            } catch { onLog?("忽略无效音乐状态：\(error.localizedDescription)") }
        case 0x1d03:
            let rejected = message.parameters.map { String(format: "%04X:%@", $0.id, $0.value.prefix(32).map { String(format: "%02X", $0) }.joined()) }.joined(separator: ",")
            finish("iOS 拒绝了配件识别（0x1D03）：\(rejected)")
        case 0x4300:
            guard authenticated, identified else { throw ProtocolError.malformed("CarPlay availability before authentication/identification") }
            for group in message.parameters {
                let nested = try IAP2Parameter.parse(group.value)
                if let value = nested.first(where: { $0.id == 0 })?.value.first {
                    onLog?("CarPlay availability transport \(group.id): \(value)")
                }
            }
            // 幂等保护：0x4300 可能重复到达，已请求或已连上则不重复发 0x4301。
            if controlConnected || requested { return }
            try requestSession(configuration)
            requested = true
            sessionRequestedAt = ProcessInfo.processInfo.systemUptime
            // 分层诊断：记录 0x4301 的关键字段（不记录密码明文），便于对比两个版本。
            let channel = configuration.wifiChannel
            let maskedPassword = configuration.password.isEmpty ? "开放网络" : "已设置(\(configuration.password.utf8.count)字节)"
            onLog?(String(format: "会话请求 #%d: 回连=%@:%d SSID=%@ 信道=%d 密码=%@ 设备=%@",
                          retryCount + 1, configuration.address, configuration.port, configuration.ssid, channel, maskedPassword, configuration.deviceID))
            RuntimeDiagnostics.shared.noteSessionRequest()
            RuntimeDiagnostics.shared.record(String(format: "[0x4301] #%d 回连=%@:%d 信道=%d SSID字节=%d",
                                                     retryCount + 1, configuration.address, configuration.port, channel, configuration.ssid.utf8.count))

            if expectsLocalControl {
                // 关键优化：只在首次请求的 6 秒后做一次"探活式"重试。日志显示首次不回连时
                // 密集重试（3/6/9s）全部无效，因此取消密集重试，保留一次稀疏重试应对偶发丢失。
                let run = generation
                DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
                    guard let self, self.active, self.generation == run, !self.controlConnected,
                          self.retryCount < self.maxSessionRetries else { return }
                    self.retryCount += 1
                    self.onLog?("首次会话请求 6 秒未回连，发起第 \(self.retryCount + 1) 次稀疏重试")
                    do {
                        // 接口可能在启动后才拿到正确地址（例如 Wi-Fi 刚连上），重试前刷新一次。
                        var updated = configuration
                        if let refreshed = try? ReceiverConfiguration.resolveCarPlayAddress(preferringSameSubnetAs: configuration.host),
                           refreshed != configuration.address {
                            updated.address = refreshed
                            self.configuration = updated
                            self.onLog?("回连地址已刷新：\(configuration.address) → \(refreshed)")
                        }
                        try self.requestSession(updated)
                    }
                    catch { self.finish("重试连接失败：\(error)") }
                }
            }
            stage(expectsLocalControl
                ? "CarPlay session requested on \(configuration.address):\(configuration.port); awaiting TCP connection"
                : "CarPlay requested on \(configuration.name) (\(configuration.address):\(configuration.port)). Keep this app open and check the iPad display.")
        default: onLog?(String(format: "Unhandled accessory message 0x%04X", message.id))
        }
    }
}
