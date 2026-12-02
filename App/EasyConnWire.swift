import Foundation
import CoreFoundation

/// 与 Windows 实验接收端共享的标准明文包格式；不包含官方 SDK 授权逻辑。
enum EasyConnWire {
    static let maxPayload = 4 * 1024 * 1024
    enum Failure: Error, LocalizedError {
        case invalid(String)
        var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
    }
    struct Packet {
        let command: UInt32
        let body: Data
        let extra: UInt32
        init(command: UInt32, body: Data, extra: UInt32 = 0) {
            self.command = command; self.body = body; self.extra = extra
        }
    }
    struct TouchEvent: Equatable {
        enum Phase: Equatable { case down, move, up }
        let phase: Phase
        let x: Int
        let y: Int
        let slot: Int
        var isDown: Bool { phase != .up }
    }
    struct BusinessObservation {
        let message: String
        let reply: UInt32?
    }

    /// 未识别格式的触点正文按十六进制输出（仅坐标类数值，不含密钥或媒体数据），供实机日志比对协议格式。
    static func rawTouchDiagnostic(_ data: Data) -> String {
        data.prefix(64).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// 解析标准 10 字节 0x40010 单指触摸事件；按键事件（keyCode != 0）与多指副触点返回 nil。
    static func touchEvent(from packet: Packet) -> TouchEvent? {
        guard packet.command == 0x40010, packet.body.count == 10 else { return nil }
        let eventType = Int(integer(packet.body, 0, 2))
        let x = Int(integer(packet.body, 2, 2))
        let y = Int(integer(packet.body, 4, 2))
        let slot = Int(integer(packet.body, 6, 2))
        let keyCode = Int(integer(packet.body, 8, 2))
        guard keyCode == 0, slot == 0 else { return nil }
        let phase: TouchEvent.Phase
        switch eventType & 0xFF {
        case 0: phase = .down
        case 2: phase = .move
        case 1, 3: phase = .up
        default: return nil
        }
        return TouchEvent(phase: phase, x: x, y: y, slot: slot)
    }

    /// 福特车系触控坐标空间：MyCarplay 1.9.1 反汇编显示触控模式标志置位时硬编码 800×448 作为触控上报空间；
    /// 车机若以该空间报点，按车机分辨率校验会越界，这里作为第二候选坐标空间参与解析与映射。
    static let fordTouchBounds = (width: 800, height: 448)

    /// 解析控制通道 0x0020 车机屏幕触摸事件。该命令官方未公开，实测 18 字节；
    /// 按亿连控制通道的 u32 字段风格解析：动作 u32、x u32、y u32、触点号 u32、键值 u16。
    /// 只校验格式本身（长度/动作/键值/触点号/坐标绝对上限），不再用视频编码尺寸裁剪坐标——
    /// 触点坐标空间是「车机屏幕显示区域」，与「视频编码尺寸」是两个不同概念：车机屏幕物理分辨率
    /// 可能大于它请求的视频尺寸（例如屏幕 1920×720、视频 800×384），此时用编码尺寸做边界校验
    /// 会把大片合法触摸判为格式错误直接丢弃，正是「分辨率不同导致点屏幕没反应」的根因。
    /// 坐标空间的归一化统一交给 relayTouch 处理，这里不做任何基于分辨率的取舍。
    static let maxTouchCoordinate = 16384
    static func screenTouchEvent(from packet: Packet) -> TouchEvent? {
        guard packet.command == 0x0020, packet.body.count == 18 else { return nil }
        let action = Int(integer(packet.body, 0))
        let x = Int(integer(packet.body, 4))
        let y = Int(integer(packet.body, 8))
        let slot = Int(integer(packet.body, 12))
        let keyCode = Int(integer(packet.body, 16, 2))
        guard (0...3).contains(action), keyCode == 0, (0...9).contains(slot),
              (0..<maxTouchCoordinate).contains(x), (0..<maxTouchCoordinate).contains(y) else { return nil }
        let phase: TouchEvent.Phase
        switch action {
        case 0: phase = .down
        case 2: phase = .move
        default: phase = .up
        }
        return TouchEvent(phase: phase, x: x, y: y, slot: slot)
    }

    /// 将车机画面坐标反向映射回等比缩放前的 CarPlay 逻辑坐标；宽高一致时为精确 1:1 映射。
    static func mapTouch(x: Int, y: Int, captureWidth: Int, captureHeight: Int,
                         sourceWidth: Int, sourceHeight: Int) -> (x: UInt16, y: UInt16)? {
        guard captureWidth > 0, captureHeight > 0, sourceWidth > 0, sourceHeight > 0 else { return nil }
        let scale = min(Double(captureWidth) / Double(sourceWidth), Double(captureHeight) / Double(sourceHeight))
        guard scale > 0 else { return nil }
        let originX = (Double(captureWidth) - Double(sourceWidth) * scale) / 2.0
        let originY = (Double(captureHeight) - Double(sourceHeight) * scale) / 2.0
        let mappedX = Int(((Double(x) - originX) / scale).rounded())
        let mappedY = Int(((Double(y) - originY) / scale).rounded())
        let clampedX = min(max(mappedX, 0), sourceWidth - 1)
        let clampedY = min(max(mappedY, 0), sourceHeight - 1)
        return (UInt16(clamping: clampedX), UInt16(clamping: clampedY))
    }

    /// 仅记录按键相关能力；不输出仪表标识、蓝牙名称、令牌或完整握手 JSON。
    static func buttonCapabilityDiagnostic(_ data: Data) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "仪表按键能力：握手不是有效 JSON 对象，无法判断。"
        }
        let keys = ["transportType", "bluetoothPolicy", "supportFunction", "supportFunctionEx",
                    "supportHID", "supportDownloadScreenEvt", "supportScreenTouch", "supportPhoneControlMirror"]
        let fields = keys.map { key -> String in
            guard let value = json[key] else { return "\(key)=未声明" }
            guard let number = value as? NSNumber else { return "\(key)=类型无效" }
            let isBoolean = CFGetTypeID(number) == CFBooleanGetTypeID()
            if key.hasPrefix("support"), !["supportFunction", "supportFunctionEx"].contains(key) {
                return "\(key)=\(isBoolean ? (number.boolValue ? "true" : "false") : "类型无效")"
            }
            guard !isBoolean, number.doubleValue.isFinite,
                  number.doubleValue.rounded() == number.doubleValue else { return "\(key)=类型无效" }
            return "\(key)=\(number.stringValue)"
        }
        let ble: String
        if let number = json["supportFunction"] as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(),
           let mask = Int64(number.stringValue) {
            ble = (mask & 16384) != 0 ? "true" : "false"
        } else { ble = "未知" }
        return "仪表按键能力：" + fields.joined(separator: " ") + " BLE_HID能力位=\(ble)；声明不代表蓝牙已连接。"
    }

    /// 采集辅助消息，不执行按键；普通请求明确回复不支持，响应和单向事件不回包。
    static func observeBusiness(_ packet: Packet) -> BusinessObservation {
        let head = String(format: "cmd=0x%08X bytes=%d", packet.command, packet.body.count)
        let reply: UInt32? = needsBusinessReply(packet.command) ? 0x80000010 : nil
        if packet.command == 0x10760 {
            guard let json = try? JSONSerialization.jsonObject(with: packet.body) as? [String: Any],
                  let status = jsonInteger(json["status"]), (0...3).contains(status) else {
                return BusinessObservation(message: "BLE HID 状态采集 \(head)；status 缺失或无效，未修改状态。", reply: 0x80000020)
            }
            let names = ["默认", "注册成功", "注册失败", "断开"]
            return BusinessObservation(message: "BLE HID 状态采集 \(head) status=\(status)(\(names[Int(status)]))；仪表通知，不代表本应用已收到系统按键。", reply: 0x10761)
        }
        if packet.command == 0x10600 {
            guard packet.body.count >= 16 else {
                return BusinessObservation(message: "扩展协议采集 \(head)；不足 16 字节扩展头，未执行。", reply: 0x80000020)
            }
            let subcommand = integer(packet.body, 0)
            let channel = integer(packet.body, 4)
            let request = integer(packet.body, 8)
            let response = integer(packet.body, 12)
            let header = String(format: "subCmd=0x%08X channel=%u request=%u response=%u", subcommand, channel, request, response)
            let nested = Packet(command: subcommand, body: Data(packet.body.dropFirst(16)))
            if subcommand == 0x10350, response == 0 {
                let observation = observeBusiness(nested)
                return BusinessObservation(message: "扩展协议采集 \(head) \(header)；\(observation.message)；忽略扩展按键操作。", reply: reply)
            }
            return BusinessObservation(message: "扩展协议采集 \(head) \(header)；仅记录头字段，不执行、不输出载荷。", reply: reply)
        }
        if packet.command == 0x10350 {
            guard let fields = buttonFields(packet.body) else {
                return BusinessObservation(message: "按键采集 \(head)；code/type 缺失或不是有效整数，未执行。", reply: 0x80000020)
            }
            let name: String
            switch fields.code {
            case 4353: name = "焦点向后"
            case 4354: name = "焦点向前"
            case 4355: name = "焦点左"
            case 4356: name = "焦点右"
            case 4357: name = "焦点上"
            case 4358: name = "焦点下"
            case 4359: name = "确认"
            case 4224: name = "返回"
            case 4160: name = "播放"
            case 4161: name = "下一首"
            case 4162: name = "上一首"
            case 4163: name = "暂停"
            case 4167: name = "播放/暂停"
            case 4176: name = "音量加"
            case 4177: name = "音量减"
            case 4128: name = "导航"
            case 4144: name = "语音助手"
            default: name = "未知功能"
            }
            let action: String
            switch fields.type {
            case 2: action = "单击"
            case 3: action = "双击"
            case 4: action = "长按"
            default: action = "未知操作"
            }
            let code = String(format: "0x%08X", UInt32(bitPattern: fields.code))
            return BusinessObservation(message: "按键采集 \(head) code=\(fields.code)(\(code)，SDK:\(name)) type=\(fields.type)(SDK:\(action))；忽略操作，仅作协议应答。", reply: 0x10351)
        }
        if packet.command == 0x40010 {
            guard packet.body.count == 10 else {
                return BusinessObservation(message: "屏幕/按键采集 \(head)；不是标准 10 字节事件，未执行。", reply: reply)
            }
            let values = stride(from: 0, to: 10, by: 2).map { integer(packet.body, $0, 2) }
            return BusinessObservation(message: "屏幕/按键采集 \(head) eventType=\(values[0]) x=\(values[1]) y=\(values[2]) slot=\(values[3]) keyCode=\(values[4])；仅采集未执行。", reply: reply)
        }
        let candidate = buttonFields(packet.body).map { " 候选按键 code=\($0.code) type=\($0.type)" } ?? ""
        return BusinessObservation(message: "仪表业务采集 \(head)\(candidate)；\(reply == nil ? "响应或单向消息，不回包" : "未实现，返回不支持")。", reply: reply)
    }

    /// 只提取数值按键字段，不把其他业务数据写入日志。
    private static func buttonFields(_ data: Data) -> (code: Int32, type: Int32)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = jsonInteger(json["code"]), let type = jsonInteger(json["type"]) else { return nil }
        return (code, type)
    }
    private static func jsonInteger(_ value: Any?) -> Int32? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue >= Double(Int32.min), number.doubleValue <= Double(Int32.max),
              number.doubleValue.rounded() == number.doubleValue else { return nil }
        return number.int32Value
    }
    static func needsBusinessReply(_ command: UInt32) -> Bool {
        guard command & 0x80000001 == 0, command & 0xFF000000 != 0x60000000 else { return false }
        return ![UInt32(262160), 196656, 196640, 196672, 66224, 17170464, 17170480, 1610612816, 17367072].contains(command)
    }
    static func integer(_ bytes: Data, _ offset: Int, _ count: Int = 4) -> UInt32 {
        (0..<count).reduce(UInt32(0)) { $0 | UInt32(bytes[bytes.startIndex + offset + $1]) << ($1 * 8) }
    }
    static func little(_ value: UInt32, count: Int = 4) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }
    static func business(_ command: UInt32, _ body: Data = Data(), extra: UInt32 = 0) -> Data {
        let size = UInt32(body.count + 16)
        return little(command) + little(size) + little(command ^ size) + little(extra) + body
    }
    static func control(_ command: UInt32, _ body: Data = Data()) -> Data {
        little(command, count: 2) + little(UInt32(body.count), count: 2) + little(0) + body
    }
    /// 增量解析，不将 TCP 的一次接收视为一个完整业务包。
    static func next(_ buffer: inout Data, business: Bool) throws -> Packet? {
        let header = business ? 16 : 8
        guard buffer.count >= header else { return nil }
        let command = integer(buffer, 0, business ? 4 : 2)
        let size: Int
        let extra: UInt32
        if business {
            let total = integer(buffer, 4)
            guard total >= 16, total <= UInt32(maxPayload + 16),
                  integer(buffer, 8) == command ^ total else {
                throw Failure.invalid("亿连业务包头校验失败")
            }
            extra = integer(buffer, 12)
            size = Int(total) - 16
        } else {
            guard integer(buffer, 4) == 0 else { throw Failure.invalid("不支持扩展或加密投屏头") }
            extra = 0
            size = Int(integer(buffer, 2, 2))
        }
        guard buffer.count >= header + size else { return nil }
        let body = Data(buffer.dropFirst(header).prefix(size))
        buffer = Data(buffer.dropFirst(header + size))
        return Packet(command: command, body: body, extra: extra)
    }
    /// 32 字节普通视频配置；能力和模式按 SDK 字段边界解析，不作为整字保留位判断。
    struct Capture {
        let width: Int
        let height: Int
        let encoder: Int
        let framesPerSecond: Int
        let bitrate: Int
        let supportedCodecs: UInt32
        let captureMode: Int
        let touchMode: Int
        let orientation: Int
        let displayID: Int
        let videoType: Int
        let supportExtendedProtocol: Int
        let reserved: UInt32

        init(_ data: Data) throws {
            guard data.count == 32 else { throw Failure.invalid("仅支持 32 字节普通视频配置，实际 bytes=\(data.count)") }
            width = Int(integer(data, 0, 2)); height = Int(integer(data, 2, 2))
            framesPerSecond = Int(integer(data, 4)); encoder = Int(integer(data, 8))
            supportedCodecs = integer(data, 12)
            bitrate = Int(integer(data, 20))
            captureMode = Int(integer(data, 24, 1)); touchMode = Int(integer(data, 25, 1))
            orientation = Int(integer(data, 26, 1)); displayID = Int(integer(data, 27, 1))
            videoType = Int(integer(data, 28, 1)); supportExtendedProtocol = Int(integer(data, 29, 1))
            reserved = integer(data, 30, 2)
            guard (16...4096).contains(width), (16...4096).contains(height) else {
                throw Failure.invalid("视频尺寸不支持：\(width)×\(height)，范围 16–4096")
            }
            guard encoder == 2 else { throw Failure.invalid("仅支持 H.264，实际 encoder=\(encoder)") }
            guard (0...60).contains(framesPerSecond) else { throw Failure.invalid("帧率不支持：fps=\(framesPerSecond)，范围 0–60") }
            guard (0...100_000_000).contains(bitrate) else { throw Failure.invalid("码率不支持：bitrate=\(bitrate)，范围 0–100 Mbps") }
            // 低四位为拉伸、单线程、软件编码和固定码率偏好；转发已有 H.264 时不重编码。
            guard captureMode & ~0x0F == 0 else { throw Failure.invalid("采集模式不支持：capScreenMode=\(captureMode)") }
            guard (0...4).contains(orientation) else { throw Failure.invalid("方向不支持：orientation=\(orientation)") }
            guard displayID == 0 else { throw Failure.invalid("仅支持主显示：displayId=\(displayID)") }
            guard videoType == 0 else { throw Failure.invalid("仅支持普通视频：videoType=\(videoType)") }
        }
        /// 保持实际码流尺寸；请求方有扩展能力字段时，显式回复 0，避免声明尚未实现的扩展协议。
        func makeReply(width: Int, height: Int) -> Data {
            var result = EasyConnWire.little(UInt32(encoder)) + EasyConnWire.little(UInt32(width), count: 2) + EasyConnWire.little(UInt32(height), count: 2)
            if supportExtendedProtocol != 0 { result.append(0) }
            return result
        }
        var reply: Data { makeReply(width: width, height: height) }
    }
    /// 只输出固定视频配置的数值字段，不输出后缀数据或完整正文。
    static func captureDiagnostic(_ data: Data) -> String {
        guard data.count == 32 else { return "bytes=\(data.count)，不是 32 字节普通配置" }
        let fields: [(String, Int, Int)] = [
            ("width",0,2), ("height",2,2), ("fps",4,4), ("encoder",8,4),
            ("supportCodec",12,4), ("minQuality",16,2), ("maxQuality",18,2), ("bitrate",20,4),
            ("capScreenMode",24,1), ("touchMode",25,1), ("orientation",26,1), ("displayId",27,1),
            ("videoType",28,1), ("supportExtendProtocol",29,1), ("reserved",30,2)
        ]
        return fields.map { "\($0.0)=\(integer(data, $0.1, $0.2))" }.joined(separator: " ")
    }

}

