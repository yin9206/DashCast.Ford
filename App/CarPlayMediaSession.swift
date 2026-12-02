// SPDX-License-Identifier: GPL-3.0-or-later
// Native event/video session adapted from PlayPort's AirPlaySession and media engine.
import Foundation
import CryptoKit

final class CarPlayMediaSession {
    private let queue: DispatchQueue
    private let secret: SymmetricKey
    private let peerAddress: String
    private var eventListener: MediaTCPListener?
    private var videoListener: MediaTCPListener?
    private var event: MediaTCPConnection?
    private var video: MediaTCPConnection?
    private var timing: MediaTiming?
    private var audio: [Int: CarPlayAudio] = [:]
    private let audioEnabled: Bool
    private let squareCarPlay: Bool
    private var recorded = false
    private var stopped = false
    private var eventReceivedBytes = 0
    private var eventPlaintextBytes = 0
    private var eventMessages = 0
    private var eventResponses = 0
    private var lastEventDiagnostic = -Double.infinity
    private var eventCipher: ControlCipher?
    private var eventParser = RTSPParser(allowResponses: true)
    private var screen: ScreenStream?
    private var cseq = 0
    private var videoPackets = 0
    private var lastKeyframeRequest = -Double.infinity
    var onLog: ((String) -> Void)?
    var onVideo: ((Data) -> Void)?
    var onVehicleUIRequested: (() -> Void)?
    init(queue: DispatchQueue, secret: SymmetricKey, peerAddress: String, audioEnabled: Bool, squareCarPlay: Bool = false) {
        self.queue = queue; self.secret = secret; self.peerAddress = peerAddress; self.audioEnabled = audioEnabled
        self.squareCarPlay = squareCarPlay
    }
    func setup(_ data: Data) throws -> Data {
        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ProtocolError.malformed("SETUP property list")
        }
        onLog?("SETUP fields: \(values.keys.sorted().joined(separator: ", "))")
        var response: [String: Any] = [:]
        if let streams = values["streams"] as? [[String: Any]] {
            var replies: [[String: Any]] = []
            for stream in streams {
                guard let type = stream["type"] as? NSNumber else { throw ProtocolError.malformed("stream type") }
                onLog?("Requested media stream \(type), audio format \((stream["audioFormat"] as? NSNumber)?.stringValue ?? "none")")
                if [100, 101, 102].contains(type.intValue), audioEnabled {
                    let began = ProcessInfo.processInfo.systemUptime
                    let safeFields = ["audioType", "sampleRate", "framesPerPacket", "spf", "ct", "audioLatencyMs", "dataPort", "controlPort", "isMedia", "usingScreen", "supportsDynamicStreamID"]
                    let details = safeFields.compactMap { key -> String? in
                        guard let value = stream[key] else { return nil }
                        if let number = value as? NSNumber { return "\(key)=\(number)" }
                        if key == "audioType", let text = value as? String, text.utf8.count <= 64 { return "audioType=\(text)" }
                        return nil
                    }
                    onLog?("Audio SETUP keys: \(stream.keys.sorted().joined(separator: ",")); \(details.joined(separator: ", "))")
                    guard eventListener != nil, let connectionID = stream["streamConnectionID"] as? NSNumber,
                          let bits = stream["audioFormat"] as? NSNumber else { throw ProtocolError.malformed("audio setup fields") }
                    let format = try ReceiverAudioFormat(bits: bits.uint64Value)
                    let audioType = (stream["audioType"] as? String ?? "").lowercased()
                    let requestsMicrophone = type.intValue == 100 && ["telephony", "speechrecognition", "default"].contains(audioType)
                        && ((stream["input"] as? Bool) == true || (stream["dataPort"] as? NSNumber)?.intValue ?? 0 > 0)
                    let microphonePort = requestsMicrophone ? (stream["dataPort"] as? NSNumber).flatMap { UInt16(exactly: $0.intValue) }.flatMap { $0 > 0 ? $0 : nil } : nil
                    audio.removeValue(forKey: type.intValue)?.stop()
                    let output = try CarPlayAudio(queue: queue, secret: secret, peerAddress: peerAddress,
                        connectionID: connectionID.uint64Value, format: format, microphonePort: microphonePort,
                        onLog: { [weak self] in self?.onLog?($0) })
                    audio[type.intValue] = output
                    replies.append(["type": type, "dataPort": output.dataPort, "controlPort": output.controlPort,
                                    "streamConnectionID": connectionID])
                    onLog?("Audio stream \(type) ready: \(format.name) \(format.sampleRate) Hz / \(format.channels) channels")
                    onLog?(String(format: "Audio SETUP ports: data=%d control=%d; response preparation %.0f ms", output.dataPort, output.controlPort,
                        (ProcessInfo.processInfo.systemUptime - began) * 1000))
                    continue
                }
                guard type.intValue == 110, let connectionID = stream["streamConnectionID"] as? NSNumber else {
                    throw ProtocolError.malformed("unsupported media stream type \(type)")
                }
                guard eventListener != nil else { throw ProtocolError.malformed("screen before initial SETUP") }
                video?.stop(); video = nil; videoListener?.stop()
                screen = ScreenStream(secret: secret, connectionID: connectionID.uint64Value)
                videoPackets = 0
                let listener = try MediaTCPListener(queue: queue, peerAddress: peerAddress); videoListener = listener
                listener.onConnection = { [weak self] connection in
                    guard let self, self.video == nil else { connection.stop(); return }
                    self.video = connection; self.onLog?("Video TCP channel connected")
                    connection.onBytes = { [weak self] bytes in
                        guard let self, let screen = self.screen else { return }
                        do {
                            for unit in try screen.append(bytes) {
                                self.videoPackets += 1
                                if self.videoPackets <= 2 { self.onLog?("Decoded video access unit \(self.videoPackets) (\(unit.count) bytes)") }
                                self.onVideo?(unit)

                            }
                        } catch { self.onLog?("Video rejected: \(error)"); throw error }
                    }
                    connection.onClose = { [weak self] in self?.video = nil; self?.onLog?("Video channel closed") }
                    connection.start()
                }
                replies.append(["type": 110, "dataPort": listener.port])
                onLog?("Video listener ready on port \(listener.port)")
            }
            response["streams"] = replies
        } else {
            guard eventListener == nil else { throw ProtocolError.malformed("duplicate initial SETUP") }
            let timingPort = (values["timingPort"] as? NSNumber)?.intValue ?? 0
            guard (0...65535).contains(timingPort) else { throw ProtocolError.malformed("timing port") }
            timing = try MediaTiming(queue: queue, peerAddress: peerAddress, peerPort: UInt16(timingPort))
            let listener = try MediaTCPListener(queue: queue, peerAddress: peerAddress); eventListener = listener
            listener.onConnection = { [weak self] connection in self?.acceptEvent(connection) }
            response = ["eventPort": listener.port, "timingPort": timing!.port,
                "enabledFeatures": squareCarPlay ? ["viewAreas", "cornerMasks"] : ["viewAreas"]]
            onLog?("Event/timing listeners ready: \(listener.port)/\(timing!.port)")
        }
        return try PropertyListSerialization.data(fromPropertyList: response, format: .binary, options: 0)
    }
    private func acceptEvent(_ connection: MediaTCPConnection) {
        guard event == nil else { connection.stop(); return }
        event = connection
        eventCipher = CarPlayEventChannel.receiverCipher(secret: secret)
        onLog?("Encrypted event channel connected；接收端读取 Events-Read、写入 Events-Write，独立计数器从零开始。")
        connection.onBytes = { [weak self, weak connection] bytes in
            guard let self, let connection, let cipher = self.eventCipher else { return }
            self.eventReceivedBytes += bytes.count
            let plaintext: Data
            do { plaintext = try cipher.receive(bytes) }
            catch {
                self.onLog?("事件解密失败：\(error)；\(self.eventDiagnosticSummary)")
                throw error
            }
            self.eventPlaintextBytes += plaintext.count
            let messages: [RTSPRequest]
            do { messages = try self.eventParser.append(plaintext) }
            catch {
                self.onLog?("事件协议解析失败：\(error)；\(self.eventDiagnosticSummary)")
                throw error
            }
            self.logEventDiagnostics(reason: "收包", force: self.eventReceivedBytes == bytes.count)
            for request in messages {
                self.eventMessages += 1
                if request.method.hasPrefix("RTSP/") || request.method.hasPrefix("HTTP/") {
                    self.observeEventResponse(request)
                    continue
                }
                try connection.send(cipher.encrypt(RTSPResponse().encoded(for: request)))
                if request.method == "POST", request.target.components(separatedBy: "?")[0] == "/command",
                   let command = (try? PropertyListSerialization.propertyList(from: request.body, format: nil)) as? [String: Any] {
                    self.observeCommand(command, channel: "事件")
                    if CarPlayUIRequest.requestsVehicleUI(command) {
                        self.onLog?("收到事件通道车辆界面返回请求，保留 CarPlay 会话。")
                        self.onVehicleUIRequested?()
                    }
                }
            }
        }
        connection.onFailure = { [weak self] reason in
            self?.logEventDiagnostics(reason: reason, force: true)
        }
        connection.onClose = { [weak self, weak connection] in
            guard let self, let connection, self.event === connection else { return }
            self.logEventDiagnostics(reason: "Event channel closed", force: true)
            self.event = nil; self.eventCipher = nil
            // 视频与音频通道不受影响；监听器仍在，手机重建事件通道后触摸回传与关键帧请求自动恢复。
            self.onLog?("事件通道已断开；视频音频继续输出，手机重连事件通道后触摸回传自动恢复。")
        }
        connection.start()
    }
    /// RECORD 应答排入发送队列后，记录媒体会话就绪状态。
    func recordAccepted() {
        guard !stopped, !recorded else { return }
        recorded = true
        onLog?("CarPlay 媒体会话已就绪，等待真实视频和手机音频请求。")
    }

    /// 记录控制和事件通道的资源字段，不输出身份或认证内容。
    func observeCommand(_ command: [String: Any], channel: String) {
        let type = command["type"] as? String ?? "unknown"
        onLog?("CarPlay \(channel)通道命令：\(type.prefix(80))")
        if type == "modesChanged" {
            if let params = command["params"] as? [String: Any] {
                for resource in params["resources"] as? [[String: Any]] ?? [] {
                    let fields = ["resourceID", "entity", "permanentEntity"].compactMap { key -> String? in
                        guard let value = resource[key] as? NSNumber else { return nil }
                        return "\(key)=\(value)"
                    }
                    onLog?("CarPlay resource [\(channel)]: \(fields.joined(separator: ", "))")
                }
                for state in params["appStates"] as? [[String: Any]] ?? [] {
                    let fields = ["appStateID", "entity", "speechMode", "state"].compactMap { key -> String? in
                        guard let value = state[key] as? NSNumber else { return nil }
                        return "\(key)=\(value)"
                    }
                    onLog?("CarPlay appState [\(channel)]: \(fields.joined(separator: ", "))")
                }
            }
        }
    }

    private var eventDiagnosticSummary: String {
        "事件密文接收=\(eventReceivedBytes)B 明文=\(eventPlaintextBytes)B 消息=\(eventMessages) 应答=\(eventResponses)；\(event?.diagnosticSummary ?? "TCP 不可用")"
    }

    private func logEventDiagnostics(reason: String, force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastEventDiagnostic >= 15 else { return }
        lastEventDiagnostic = now
        onLog?("事件通道诊断 [\(reason)]：\(eventDiagnosticSummary)")
    }

    /// 所有事件请求共享同一个发送计数器和序号；不因超时重置加密状态。
    @discardableResult
    private func sendEventCommand(_ command: [String: Any]) throws -> Int {
        guard let event, let eventCipher else { throw ProtocolError.malformed("event channel unavailable") }
        let sequence = cseq + 1
        let plaintext = try CarPlayEventChannel.command(command, sequence: sequence)
        let wire = try eventCipher.encrypt(plaintext)
        cseq = sequence
        let began = ProcessInfo.processInfo.systemUptime
        let verbose = sequence <= 3
        if verbose {
            onLog?("事件命令准备 CSeq=\(sequence) 明文=\(plaintext.count)B 密文=\(wire.count)B；不记录载荷。")
        }
        try event.send(wire) { [weak self, weak event] error in
            guard let self, let event, self.event === event else { return }
            if verbose || error != 0 {
                self.onLog?("事件 TCP 写入完成 CSeq=\(sequence) errno=\(error) 耗时=\(String(format: "%.0f", (ProcessInfo.processInfo.systemUptime - began) * 1000))ms；本机写入完成不代表手机已处理。")
                self.logEventDiagnostics(reason: "写入回调", force: true)
            }
        }
        return sequence
    }

    private func observeEventResponse(_ response: RTSPRequest) {
        eventResponses += 1
        let code = Int(response.target) ?? 0
        if eventResponses <= 5 || !response.body.isEmpty || !(200...299).contains(code) {
            onLog?("事件命令应答：\(CarPlayEventChannel.responseDetails(response))")
        }
    }

    func touch(x: UInt16, y: UInt16, down: Bool) {
        guard event != nil, eventCipher != nil else { return }
        do {
            let report = Data([0, down ? 1 : 0, UInt8(truncatingIfNeeded: x), UInt8(truncatingIfNeeded: x >> 8),
                UInt8(truncatingIfNeeded: y), UInt8(truncatingIfNeeded: y >> 8), 1, 0, 0, 0, 0, 0])
            try sendEventCommand(["type": "hidSendReport", "uuid": "2a2a2a2a", "hidReport": report])
        } catch { onLog?("Touch write failed: \(error)"); event?.stop(); event = nil; eventCipher = nil }
    }
    /// 经现有加密事件通道请求新的 IDR，限制频率以免反复重启发送端编码器。
    func requestKeyframe() {
        guard videoPackets > 0, event != nil, eventCipher != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastKeyframeRequest >= 2 else { return }
        do {
            try sendEventCommand(["type": "forceKeyFrame"])
            lastKeyframeRequest = now
            onLog?("视频关键帧请求已加入事件通道写入队列。")
        } catch { onLog?("视频关键帧请求失败：\(error)"); event?.stop(); event = nil; eventCipher = nil }
    }
    func stop() {
        if !stopped { logEventDiagnostics(reason: "停止会话", force: true) }
        stopped = true
        recorded = false
        audio.values.forEach { $0.stop() }; audio.removeAll()
        eventListener?.stop(); videoListener?.stop(); event?.stop(); video?.stop(); timing?.stop()
        eventListener = nil; videoListener = nil; event = nil; video = nil; timing = nil; screen = nil; eventCipher = nil
    }
    func feedback() throws -> Data? {
        guard !audio.isEmpty, let timing else { return nil }
        let streams = audio.map { $0.value.feedback(type: $0.key, ntp: timing.timestamp()) }
        return try PropertyListSerialization.data(fromPropertyList: ["streams": streams], format: .binary, options: 0)
    }
    /// A stream-specific teardown must not terminate the other live streams.
    func teardown(_ body: Data) throws -> Bool {
        guard !body.isEmpty, let values = try PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any],
              let streams = values["streams"] as? [[String: Any]] else {
            onLog?("完整 TEARDOWN：音频流=\(audio.keys.sorted())")
            stop(); return true
        }
        for stream in streams {
            guard let type = stream["type"] as? NSNumber else { continue }
            onLog?("Stream-specific TEARDOWN: type=\(type)")
            if type.intValue == 110 { video?.stop(); video = nil; videoListener?.stop(); videoListener = nil; screen = nil }
            audio.removeValue(forKey: type.intValue)?.stop()
        }
        return false
    }
    deinit { stop() }
}
