import Foundation

/// 手动连接、设置和扫码共用的配置；密码单独保存到钥匙串。
struct InstrumentSettings: Equatable {
    enum Resolution: String, CaseIterable {
        case autoMatch = "auto"
        case mondeoHalf = "2016x756"
        case wide1920 = "1920x720"
        case wide1600 = "1600x720"
        case hd = "1280x720"
        case wide = "1024x600"
        case wvga = "800x480"
        case haojueInstrument = "800x384"

        var dimensions: (width: Int, height: Int) {
            switch self {
            case .autoMatch, .mondeoHalf: return (2016, 756)
            case .wide1920: return (1920, 720)
            case .wide1600: return (1600, 720)
            case .hd: return (1280, 720)
            case .wide: return (1024, 600)
            case .wvga: return (800, 480)
            case .haojueInstrument: return (InstrumentVideoProfile.width, InstrumentVideoProfile.height)
            }
        }
        var title: String {
            switch self {
            case .autoMatch: return "自动匹配车机（默认 2016 × 756）"
            case .mondeoHalf: return "2016 × 756（蒙迪欧半屏）"
            case .wide1920: return "1920 × 720（超宽车机）"
            case .wide1600: return "1600 × 720（宽屏车机）"
            case .hd: return "1280 × 720"
            case .wide: return "1024 × 600"
            case .wvga: return "800 × 480"
            case .haojueInstrument: return "800 × 384（豪爵仪表）"
            }
        }
    }
    enum FrameRate: String, CaseIterable {
        case auto = "auto"
        case f30 = "30"
        case f60 = "60"

        /// 手动档位的 fps 值；auto 返回 nil 表示跟随车机。
        var fps: Int? { self == .auto ? nil : Int(rawValue) }
        var title: String {
            switch self {
            case .auto: return "自动（默认 \(InstrumentVideoProfile.maximumFPS) fps，省电稳定）"
            default: return "\(rawValue) fps"
            }
        }
    }
    enum AuthMode: String, CaseIterable {
        case localFiles = "local"
        case remoteMFi = "remote"

        var title: String {
            switch self {
            case .localFiles: return "本地文件（Identity 目录）"
            case .remoteMFi: return "远程 MFi 服务（xcertplay）"
            }
        }
        var shortTitle: String {
            switch self {
            case .localFiles: return "本地文件"
            case .remoteMFi: return "远程 MFi"
            }
        }
    }
    var ssid: String
    var password: String
    var host: String
    var keepBackground: Bool
    var liveActivityKeepAlive: Bool = false
    var silentAudioKeepAlive: Bool = true
    var autoConnectInstrument: Bool = false
    var autoStartCarPlay: Bool = false
    var autoStopCarPlayOnDisconnect: Bool = false
    var wifiChannel: UInt8 = 36
    var squareCarPlay: Bool = false
    var discoverInstrument: Bool = false
    var instrumentName: String = ""
    var rightHandDrive: Bool = false
    var resolution: Resolution = .autoMatch
    var negotiatedWidth: Int = 0
    var negotiatedHeight: Int = 0
    var frameRate: FrameRate = .auto
    var forwardHeadUnitTouch: Bool = true
    var authMode: AuthMode = .localFiles
    var remoteMFiURL: String = ""
    var remoteMFiToken: String = ""
    var remoteMFiTokenDirty: Bool = false
    static let weatherCacheOptions = [5, 10, 30, 60]
    var weatherCacheMinutes: Int = 30
    var carPlayPort: UInt16 = 7000
    var passwordIsKnown: Bool

    var resolvedDimensions: (width: Int, height: Int) {
        if resolution == .autoMatch,
           (16...4096).contains(negotiatedWidth), (16...4096).contains(negotiatedHeight) {
            return (negotiatedWidth & ~1, negotiatedHeight & ~1)
        }
        return resolution.dimensions
    }
    var resolutionSummary: String {
        if resolution == .autoMatch {
            if (16...4096).contains(negotiatedWidth), (16...4096).contains(negotiatedHeight) {
                return "自动（\(negotiatedWidth & ~1) × \(negotiatedHeight & ~1)）"
            }
            return "自动（2016 × 756）"
        }
        return "\(resolution.dimensions.width) × \(resolution.dimensions.height)"
    }
    var frameRateSummary: String {
        if frameRate == .auto { return "自动（默认 \(InstrumentVideoProfile.maximumFPS) fps）" }
        return "\(frameRate.fps ?? InstrumentVideoProfile.maximumFPS) fps"
    }