/// 二维码仅携带参数，不向其中的 HTTP URL 请求网页或发送视频。
struct EasyConnInvitation {
    let host: String
    let ssid: String
    let password: String
    let name: String
    let wifiChannel: UInt8?
    static func ipv4(_ value: String) throws -> String {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) && UInt8($0) != nil }),
              let first = UInt8(parts[0]), first > 0, first != 127, first < 224,
              value != "255.255.255.255" else { throw EasyConnWire.Failure.invalid("请输入仪表所在网络的有效 IPv4 地址") }
        return parts.map { String(UInt8($0)!) }.joined(separator: ".")
    }
    init(payload: String) throws {
        let raw = Array(payload.utf8)
        for index in raw.indices where raw[index] == 37 {
            guard index + 2 < raw.count, raw[(index + 1)...(index + 2)].allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                throw EasyConnWire.Failure.invalid("二维码百分号编码无效")
            }
        }
        guard payload.utf8.count <= 4096, let components = URLComponents(string: payload),
              ["http", "https", "carbitlink", "easyconn"].contains(components.scheme?.lowercased() ?? ""), components.user == nil,
              components.password == nil, components.port == nil, components.fragment == nil,
              let query = components.percentEncodedQuery else { throw EasyConnWire.Failure.invalid("不是受支持的仪表连接二维码") }
        let hostLower = components.host?.lowercased() ?? ""
        let schemeLower = components.scheme?.lowercased() ?? ""
        let isCarbitDomain = hostLower == "carbit.com.cn" || hostLower.hasSuffix(".carbit.com.cn")
            || hostLower == "carbit.cn" || hostLower.hasSuffix(".carbit.cn")
        let official = isCarbitDomain || ["carbitlink", "easyconn"].contains(schemeLower)
        let legacy = schemeLower == "http" && components.path == "/connect" && (try? Self.ipv4(hostLower)) != nil
        guard official || legacy else { throw EasyConnWire.Failure.invalid("不是受支持的仪表连接二维码") }
        var fields: [String: String] = [:]
        for item in query.split(separator: "&", omittingEmptySubsequences: false) {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2,
                  let name = String(pair[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                  let value = String(pair[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                  fields[name] == nil else { throw EasyConnWire.Failure.invalid("二维码参数重复或编码无效") }
            fields[name] = value
        }
        let action = fields["action"] ?? ""
        let supportedAction = action == "wifi"
            || (official && (action.isEmpty || action == "connect" || (Int(action).map { $0 > 0 && ($0 & 8) != 0 } ?? false)))
        guard supportedAction, let network = fields["ssid"],
              let secret = fields["pwd"], !network.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              network.utf8.count <= 32, !network.contains("\0"),
              secret.isEmpty || ((8...63).contains(secret.utf8.count) && secret.utf8.allSatisfy({ (32...126).contains($0) })) else {
            throw EasyConnWire.Failure.invalid("二维码缺少有效 Wi-Fi 或电脑参数")
        }
        let address = fields["ip"] ?? ""
        if address.isEmpty { host = "" } else { host = try Self.ipv4(address) }
        if legacy && !host.isEmpty {
            guard try Self.ipv4(components.host ?? "") == host else { throw EasyConnWire.Failure.invalid("二维码主机与 ip 参数不一致") }
        }
        guard fields["channel"] == nil || fields["wifiChannel"] == nil else {
            throw EasyConnWire.Failure.invalid("二维码重复指定 Wi-Fi 信道")
        }
        if let rawChannel = fields["channel"] ?? fields["wifiChannel"] {
            guard !rawChannel.isEmpty, rawChannel.utf8.allSatisfy({ (48...57).contains($0) }),
                  let channel = UInt8(rawChannel), (1...196).contains(channel) else {
                throw EasyConnWire.Failure.invalid("二维码 Wi-Fi 信道必须在 1～196 之间")
            }
            wifiChannel = channel
        } else { wifiChannel = nil }
        name = fields["name"] ?? ""
        ssid = network; password = secret
    }
}
