import Foundation
import Darwin

struct ReceiverConfiguration {
    var name = "MotoCar"
    static let discoveryType = "_tds-carkit._tcp."
    var address: String
    var ssid: String
    var password: String
    var port: UInt16 = 7000
    var width = InstrumentVideoProfile.width
    var height = InstrumentVideoProfile.height
    /// 向 iOS 上报的 CarPlay 显示帧率能力上限（恒为正数；自动档上报默认 30）。
    /// 亿连转码侧的「自动跟随车机」由 EasyConnSender.start(maximumFPS: 0) 单独表达，与此字段无关。
    var maximumFPS = InstrumentVideoProfile.maximumFPS
    var wifiChannel: UInt8 = 36
    /// 车机地址，仅用于重试时按同网段重新选择本机回连地址。
    var host: String? = nil
    var squareCarPlay = false
    // 本机模式只接收视频，音乐仍由 iPhone 输出；不声明虚拟 CarPlay 音频接收能力。
    var audioEnabled = false
    var rightHandDrive = false
    let deviceID: String

    static func localIPv4Addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(cString: host)
                if String(cString: entry.pointee.ifa_name) == "en0" { result.insert(value, at: 0) }
                else { result.append(value) }
            }
        }
        return result
    }
    /// 选出用于 0x4301 回连的本机地址。
    ///
    /// 日志证据：曾出现请求地址是 192.168.15.122（陈旧/个人热点接口），而车机与手机实际在
    /// 192.168.43.x。iOS 只有拿到与当前 Wi-Fi 相符的地址才会回连 7000，选错必然失败。
    /// 策略：优先与车机同网段的地址（按接口真实掩码，不再假定 /24），其次 en0（WiFi）。
    static func resolveCarPlayAddress(preferringSameSubnetAs host: String?) throws -> String {
        let candidates = localIPv4Addresses()
        guard !candidates.isEmpty else { throw ConfigurationError("请先让手机接入 Wi-Fi，再开启 CarPlay。") }
        let list = candidates.joined(separator: ",")
        RuntimeDiagnostics.shared.record("本机 IPv4 候选=[\(list)] 车机=\(host ?? "未配置")")
        if let host, let match = candidates.first(where: { sameIPv4Subnet($0, host) }) {
            RuntimeDiagnostics.shared.record("回连地址选择与车机同网段：\(match)（按接口真实掩码判断）")
            return match
        }
        let chosen = candidates[0]  // localIPv4Addresses 已将 en0 置于首位
        RuntimeDiagnostics.shared.record("回连地址选择首选接口：\(chosen)（未找到与车机同网段的地址，可能影响回连）")
        return chosen
    }

    private static func ipv4Value(_ address: String) -> UInt32? {
        var parsed = in_addr()
        guard inet_pton(AF_INET, address, &parsed) == 1 else { return nil }
        return UInt32(bigEndian: parsed.s_addr)
    }

    /// MyCarplay 1.9 引入 Network.framework 的接口枚举；这里从 ifaddrs 读取同一份真实 netmask，
    /// 避免把 /16、/22 等热点网段误判成不同网段（原先固定 /24 前缀）。
    static func sameIPv4Subnet(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = ipv4Value(lhs), let right = ipv4Value(rhs) else { return false }
        var mask: UInt32 = 0xFFFFFF00
        var first: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&first) == 0 {
            defer { freeifaddrs(first) }
            var current = first
            while let entry = current {
                defer { current = entry.pointee.ifa_next }
                guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                      let netmask = entry.pointee.ifa_netmask, netmask.pointee.sa_family == UInt8(AF_INET) else { continue }
                // sockaddr 的 sa_data 前两字节不是地址本身，必须按 sockaddr_in 读取 sin_addr。
                let sin = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee
                guard UInt32(bigEndian: sin.sin_addr.s_addr) == left else { continue }
                let net = UnsafeRawPointer(netmask).assumingMemoryBound(to: sockaddr_in.self).pointee
                mask = UInt32(bigEndian: net.sin_addr.s_addr)
                break
            }
        }
        return left & mask == right & mask
    }

    /// Personal Hotspot exposes an active bridge interface; never infer it from
    /// a cellular address or a hard-coded 172.20.10.x subnet.
    static func personalHotspotAddress() -> String? {
        #if targetEnvironment(macCatalyst) || os(macOS)
        return nil
        #else
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var current = first
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard String(cString: entry.pointee.ifa_name).hasPrefix("bridge"),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
        #endif
    }
    static func persistentDeviceID() -> String {
        if let existing = UserDefaults.standard.string(forKey: "receiverDeviceID") { return existing }
        var random = [UInt8](repeating: 0, count: 6)
        _ = SecRandomCopyBytes(kSecRandomDefault, random.count, &random)
        random[0] = (random[0] | 2) & 0xfe
        let value = random.map { String(format: "%02X", $0) }.joined(separator: ":")
        UserDefaults.standard.set(value, forKey: "receiverDeviceID")
        return value
    }
    func validate(requiresLocalAddress: Bool = true, requiresWiFiCredentials: Bool = true) throws {
        var parsed = in_addr()
        guard inet_pton(AF_INET, address, &parsed) == 1 else {
            throw ConfigurationError("请选择具有有效 IPv4 地址的接收端。")
        }
        if requiresLocalAddress && !Self.localIPv4Addresses().contains(address) {
            throw ConfigurationError("请选择本机网络连接的 IP 地址。")
        }
        guard requiresWiFiCredentials else { return }
        guard !ssid.isEmpty, ssid.utf8.count <= 32 else { throw ConfigurationError(ssid.isEmpty ? "请先输入 Wi-Fi 名称，再启动连接。" : "Wi-Fi 名称不能超过 32 个 UTF-8 字节。") }
        guard password.isEmpty || (8...63).contains(password.utf8.count) else {
            throw ConfigurationError("Wi-Fi 密码应为 8 至 63 个字节；开放网络无需密码。")
        }
    }
}
import Security

struct ConfigurationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