    static func load() throws -> InstrumentSettings {
        var value = preferences()
        let password = try WiFiCredentials.password(for: value.ssid)
        value.password = password ?? ""; value.passwordIsKnown = password != nil
        value.remoteMFiToken = (try? RemoteMFiCredentials.token()) ?? ""
        value.remoteMFiTokenDirty = false
        return value
    }
    static func preferences() -> InstrumentSettings {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "mediaButtonTest")
        defaults.removeObject(forKey: "instrumentButtonBindings")
        let ssid = defaults.string(forKey: "wifiSSID") ?? ""
        let negotiatedW = defaults.integer(forKey: "negotiatedVideoWidth")
        let negotiatedH = defaults.integer(forKey: "negotiatedVideoHeight")
        let validNegotiated = (16...4096).contains(negotiatedW) && (16...4096).contains(negotiatedH)
        return InstrumentSettings(ssid: ssid, password: "", host: defaults.string(forKey: "easyConnHost") ?? "",
            keepBackground: defaults.bool(forKey: "keepLocalConnectionInBackground"),
            liveActivityKeepAlive: defaults.bool(forKey: "liveActivityBLEKeepAlive"),
            silentAudioKeepAlive: defaults.object(forKey: "silentAudioKeepAlive") as? Bool ?? true,
            autoConnectInstrument: defaults.bool(forKey: "autoConnectInstrument"),
            autoStartCarPlay: defaults.bool(forKey: "autoStartCarPlay"),
            autoStopCarPlayOnDisconnect: defaults.bool(forKey: "autoStopCarPlayOnDisconnect"),
            wifiChannel: UInt8(exactly: defaults.integer(forKey: "wifiChannel")).flatMap { (1...196).contains($0) ? $0 : nil } ?? 36,
            squareCarPlay: defaults.bool(forKey: "squareCarPlay"),
            discoverInstrument: defaults.bool(forKey: "discoverInstrument"),
            instrumentName: defaults.string(forKey: "instrumentName") ?? "",
            rightHandDrive: defaults.object(forKey: "rightHandDrive") as? Bool ?? false,
            resolution: Resolution(rawValue: defaults.string(forKey: "carPlayResolution") ?? "") ?? .autoMatch,
            negotiatedWidth: validNegotiated ? (negotiatedW & ~1) : 0,
            negotiatedHeight: validNegotiated ? (negotiatedH & ~1) : 0,
            frameRate: FrameRate(rawValue: defaults.string(forKey: "carPlayFrameRate") ?? "") ?? .auto,
            forwardHeadUnitTouch: defaults.object(forKey: "forwardHeadUnitTouch") as? Bool ?? true,
            authMode: AuthMode(rawValue: defaults.string(forKey: "carPlayAuthMode") ?? "") ?? .localFiles,
            remoteMFiURL: defaults.string(forKey: "remoteMFiServerURL") ?? "",
            remoteMFiToken: "",
            remoteMFiTokenDirty: false,
            weatherCacheMinutes: weatherCacheOptions.contains(defaults.integer(forKey: "weatherCacheMinutes")) ? defaults.integer(forKey: "weatherCacheMinutes") : 30,
            carPlayPort: UInt16(exactly: defaults.integer(forKey: "carPlayPort")).flatMap { $0 > 0 ? $0 : nil } ?? 7000,
            passwordIsKnown: false)
    }
    static func saveNegotiatedDimensions(width: Int, height: Int) {
        guard (16...4096).contains(width), (16...4096).contains(height) else { return }
        let defaults = UserDefaults.standard
        defaults.set(width & ~1, forKey: "negotiatedVideoWidth")
        defaults.set(height & ~1, forKey: "negotiatedVideoHeight")
    }
    static var empty: InstrumentSettings {
        InstrumentSettings(ssid: "", password: "", host: "", keepBackground: false, passwordIsKnown: false)
    }
    var canConnect: Bool {
        passwordIsKnown && (try? validated(requireInstrument: true)) != nil
    }
    /// CarPlay 启动与仪表连接共用这一套网络字段；不读取或猜测手机当前 SSID。
    func sharedWiFiConfiguration() throws -> AccessoryMessages.WiFi {
        return try AccessoryMessages.WiFi(ssid: ssid, password: password, channel: wifiChannel)
    }
    func validated(requireInstrument: Bool) throws -> InstrumentSettings {
        var value = self
        value.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.host.isEmpty { value.host = try EasyConnInvitation.ipv4(value.host) }
        if !ssid.isEmpty {
            _ = try sharedWiFiConfiguration()
        } else if !password.isEmpty || requireInstrument {
            throw ConfigurationError("请输入 Wi-Fi 名称。")
        }
        if requireInstrument && value.host.isEmpty && !discoverInstrument { throw ConfigurationError("请输入仪表的 IPv4 地址。") }
        value.remoteMFiURL = value.remoteMFiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.authMode == .remoteMFi || !value.remoteMFiURL.isEmpty {
            do { value.remoteMFiURL = try RemoteMFiIdentity.validatedServerURL(value.remoteMFiURL) }
            catch { throw ConfigurationError(error.localizedDescription) }
        }
        guard carPlayPort > 0 else { throw ConfigurationError("CarPlay 控制端口必须在 1～65535 之间。") }
        guard Self.weatherCacheOptions.contains(weatherCacheMinutes) else { throw ConfigurationError("天气缓存时间必须是 5、10、30 或 60 分钟。") }
        guard (1...196).contains(wifiChannel) else { throw ConfigurationError("Wi-Fi 信道必须在 1～196 之间。") }
        return value
    }
    @discardableResult
    func save(requireInstrument: Bool = false) throws -> InstrumentSettings {
        var value = try validated(requireInstrument: requireInstrument)
        // 先写钥匙串，失败时不发布不完整的网络配置。
        if !value.ssid.isEmpty {
            try WiFiCredentials.save(value.password, for: value.ssid)
            value.passwordIsKnown = true
        } else { value.passwordIsKnown = false }
        if value.remoteMFiTokenDirty {
            try RemoteMFiCredentials.save(value.remoteMFiToken)
            value.remoteMFiToken = value.remoteMFiToken.trimmingCharacters(in: .whitespacesAndNewlines)
            value.remoteMFiTokenDirty = false
        }
        let defaults = UserDefaults.standard
        defaults.set(value.ssid, forKey: "wifiSSID")
        defaults.set(value.host, forKey: "easyConnHost")
        defaults.set(value.keepBackground, forKey: "keepLocalConnectionInBackground")
        defaults.set(value.liveActivityKeepAlive, forKey: "liveActivityBLEKeepAlive")
        defaults.set(value.silentAudioKeepAlive, forKey: "silentAudioKeepAlive")
        defaults.set(value.autoConnectInstrument, forKey: "autoConnectInstrument")
        defaults.set(value.autoStartCarPlay, forKey: "autoStartCarPlay")
        defaults.set(value.autoStopCarPlayOnDisconnect, forKey: "autoStopCarPlayOnDisconnect")
        defaults.set(Int(value.wifiChannel), forKey: "wifiChannel")
        defaults.set(value.squareCarPlay, forKey: "squareCarPlay")
        defaults.set(value.discoverInstrument, forKey: "discoverInstrument")
        defaults.set(value.instrumentName, forKey: "instrumentName")
        defaults.set(value.rightHandDrive, forKey: "rightHandDrive")
        defaults.set(value.resolution.rawValue, forKey: "carPlayResolution")
        defaults.set(value.frameRate.rawValue, forKey: "carPlayFrameRate")
        defaults.set(value.forwardHeadUnitTouch, forKey: "forwardHeadUnitTouch")
        defaults.set(value.authMode.rawValue, forKey: "carPlayAuthMode")
        defaults.set(value.remoteMFiURL, forKey: "remoteMFiServerURL")
        defaults.set(value.weatherCacheMinutes, forKey: "weatherCacheMinutes")
        defaults.set(Int(value.carPlayPort), forKey: "carPlayPort")
        return value
    }
    func applying(_ invitation: EasyConnInvitation) -> InstrumentSettings {
        var value = self
        value.ssid = invitation.ssid; value.password = invitation.password
        if let channel = invitation.wifiChannel { value.wifiChannel = channel }
        value.host = invitation.host; value.passwordIsKnown = true
        value.discoverInstrument = invitation.host.isEmpty; value.instrumentName = invitation.name
        return value
    }
    /// 选择任一保活方案即表示允许保留后台连接；并不保证系统持续调度。
    var allowsBackgroundConnection: Bool { keepBackground || liveActivityKeepAlive || silentAudioKeepAlive }
}
