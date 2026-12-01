import UIKit
import AVFoundation

/// 本机 CarPlay 与仪表 H.264 投屏控制台，不提供外部接收或 iPad 发送模式。
final class ReceiverViewController: UIViewController, DashCastAutomationTarget {
    /// 每个应用进程只消费一次启动动作，恢复前台或重新展示首页均不重试。
    private static var handledAppLaunch = false
    private let receiver = NativeReceiver()
    private let sameDevice = SameDeviceProbe()
    private let easyConn = EasyConnSender()
    private let weatherService = InstrumentWeatherService()
    private let pictureInPicture = CarPlayPictureInPicture()
    private let video = H264Surface()
    private let dashboard = CarPlayDashboardView()
    private let backgroundExperiment = CarPlayBackgroundExperiment()
    private let silentKeepAlive = SilentAudioKeepAlive()
    private var musicPlayback: CarPlayMusicControl.Playback?
    private var settings = InstrumentSettings.empty
    private var identity: AccessoryAuthenticating?
    private var identityError: String?
    private var carPlayStageMessage = ""
    private var headUnitStatusMessage = ""
    private var running = false, displayedVideo = false
    private var carPlayControlConnected = false
    private var instrumentState = EasyConnSender.ConnectionState.disconnected
    private var lastVideoTime = TimeInterval(0)
    private var videoCount: UInt64 = 0
    /// 控制连接建立后首帧等待与停滞检测：区分“控制通道连上但无画面”的重置场景。
    private var controlConnectedAt = TimeInterval(0)
    private var firstFrameReported = false
    /// 首帧等待与画面停滞使用独立计数，避免互相消耗配额；两者都有硬上限，
    /// 防止「控制已连但 iOS 不推流」时每 15 秒无限请求关键帧造成持续唤醒与耗电。
    private var keyframeRequestAttempts = 0
    private var stallRecoveryAttempts = 0
    private var healthTimer: DispatchSourceTimer?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var inlineConstraints: [NSLayoutConstraint] = []
    private let placeholderQueue = DispatchQueue(label: "TDSCarKit.placeholder", qos: .userInitiated)
    private var placeholderFrame: CMSampleBuffer?
    private var placeholderSize: (width: Int, height: Int)?
    private var instrumentRequest = UUID()
    private var wifiWaiter: InstrumentWiFiWaiter?
    private var waitingForWiFi = false
    private var instrumentDiscovery: InstrumentDiscovery?
    private var discoveredEndpoints: [InstrumentEndpoint] = []
    private var discoveringInstrument = false
    private var discoveryFinished = false
    private var tryingDiscoveredEndpoint = false
    private var fullscreen: CarPlayFullscreenViewController?
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .portrait }

    override func loadView() { view = dashboard }
    override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); navigationController?.setNavigationBarHidden(true, animated: false) }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !Self.handledAppLaunch else { return }
        Self.handledAppLaunch = true
        guard settings.autoConnectInstrument, instrumentState == .disconnected else { return }
        guard settings.canConnect else { log("启动自动连接已跳过：请先保存完整的仪表网络配置。"); return }
        log("应用首次打开，按设置自动连接仪表。")
        joinAndConnect(settings)
    }
    override func viewDidLoad() {
        super.viewDidLoad(); attachInlineVideo(); wireControls(); wireSessions(); backgroundExperiment.stop()
        do { settings = try InstrumentSettings.load() }
        catch { settings = InstrumentSettings.preferences(); log("无法读取已保存的 Wi-Fi 密码，请在设置中重新输入。") }
        loadIdentityIfNeeded()
        refreshButtons()
        RuntimeDiagnostics.shared.record("应用启动 pid=\(ProcessInfo.processInfo.processIdentifier)，构建=\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "未知")")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 15, repeating: 15); timer.setEventHandler { [weak self] in self?.recordHealth() }
        healthTimer = timer; timer.resume()
        NotificationCenter.default.addObserver(self, selector: #selector(prepareForBackground), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enteredBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioRouteChanged(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        log("控制台就绪：本机 CarPlay 和仪表 H.264 视频。")
        log("完整日志：文件 App → 我的 iPhone → ford carplay → Logs → \(DiagnosticFileLog.shared.fileURL.lastPathComponent)")
    }
    deinit {
        // DispatchSourceTimer 必须显式 cancel，否则 source 持有导致定时器无法释放。
        healthTimer?.cancel()
        healthTimer = nil
    }
    /// 支持本地 Identity 目录与 xcertplay Remote MFI 服务两种认证方式。
    private func loadIdentityIfNeeded(force: Bool = false) {
        if force { identity = nil; identityError = nil }
        if settings.authMode == .remoteMFi {
            if let existing = identity as? RemoteMFiIdentity,
               let normalized = try? RemoteMFiIdentity.validatedServerURL(settings.remoteMFiURL),
               existing.baseAddress == normalized, !force {
                return
            }
            identity = nil
            do {
                let remote = try RemoteMFiIdentity(serverAddress: settings.remoteMFiURL, token: settings.remoteMFiToken)
                identity = remote
                identityError = nil
                log("认证来源：远程 MFi 服务（\(remote.baseAddress)\(settings.remoteMFiToken.isEmpty ? "" : "，已配置 Bearer Token")）。")
            } catch {
                identityError = error.localizedDescription
                log("远程 MFi 配置错误：\(error.localizedDescription)")
            }
            return
        }
        if identity is RemoteMFiIdentity { identity = nil }
        guard identity == nil else { return }
        do {
            let (folder, source) = try AccessoryIdentityStore.resolve()
            identity = try AccessoryIdentityStore.load(from: folder)
            identityError = nil
            log("证书来源：\(source.rawValue)（\(folder.lastPathComponent)）；证书与私钥匹配，ECDSA 认证签名自检通过。")
            RuntimeDiagnostics.shared.record("MFi 身份载入成功 source=\(source.rawValue)")
        } catch {
            identityError = error.localizedDescription
            log("认证错误：\(error.localizedDescription)")
            RuntimeDiagnostics.shared.record("MFi 身份载入失败：\(error.localizedDescription)")
        }
    }
    private func wireControls() {
        dashboard.start.addTarget(self, action: #selector(toggleCarPlay), for: .touchUpInside)
        dashboard.instrument.addTarget(self, action: #selector(toggleInstrument), for: .touchUpInside)
        dashboard.scan.addTarget(self, action: #selector(scanInstrument), for: .touchUpInside)
        dashboard.settings.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        dashboard.more.addTarget(self, action: #selector(moreApplications), for: .touchUpInside)
        dashboard.expand.addTarget(self, action: #selector(showFullscreen), for: .touchUpInside)
        dashboard.pictureInPicture.addTarget(self, action: #selector(togglePictureInPicture), for: .touchUpInside)
        let tap = UITapGestureRecognizer(target: self, action: #selector(showFullscreen))
        tap.cancelsTouchesInView = true; tap.delaysTouchesBegan = true; video.addGestureRecognizer(tap)
    }
    private func wireSessions() {
        receiver.onLog = { [weak self] in self?.log($0) }
        receiver.onFailure = { [weak self] in self?.sessionFailed($0) }
        receiver.onControlConnected = { [weak self] in
            guard let self, self.running else { return }
            self.carPlayControlConnected = true
            self.controlConnectedAt = ProcessInfo.processInfo.systemUptime
            self.firstFrameReported = false
            self.keyframeRequestAttempts = 0
            self.stallRecoveryAttempts = 0
            self.sameDevice.didConnectControl()
            RuntimeDiagnostics.shared.noteControlConnected()
            RuntimeDiagnostics.shared.record("CarPlay 控制连接已建立 uptime=\(self.controlConnectedAt)")
        }
        backgroundExperiment.onLog = { RuntimeDiagnostics.shared.record("[后台实验] " + $0) }
        silentKeepAlive.onLog = { RuntimeDiagnostics.shared.record("[静音保活] " + $0) }
        sameDevice.onPlayback = { [weak self] state in
            guard let self else { return }
            self.musicPlayback = state
            self.refreshButtons()
        }
        receiver.onVehicleUIRequested = { [weak self] in self?.leaveFullscreen() }
        receiver.onVideo = { [weak self] bytes in
            guard let self, self.running else { return }
            do {
                guard try self.video.enqueue(accessUnit: bytes) else { return }
                let needsButtonRefresh = !self.displayedVideo
                if !self.firstFrameReported {
                    self.firstFrameReported = true
                    let elapsed = self.controlConnectedAt > 0 ? ProcessInfo.processInfo.systemUptime - self.controlConnectedAt : -1
                    RuntimeDiagnostics.shared.noteFirstFrame(delay: elapsed)
                    RuntimeDiagnostics.shared.record(String(format: "CarPlay 首帧到达，控制连接后耗时=%.2fs 访问单元=%d字节", elapsed, bytes.count))
                    self.log(String(format: "CarPlay 画面已出现（控制连接后 %.1f 秒）", elapsed))
                }
                self.displayedVideo = true; self.video.isHidden = false; self.dashboard.placeholder.isHidden = true
                self.pictureInPicture.videoArrived()
                if needsButtonRefresh { self.refreshButtons() }
            } catch { self.log("视频显示失败：\(error.localizedDescription)") }
        }
        video.onLog = { [weak self] in self?.log($0) }
        video.onNeedsKeyframe = { [weak self] in self?.receiver.requestKeyframe() }
        video.onSampleBuffer = { [weak self] sample, keyframe in
            guard let self, self.running else { return }
            self.lastVideoTime = ProcessInfo.processInfo.systemUptime; self.videoCount &+= 1
            self.easyConn.enqueue(sample, keyframe: keyframe)
        }
        video.onTouch = { [weak self] point, down in self?.receiver.touch(x: UInt16(clamping: Int(point.x)), y: UInt16(clamping: Int(point.y)), down: down) }
        sameDevice.onLog = { [weak self] in self?.log($0) }
        sameDevice.onStage = { [weak self] stage in
            guard let self else { return }
            self.carPlayStageMessage = self.localizedCarPlayStage(stage)
            self.refreshButtons()
        }
        sameDevice.onFinished = { [weak self] in self?.sessionFailed($0) }
        pictureInPicture.onLog = { [weak self] in self?.log($0) }
        pictureInPicture.onStarted = { [weak self] in self?.endBackgroundTask() }
        pictureInPicture.onStateChanged = { [weak self] in self?.refreshButtons() }
        pictureInPicture.onRestore = { [weak self] in self?.leaveFullscreen() }
        pictureInPicture.onPlaybackChanged = { [weak self] playing in if playing { self?.video.resumeRendering() } else { self?.video.suspendRendering() } }
        pictureInPicture.attach(to: video.sampleBufferLayer)
        easyConn.onNeedsKeyframe = { [weak self] in self?.receiver.requestKeyframe() }
        easyConn.onStatus = { [weak self] summary, _ in
            guard let self else { return }
            self.headUnitStatusMessage = summary
            self.refreshButtons()
        }
        easyConn.onTouch = { [weak self] x, y, down in
            guard let self, self.running, self.settings.forwardHeadUnitTouch else { return }
            self.receiver.touch(x: x, y: y, down: down)
        }
        easyConn.onNegotiatedCapture = { [weak self] capture in
            guard let self else { return }
            let width = max(16, min(4096, capture.width & ~1))
            let height = max(16, min(4096, capture.height & ~1))
            if self.settings.negotiatedWidth != width || self.settings.negotiatedHeight != height {
                self.settings.negotiatedWidth = width
                self.settings.negotiatedHeight = height
                InstrumentSettings.saveNegotiatedDimensions(width: width, height: height)
                self.log("已记录车机协商分辨率：\(width)×\(height)（自动匹配模式下将用于 CarPlay 渲染）。")
            }
        }
        weatherService.onLog = { [weak self] in self?.log($0) }
        easyConn.onWeatherRequest = { [weak self] completion in
            guard let self else { completion(.failure(EasyConnWire.Failure.invalid("天气服务已释放"))); return }
            self.weatherService.fetch(cacheDuration: TimeInterval(self.settings.weatherCacheMinutes * 60), completion: completion)
        }
        easyConn.onConnectionState = { [weak self] state in
            guard let self, !self.waitingForWiFi else { return }
            if state == .disconnected && self.discoveringInstrument {
                self.tryingDiscoveredEndpoint = false
                self.tryNextDiscoveredEndpoint(); return
            }
            if state == .connected { self.stopInstrumentDiscovery() }
            let wasConnected = self.instrumentState == .connected
            self.instrumentState = state; self.refreshButtons()
            if state == .disconnected { self.stopCarPlayAfterInstrumentDisconnect(wasConnected: wasConnected) }
            if state == .connected, !wasConnected, self.settings.autoStartCarPlay, !self.running {
                self.log("仪表连接成功，按设置自动开启 CarPlay。")
                self.startCarPlay()
            }
        }
    }
    private func localizedCarPlayStage(_ stage: String) -> String {
        if stage.contains("endpoint created") { return "已创建本机虚拟配件，正在建立 iAP2 链路…" }
        if stage.contains("iAP2 link connected") { return "本机 iAP2 链路已连通，正在等待系统认证…" }
        if stage.contains("accepted accessory authentication") { return "本机配件认证已通过，正在识别设备信息…" }
        if stage.contains("accepted accessory identification") { return "设备识别已完成，等待系统下发 CarPlay 会话…" }
        if stage.contains("CarPlay session requested") { return "已请求本机 CarPlay，正在等待 RTSP 控制连接…" }
        if stage.contains("CarPlay control connected") { return "CarPlay 控制通道已连接，正在协商并等待画面…" }
        return stage
    }
    private func refreshButtons() {
        dashboard.start.configuration?.title = running ? "停止CarPlay" : "开启CarPlay"
        let normalColor = UIColor(red: 0.13, green: 0.20, blue: 0.24, alpha: 1)
        dashboard.start.configuration?.baseForegroundColor = running ? .systemRed : (identity != nil ? normalColor : .secondaryLabel)
        dashboard.start.isEnabled = true
        dashboard.instrument.configuration?.title = instrumentState == .connected ? "断开车机"
            : instrumentState == .connecting ? (waitingForWiFi ? "等待 Wi-Fi · 取消" : discoveringInstrument && !tryingDiscoveredEndpoint ? "发现车机 · 取消" : "连接中 · 取消") : "连接车机"
        dashboard.instrument.configuration?.baseForegroundColor = instrumentState == .connected ? .systemRed
            : instrumentState == .connecting ? .systemBlue : normalColor
        dashboard.scan.isEnabled = instrumentState == .disconnected
        let pipOpen = pictureInPicture.isActive || pictureInPicture.isStarting
        dashboard.expand.isHidden = !(running && displayedVideo)
        dashboard.pictureInPicture.isHidden = true
        dashboard.pictureInPicture.setImage(UIImage(systemName: pipOpen ? "pip.exit" : "pip.enter"), for: .normal)
        dashboard.pictureInPicture.accessibilityLabel = pipOpen ? "关闭画中画" : "开启画中画"

        let size = settings.resolvedDimensions
        let sizeText = "\(size.width)×\(size.height)"
        let headUnitText: String
        let headUnitColor: UIColor
        switch instrumentState {
        case .connected:
            let negotiated = settings.negotiatedWidth > 0 && settings.negotiatedHeight > 0
                ? "\(settings.negotiatedWidth)×\(settings.negotiatedHeight)" : sizeText
            headUnitText = "已连接 · \(negotiated)"
            headUnitColor = .systemGreen
        case .connecting:
            headUnitText = waitingForWiFi ? "等待 Wi-Fi 网络就绪…"
                : discoveringInstrument && !tryingDiscoveredEndpoint ? "正在发现车机亿连服务…"
                : "正在协商车机投屏通道…"
            headUnitColor = .systemBlue
        case .disconnected:
            headUnitText = headUnitStatusMessage == "连接异常" ? "连接异常（可查看 Logs）" : "未连接"
            headUnitColor = headUnitStatusMessage == "连接异常" ? .systemOrange : .systemGray3
        }

        let carPlayText: String
        let carPlayColor: UIColor
        let previewBadgeText: String?
        if running {
            if displayedVideo {
                carPlayText = "画面输出中 · \(sizeText)"
                carPlayColor = .systemGreen
                previewBadgeText = "本机 CarPlay · \(sizeText) · 点画面全屏"
            } else if carPlayControlConnected {
                carPlayText = "控制已连 · 等待视频流"
                carPlayColor = .systemBlue
                previewBadgeText = "正在等待 CarPlay 画面…"
                dashboard.placeholder.update(title: "正在等待 CarPlay 画面",
                    subtitle: carPlayStageMessage.isEmpty ? "CarPlay 控制通道已建立，等待系统输出视频流…" : carPlayStageMessage, active: true)
            } else {
                carPlayText = "正在建立本机连接…"
                carPlayColor = .systemBlue
                previewBadgeText = "本机 CarPlay 启动中…"
                dashboard.placeholder.update(title: "正在建立本机 CarPlay 连接",
                    subtitle: carPlayStageMessage.isEmpty ? "正在启动本机 RTSP 监听与 iAP2 握手…" : carPlayStageMessage, active: true)
            }
        } else if identity == nil {
            carPlayText = settings.authMode == .remoteMFi ? "未就绪 · 未配置远程 MFi" : "未就绪 · 缺少认证配置"
            carPlayColor = .systemOrange
            previewBadgeText = nil
            dashboard.placeholder.update(title: settings.authMode == .remoteMFi ? "尚未配置远程 MFi 服务" : "尚未配置 CarPlay 认证",
                subtitle: settings.authMode == .remoteMFi
                    ? "在「设置 → CarPlay 认证（MFi）」填入 xcertplay 远程 MFi 服务地址后可开启 CarPlay；现在可先点「连接车机」测试亿连通道。"
                    : "可在「设置 → CarPlay 认证（MFi）」切换远程 MFi 服务，或将三件套放入文件 App → ford carplay → Identity；现在也可先点「连接车机」测试亿连通道。",
                active: false)
        } else {
            let authTag = settings.authMode == .remoteMFi ? "远程 MFi · " : ""
            carPlayText = "就绪 · \(authTag)\(sizeText)"
            carPlayColor = .systemTeal
            previewBadgeText = nil
            dashboard.placeholder.update(title: "本机 CarPlay 画面",
                subtitle: "点击「开启CarPlay」在本机显示画面并同步投屏到车机。", active: false)
        }

        let hint: String
        if running && displayedVideo {
            hint = instrumentState == .connected
                ? "本机 CarPlay 画面已同步推送至车机（\(sizeText)），点击上方画面可横屏全屏操作。"
                : "本机 CarPlay 画面已就绪（\(sizeText)），点击「连接车机」即可推送到车机大屏。"
        } else if running {
            hint = carPlayStageMessage.isEmpty ? "正在建立本机 CarPlay 会话，请保持手机已连接 Wi-Fi…" : carPlayStageMessage
        } else if !carPlayStageMessage.isEmpty {
            hint = carPlayStageMessage
        } else if let identityError {
            hint = identityError
        } else if instrumentState == .connected {
            hint = "车机已连接，当前显示占位画面；点击「开启CarPlay」即可切换为实时 CarPlay 画面。"
        } else {
            hint = "请按下方引导步骤连接车机无线 Wi-Fi，再点击「连接车机」或「开启CarPlay」。"
        }

        dashboard.updateStatus(headUnitText: headUnitText, headUnitColor: headUnitColor,
            carPlayText: carPlayText, carPlayColor: carPlayColor, hint: hint, previewBadgeText: previewBadgeText)
        dashboard.updateGuide(.init(
            identityReady: identity != nil,
            usingRemoteAuth: settings.authMode == .remoteMFi,
            networkConfigured: settings.canConnect,
            headUnitConnected: instrumentState == .connected,
            carPlayRunning: running,
            videoDisplayed: displayedVideo
        ))

        backgroundExperiment.update(phase: running ? (displayedVideo ? "正在投屏" : "正在连接 CarPlay") : "CarPlay 已停止",
            instrument: instrumentState == .connected ? "车机已连接" : instrumentState == .connecting ? "车机连接中" : "车机未连接",
            music: musicPlayback?.title ?? "播放状态未知")
    }
    var automationCarPlayState: DashCastCarPlayState {
        guard running else { return .stopped }
        return carPlayControlConnected ? .running : .starting
    }
    var automationProjectionState: DashCastProjectionState {
        switch instrumentState {
        case .disconnected: return .disconnected
        case .connecting: return .connecting
        case .connected: return .connected
        }
    }
    /// 显式快捷指令替代本次进程的启动自动连接，避免停止后被首次展示首页重新连上。
    func prepareForAutomation() {
        Self.handledAppLaunch = true
        loadViewIfNeeded()
    }
    func automationStartCarPlay() throws {
        try requestCarPlayStart()
    }
    func automationStopCarPlay() {
        carPlayStageMessage = ""
        stopCarPlay(reason: "快捷指令停止 CarPlay")
    }
    func automationConnectInstrument() throws {
        guard instrumentState == .disconnected else { return }
        guard settings.canConnect else { throw ConfigurationError("请先保存完整的仪表 Wi-Fi 配置及 IP，或启用仪表发现。") }
        joinAndConnect(settings)
    }
    func automationDisconnectInstrument() {
        cancelInstrumentConnection()
    }
    @objc private func toggleCarPlay() {
        if running {
            carPlayStageMessage = ""
            stopCarPlay(reason: "用户停止 CarPlay")
        } else { startCarPlay() }
    }
    private func startCarPlay() {
        loadIdentityIfNeeded()
        guard identity != nil else {
            refreshButtons()
            let fallback = settings.authMode == .remoteMFi
                ? "请先在「设置 → CarPlay 认证（MFi）」填写远程 MFi 服务地址并测试连接。"
                : "可在「设置 → CarPlay 认证（MFi）」切换为远程 MFi 服务（xcertplay），或将 certificate.p7b、leaf.cer、private.x963 放入「文件 App → 我的 iPhone → ford carplay → Identity」后重试。"
            showMessage((identityError ?? "未配置 CarPlay 认证。") + "\n\n" + fallback)
            return
        }
        do { try requestCarPlayStart() }
        catch {
            carPlayStageMessage = "CarPlay 启动失败：\(error.localizedDescription)"
            log(carPlayStageMessage)
            refreshButtons()
            if settings.ssid.isEmpty || !settings.passwordIsKnown { openSettings() }
            else { showMessage(error.localizedDescription) }
        }
    }
    /// 共用启动入口；快捷指令失败时抛出错误，不在后台弹出设置页面。
    private func requestCarPlayStart() throws {
        guard !running else { return }
        loadIdentityIfNeeded()
        guard let identity else {
            throw ConfigurationError(settings.authMode == .remoteMFi
                ? "远程 MFi 服务未配置或地址无效，请在设置中检查。"
                : "认证配置缺失或校验失败，请在设置中配置远程 MFi 服务或检查 Identity 目录。")
        }
        let value = settings
        guard !value.ssid.isEmpty, value.passwordIsKnown else { throw ConfigurationError("请先在设置中保存 Wi-Fi 名称和密码。") }
        // 关键修复：优先选与车机同网段的本机地址，不再优先个人热点 bridge 地址。
        let address = try ReceiverConfiguration.resolveCarPlayAddress(preferringSameSubnetAs: value.host)
        let network = try value.sharedWiFiConfiguration()
        var config = ReceiverConfiguration(address: address, ssid: network.ssid, password: network.password, wifiChannel: network.channel,
            audioEnabled: false, deviceID: ReceiverConfiguration.persistentDeviceID())
        config.port = value.carPlayPort
        config.host = value.host
        config.rightHandDrive = value.rightHandDrive
        config.squareCarPlay = value.squareCarPlay
        let targetSize = value.resolvedDimensions
        config.width = targetSize.width
        config.height = targetSize.height
        config.maximumFPS = value.frameRate.fps ?? InstrumentVideoProfile.maximumFPS
        try config.validate()
        RuntimeDiagnostics.shared.noteSessionStart()
        let cooldown = RuntimeDiagnostics.shared.remainingCooldown()
        if cooldown > 0 {
            // 只记录提示：iOS 侧会话冷却期间用户仍可主动重试，不阻断操作。
            RuntimeDiagnostics.shared.record("距上次会话失败冷却窗口还剩 \(String(format: "%.0fs", cooldown))，按用户要求继续启动")
        }
        logAudioRoute("CarPlay 启动")
        log("CarPlay 与仪表共用设置中的网络配置，信道=\(network.channel)；手机需连接该 Wi-Fi，不自动读取或覆盖当前 SSID。")
        log("CarPlay 配置的控制端口：\(config.port)；实际监听端口以监听就绪日志为准。")
        log("请求 CarPlay 分辨率：\(value.resolutionSummary)（\(targetSize.width)×\(targetSize.height)）；实际视频尺寸以收到的码流为准。")
        log("帧率档位：\(value.frameRateSummary)。")
        running = true; carPlayControlConnected = false; musicPlayback = nil
        carPlayStageMessage = "正在启动本机 CarPlay 监听（端口 \(config.port)）…"
        easyConn.resetVideo()
        log("声音输出：iPhone；未声明虚拟 CarPlay 音频接收能力。")
        updateKeepAlive(previous: nil)
        displayedVideo = false; lastVideoTime = 0
        controlConnectedAt = 0; firstFrameReported = false; keyframeRequestAttempts = 0; stallRecoveryAttempts = 0
        video.resumeRendering(); pictureInPicture.configure(enabled: true)
        UIApplication.shared.isIdleTimerDisabled = true; refreshButtons()
        receiver.onListening = { [weak self] port in
            guard let self, self.running else { return }
            var live = config; live.port = port; self.sameDevice.start(configuration: live, identity: identity)
        }
        receiver.start(configuration: config, identity: identity)
    }
    private func stopCarPlay(reason: String) {
        RuntimeDiagnostics.shared.record("CarPlay 停止：\(reason)")
        endBackgroundTask(); pictureInPicture.stop()
        running = false; carPlayControlConnected = false; musicPlayback = nil
        controlConnectedAt = 0; firstFrameReported = false; keyframeRequestAttempts = 0; stallRecoveryAttempts = 0
        backgroundExperiment.stop()
        silentKeepAlive.stop()
        receiver.onListening = nil; sameDevice.stop(); receiver.stop(); easyConn.resetVideo()
        displayedVideo = false; video.reset(); video.isHidden = true; dashboard.placeholder.isHidden = false; dashboard.expand.isHidden = true
        leaveFullscreen(); UIApplication.shared.isIdleTimerDisabled = false
        showPlaceholderOnInstrument()
        refreshButtons(); log("CarPlay 已停止：\(reason)")
    }
    @objc private func toggleInstrument() {
        if instrumentState != .disconnected {
            cancelInstrumentConnection(); return
        }
        if settings.canConnect { joinAndConnect(settings) } else { presentForm(.connect) }
    }
    private func connectInstrument(_ value: InstrumentSettings, invitationPort: UInt16 = 10930) {
        do {
            let value = try value.validated(requireInstrument: true)
            instrumentState = .connecting; refreshButtons()
            let request = instrumentRequest
            let targetSize = value.resolvedDimensions
            if running { easyConn.start(host: value.host, invitationPort: invitationPort, sourceWidth: targetSize.width, sourceHeight: targetSize.height, maximumFPS: value.frameRate.fps ?? 0); return }
            preparePlaceholder { [weak self] result in
                guard let self, self.instrumentRequest == request else { return }
                switch result {
                case .success(let frame):
                    if !self.running { self.easyConn.enqueuePlaceholder(frame) }
                    self.easyConn.start(host: value.host, invitationPort: invitationPort, sourceWidth: targetSize.width, sourceHeight: targetSize.height, maximumFPS: value.frameRate.fps ?? 0)
                case .failure(let error):
                    self.log("未开启占位画面准备失败：\(error.localizedDescription)")
                    self.instrumentAttemptFailed()
                }
            }
        } catch { log("仪表连接失败：\(error.localizedDescription)"); instrumentAttemptFailed() }
    }
    @objc private func openSettings() { presentForm(.settings) }
    /// 缓存单张压缩关键帧；绘图在主线程完成，H.264 编码不阻塞界面。
    private func preparePlaceholder(completion: @escaping (Result<CMSampleBuffer, Error>) -> Void) {
        let size = settings.resolvedDimensions
        if let cached = placeholderSize, cached.width == size.width, cached.height == size.height, let placeholderFrame {
            completion(.success(placeholderFrame)); return
        }
        guard let image = CarPlayPlaceholderView.image(width: size.width, height: size.height) else {
            completion(.failure(ConfigurationError("无法绘制占位画面"))); return
        }
        placeholderQueue.async { [weak self] in
            let result = Result { try PlaceholderVideoFrame.encode(image) }
            DispatchQueue.main.async {
                guard let self else { return }
                if case .success(let frame) = result { self.placeholderFrame = frame; self.placeholderSize = size }
                completion(result)
            }
        }
    }
    /// 停止 CarPlay 后替换仪表旧画面；仅发送一张，后续拉取保持空包与心跳。
    private func showPlaceholderOnInstrument() {
        guard instrumentState != .disconnected else { return }
        let request = instrumentRequest
        preparePlaceholder { [weak self] result in
            guard let self, !self.running, self.instrumentRequest == request, self.instrumentState != .disconnected else { return }
            switch result {
            case .success(let frame):
                self.easyConn.enqueuePlaceholder(frame)
                self.log("已准备未开启 CarPlay 的仪表占位关键帧，等待仪表拉取。")
            case .failure(let error): self.log("占位画面编码失败：\(error.localizedDescription)")
            }
        }
    }
    private func presentForm(_ purpose: InstrumentSettingsViewController.Purpose) {
        let form = InstrumentSettingsViewController(settings: settings, purpose: purpose)
        form.onSaved = { [weak self] in self?.applySettings($0) }
        form.onConnect = { [weak self] in self?.joinAndConnect($0) }
        present(CarPlayNavigationController(rootViewController: form), animated: true)
    }
    private func applySettings(_ value: InstrumentSettings) {
        let previous = settings; settings = value
        if (waitingForWiFi || discoveringInstrument) && (previous.host != value.host || previous.ssid != value.ssid || previous.password != value.password || previous.discoverInstrument != value.discoverInstrument) {
            cancelInstrumentConnection()
        }
        let authChanged = previous.authMode != value.authMode || previous.remoteMFiURL != value.remoteMFiURL || previous.remoteMFiToken != value.remoteMFiToken
        if authChanged {
            loadIdentityIfNeeded(force: true)
            refreshButtons()
        }
        updateKeepAlive(previous: previous)
        if running && (authChanged || previous.carPlayPort != value.carPlayPort || previous.resolution != value.resolution || previous.frameRate != value.frameRate || previous.rightHandDrive != value.rightHandDrive || previous.ssid != value.ssid || previous.password != value.password || previous.wifiChannel != value.wifiChannel || previous.squareCarPlay != value.squareCarPlay) {
            log("设置已保存，重新开启 CarPlay 后生效")
        }
    }
    /// 保存设置后即时切换已开启会话的保活方案；关闭状态不会创建活动或蓝牙管理器。
    private func updateKeepAlive(previous: InstrumentSettings?) {
        guard running else { return }
        if settings.liveActivityKeepAlive {
            if previous?.liveActivityKeepAlive != true { backgroundExperiment.start() }
        } else if previous == nil || previous?.liveActivityKeepAlive == true { backgroundExperiment.stop() }
        if settings.silentAudioKeepAlive {
            if previous?.silentAudioKeepAlive != true { silentKeepAlive.start() }
        } else if previous == nil || previous?.silentAudioKeepAlive == true { silentKeepAlive.stop() }
        RuntimeDiagnostics.shared.record("后台配置：允许连接=\(settings.allowsBackgroundConnection) 实时活动BLE=\(settings.liveActivityKeepAlive) 静音音频=\(settings.silentAudioKeepAlive)")
        refreshButtons()
    }
    @objc private func scanInstrument() {
        guard instrumentState == .disconnected else { return }
        let scanner = EasyConnQRScanner()
        scanner.onResult = { [weak self] payload in
            guard let self else { return }
            do {
                let invitation = try EasyConnInvitation(payload: payload)
                let value = try self.settings.applying(invitation).save(requireInstrument: true)
                self.log(invitation.wifiChannel == nil ? "扫码已覆盖共用网络的 Wi-Fi 名称和密码；二维码未含信道，保留当前信道 \(value.wifiChannel)。" : "扫码已覆盖共用网络的 Wi-Fi 名称、密码和信道；未记录密码。")
                self.applySettings(value); self.joinAndConnect(value)
            } catch {
                let shape: String
                if let components = URLComponents(string: payload) {
                    let keys = (components.queryItems ?? []).map { $0.name }.sorted().joined(separator: ",")
                    shape = "（scheme=\(components.scheme ?? "无") host=\(components.host ?? "无") path=\(components.path) keys=\(keys)）"
                } else {
                    shape = "（非 URL 格式，长度=\(payload.utf8.count)）"
                }
                self.log("扫码配置失败：\(error.localizedDescription)\(shape)")
            }
        }
        present(CarPlayNavigationController(rootViewController: scanner), animated: true)
    }
    private func joinAndConnect(_ value: InstrumentSettings) {
        guard instrumentState == .disconnected else { return }
        let request = UUID(); instrumentRequest = request
        wifiWaiter?.cancel(); wifiWaiter = nil
        stopInstrumentDiscovery()
        waitingForWiFi = true; instrumentState = .connecting; refreshButtons()
        easyConn.stop()
        let waitForNetwork = { [weak self] in
            guard let self, self.instrumentRequest == request else { return }
            let waiter = InstrumentWiFiWaiter(host: value.host)
            self.wifiWaiter = waiter
            self.log("等待 Wi-Fi / IPv4 网络就绪，最多 30 秒；可点击连接按钮取消。")
            waiter.start { [weak self] ready in
                guard let self, self.instrumentRequest == request else { return }
                self.wifiWaiter = nil; self.waitingForWiFi = false
                if ready {
                    if value.host.isEmpty && value.discoverInstrument {
                        self.beginInstrumentDiscovery(value, request: request)
                    } else {
                        self.log("Wi-Fi / IPv4 网络已就绪，使用配置中的仪表 IP 发起标准邀请与握手。")
                        self.connectInstrument(value)
                    }
                } else {
                    self.instrumentState = .disconnected; self.refreshButtons()
                    self.log("等待 Wi-Fi 网络就绪超时；未发送仪表连接邀请，请确认网络后重试。")
                }
            }
        }
        if running { waitForNetwork(); return }
        InstrumentWiFiAccess.request(value) { [weak self] requested in
            guard let self, self.instrumentRequest == request else { return }
            if !requested { self.log("系统未接受自动配置 Wi-Fi 请求；继续等待实际网络就绪，不据此判断手机未连接。") }
            waitForNetwork()
        }
    }
    /// 同时取消网络等待与后续编码/连接回调，避免取消后被旧请求再次连上。
    private func cancelInstrumentConnection() {
        let wasConnected = instrumentState == .connected
        instrumentRequest = UUID(); wifiWaiter?.cancel(); wifiWaiter = nil
        stopInstrumentDiscovery()
        waitingForWiFi = false; instrumentState = .disconnected
        refreshButtons(); easyConn.stop(); log("仪表连接或网络等待已取消。")
        stopCarPlayAfterInstrumentDisconnect(wasConnected: wasConnected)
    }
    /// 仅处理已连接仪表的断开；首次连接失败、取消等待和重复回调不停止独立运行的 CarPlay。
    private func stopCarPlayAfterInstrumentDisconnect(wasConnected: Bool) {
        guard wasConnected, settings.autoStopCarPlayOnDisconnect, running else { return }
        stopCarPlay(reason: "仪表已断开，按设置自动停止 CarPlay")
    }
    private func beginInstrumentDiscovery(_ value: InstrumentSettings, request: UUID) {
        discoveringInstrument = true; discoveryFinished = false; tryingDiscoveredEndpoint = false
        discoveredEndpoints = []
        let discovery = InstrumentDiscovery(); instrumentDiscovery = discovery
        discovery.onLog = { [weak self] in self?.log($0) }
        refreshButtons(); log("二维码未携带 IP，开始发现 _EasyConn._tcp 服务与系统 Wi-Fi 网关候选。")
        discovery.start(name: value.instrumentName, found: { [weak self] endpoint in
            guard let self, self.instrumentRequest == request, self.discoveringInstrument else { return }
            self.discoveredEndpoints.append(endpoint); self.tryNextDiscoveredEndpoint()
        }, finished: { [weak self] in
            guard let self, self.instrumentRequest == request, self.discoveringInstrument else { return }
            self.discoveryFinished = true; self.tryNextDiscoveredEndpoint()
        })
    }
    private func tryNextDiscoveredEndpoint() {
        guard discoveringInstrument, !tryingDiscoveredEndpoint else { return }
        if !discoveredEndpoints.isEmpty {
            let endpoint = discoveredEndpoints.removeFirst()
            tryingDiscoveredEndpoint = true
            var value = settings; value.host = endpoint.host
            log("尝试 \(endpoint.source)：\(endpoint.host):\(endpoint.port)；未通过握手前不保存为仪表地址。")
            connectInstrument(value, invitationPort: endpoint.port)
        } else if discoveryFinished {
            stopInstrumentDiscovery(); instrumentState = .disconnected; refreshButtons()
            log("仪表发现结束：候选地址均未连接成功，请确认手机已接入仪表 Wi-Fi、本地网络权限已允许，或手动填写仪表 IP。")
        } else {
            instrumentState = .connecting; refreshButtons()
        }
    }
    private func instrumentAttemptFailed() {
        if discoveringInstrument {
            tryingDiscoveredEndpoint = false; tryNextDiscoveredEndpoint()
        } else { instrumentState = .disconnected; refreshButtons() }
    }
    private func stopInstrumentDiscovery() {
        instrumentDiscovery?.cancel(); instrumentDiscovery = nil
        discoveredEndpoints = []; discoveringInstrument = false; discoveryFinished = false; tryingDiscoveredEndpoint = false
    }
    @objc private func moreApplications() {
        let logName = DiagnosticFileLog.shared.fileURL.lastPathComponent
        let message = """
        ① 连接车机（无线亿连）
          1) 车机以分屏/半屏打开「无线亿连」
          2) iPhone 连上车机 Wi-Fi，并允许「本地网络」
          3) 扫码，或在「设置」填 Wi-Fi 名称和密码（IP 可留空自动发现）
          4) 点「连接车机」，成功时车机显示占位图

        ② 开启 CarPlay（已内置 MFi 证书，通常无需设置）
          · 内置证书自动加载；如需换证，把 certificate.p7b、leaf.cer、
            private.x963 放入「文件 App → 我的 iPhone → ford carplay → Identity」覆盖
          · 远程 MFi（xcertplay API，支持 MFI v2/v3 与 BAA）：在
            「设置 → CarPlay 认证（MFi）」切到「远程 MFi 服务」，填服务地址和
            可选 Bearer Token，点「测试远程认证连接」通过后开启

        ③ 画质与声音（蒙迪欧 27 英寸屏）
          · 分辨率默认「自动匹配车机」；若车机全屏展开，可在
            「设置 → CarPlay 分辨率」选「2016 × 756（蒙迪欧半屏）」
          · 帧率在「设置 → CarPlay 帧率」选上限，默认跟随车机
          · 声音请保持手机蓝牙连接车机

        ④ 连接失败怎么办
          · 日志有「会话请求 #1」但无「收到控制连接」= iOS 会话停滞（非密码错）：
            彻底关闭 App → 锁屏 1–2 分钟 → 开关 Wi-Fi → 重开
          · 出现「回连地址选择首选接口」= 未找到同网段地址：
            检查手机是否已加入车机 Wi-Fi

        日志与诊断：「设置 → 日志与诊断」可导出摘要或完整日志；
        完整日志也在「文件 App → 我的 iPhone → ford carplay → Logs → \(logName)」
        """
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "去设置", style: .default) { [weak self] _ in
            DispatchQueue.main.async { self?.presentForm(.settings) }
        })
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
    private func log(_ message: String) {
        let line = "[应用] " + message
        DiagnosticFileLog.shared.append(line)
        // 关键链路事件（iAP2 握手 / 会话请求 / stage / finish）都走这里，
        // 必须同步进 RecentEvents，否则「设置 → 日志与诊断」导出的摘要会缺失握手全过程。
        RecentEvents.shared.append(line)
        NSLog("[TDSCarKit] %@", message)
    }
    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default)); present(alert, animated: true)
    }
    private func attachInlineVideo() {
        video.translatesAutoresizingMaskIntoConstraints = false; dashboard.preview.addSubview(video); video.isHidden = !displayedVideo
        inlineConstraints = [video.leadingAnchor.constraint(equalTo: dashboard.preview.leadingAnchor), video.trailingAnchor.constraint(equalTo: dashboard.preview.trailingAnchor),
            video.topAnchor.constraint(equalTo: dashboard.preview.topAnchor), video.bottomAnchor.constraint(equalTo: dashboard.preview.bottomAnchor)]
        NSLayoutConstraint.activate(inlineConstraints); dashboard.preview.bringSubviewToFront(dashboard.expand)
        dashboard.preview.bringSubviewToFront(dashboard.pictureInPicture)
    }
    @objc private func togglePictureInPicture() {
        guard running, displayedVideo else { return }
        if pictureInPicture.isActive || pictureInPicture.isStarting {
            pictureInPicture.returnToInline { [weak self] in self?.refreshButtons() }
        } else if !pictureInPicture.startManually() {
            log("当前无法开启画中画，请等待 CarPlay 画面正常显示后重试。")
        }
    }
    @objc private func showFullscreen() {
        guard displayedVideo, fullscreen == nil else { return }
        if pictureInPicture.isActive || pictureInPicture.isStarting {
            pictureInPicture.returnToInline { [weak self] in self?.showFullscreen() }
            return
        }
        NSLayoutConstraint.deactivate(inlineConstraints); video.removeFromSuperview()
        // 行内单击用于展开；全屏中移除展开手势，保留真实 CarPlay 触控。
        video.gestureRecognizers?.forEach { $0.isEnabled = false }
        let controller = CarPlayFullscreenViewController(surface: video)
        controller.onReturn = { [weak self] in
            guard let self else { return }; self.fullscreen = nil; self.attachInlineVideo(); self.refreshButtons()
            self.video.gestureRecognizers?.forEach { $0.isEnabled = true }
            self.setNeedsUpdateOfSupportedInterfaceOrientations()
            #if !targetEnvironment(macCatalyst)
            self.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { [weak self] _ in self?.log("系统暂未切回竖屏，请检查旋转设置。") }
            #endif
        }
        fullscreen = controller; present(controller, animated: true)
    }
    private func leaveFullscreen() { fullscreen?.returnToDashboard() }
    @objc private func prepareForBackground() {
        guard running && (settings.allowsBackgroundConnection || pictureInPicture.isActive || pictureInPicture.isStarting) else { return }
        silentKeepAlive.resumeIfNeeded(reason: "离开前台")
        RuntimeDiagnostics.shared.record("准备离开前台 app=\(UIApplication.shared.applicationState.rawValue)，允许后台连接=\(settings.allowsBackgroundConnection)")
        if pictureInPicture.isActive { endBackgroundTask(); return }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CarPlayTransition") { [weak self] in
            guard let self else { return }; self.endBackgroundTask()
            RuntimeDiagnostics.shared.record("有限后台任务到期，PiP=\(self.pictureInPicture.isActive)")
            if !self.pictureInPicture.isActive {
                self.log("有限后台时间已结束，画中画未接管；锁屏连接可能中断；断开后请手动开启 CarPlay。")
            }
        }
    }
    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask; backgroundTask = .invalid; UIApplication.shared.endBackgroundTask(task)
    }
    @objc private func enteredBackground() {
        recordHealth(); guard running else { return }
        if settings.allowsBackgroundConnection || pictureInPicture.isActive || pictureInPicture.isStarting {
            // 后台不自动开启 PiP；已经手动开启的会话继续使用真实视频。
            prepareForBackground(); log("进入后台，保留 CarPlay 与仪表连接；持续运行受 iOS 限制。")
        } else { stopCarPlay(reason: "未开启后台保持连接") }
    }
    @objc private func becameActive() {
        if !settings.passwordIsKnown, let restored = try? InstrumentSettings.load() { settings = restored }
        loadIdentityIfNeeded()
        endBackgroundTask(); pictureInPicture.resumeInForeground()
        if running { silentKeepAlive.resumeIfNeeded(reason: "返回前台") }
        if running {
            video.resumeRendering()
            receiver.requestKeyframe()
        }
        refreshButtons(); recordHealth()
    }
    /// 会话断开后保持停止状态，由用户手动重新开启。
    private func sessionFailed(_ reason: String) {
        (identity as? RemoteMFiIdentity)?.clearCache()
        let category: String
        if reason.contains("控制连接") || reason.contains("会话请求") {
            category = "iOS回连失败"
        } else if reason.contains("认证") || reason.contains("配件") {
            category = "iAP2认证失败"
        } else if reason.contains("车机回连") || reason.contains("探测") {
            category = "亿连通道失败"
        } else {
            category = "其他"
        }
        RuntimeDiagnostics.shared.noteSessionFailure(category: category)
        RuntimeDiagnostics.shared.record("会话失败分类=\(category) 原因=\(reason)")
        carPlayStageMessage = "CarPlay 会话已断开：\(reason)"
        stopCarPlay(reason: reason)
        log("会话已断开（\(category)），请手动点击开启 CarPlay；返回前台不会自动重启。")
    }
    private func recordHealth() {
        guard running else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let age = lastVideoTime == 0 ? -1 : now - lastVideoTime
        RuntimeDiagnostics.shared.record(String(format: "运行检查 app=%d PiP=%@ 挂起=%@ 收帧=%llu 视频年龄=%.1fs 热状态=%d 控制连接=%@ 首帧=%@",
            UIApplication.shared.applicationState.rawValue, String(pictureInPicture.isActive), String(pictureInPicture.isSuspended), videoCount, age,
            ProcessInfo.processInfo.thermalState.rawValue, String(carPlayControlConnected), String(firstFrameReported)) + " " + easyConn.healthSummary() + " " + PlaybackAudioSession.shared.diagnosticSummary() + " " + backgroundExperiment.diagnosticSummary + " " + silentKeepAlive.diagnosticSummary)

        guard UIApplication.shared.applicationState == .active else { return }
        // 控制通道已连上但迟迟没有首帧：主动请求关键帧，对应 MyCarplay 的会话再同步。
        // 硬上限 3 次且底层 CarPlayMediaSession 已有 2 秒节流，避免无画面时持续唤醒与耗电。
        if carPlayControlConnected && !firstFrameReported && controlConnectedAt > 0, now - controlConnectedAt > 6,
           keyframeRequestAttempts < 3 {
            keyframeRequestAttempts += 1
            RuntimeDiagnostics.shared.noteKeyframeRequest()
            RuntimeDiagnostics.shared.record("控制连接后无首帧，主动请求关键帧（第 \(keyframeRequestAttempts)/3 次），等待 iOS 推流")
            receiver.requestKeyframe()
        }
        // 曾有画面后停滞：重建解码器并重新同步，避免永久黑屏。独立计数，上限 3 次。
        if firstFrameReported && age > 0 && age > 20 && stallRecoveryAttempts < 3 {
            stallRecoveryAttempts += 1
            RuntimeDiagnostics.shared.noteStallRecovery(age: age)
            RuntimeDiagnostics.shared.record("视频停滞 \(String(format: "%.1fs", age))，重建解码器并请求关键帧（第 \(stallRecoveryAttempts)/3 次）")
            video.reset()
            video.resumeRendering()
            // 重置计时基准：关键帧回传需要时间，避免下一个 15s tick 把同一次停滞反复计数、
            // 导致解码器在 45 秒内被连续重建 3 次而耗尽本会话恢复额度。
            lastVideoTime = now
            receiver.requestKeyframe()
        }
    }
    @objc private func audioRouteChanged(_ note: Notification) {
        let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
        let previous = (note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)?.outputs.map { $0.portType.rawValue }.joined(separator: ",") ?? "未知"
        let observed = ProcessInfo.processInfo.systemUptime
        let current = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        DispatchQueue.main.async { [weak self] in self?.logAudioRoute("路由变化 源uptime=\(observed) reason=\(reason)，之前=\(previous) 回调输出=\(current)") }
    }
    @objc private func audioInterruption(_ note: Notification) {
        let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
        let suspended = (note.userInfo?[AVAudioSessionInterruptionWasSuspendedKey] as? NSNumber)?.boolValue ?? false
        let observed = ProcessInfo.processInfo.systemUptime
        let began = type == AVAudioSession.InterruptionType.began.rawValue
        var durationText = ""
        if began {
            // 对齐 MyCarplay：记录中断次数与起止时长，便于判断断流是否由系统抢占造成。
            // suspended=true 表示 App 自身被挂起（如锁屏/切后台），非系统抢占，不计入中断次数。
            if !suspended { RuntimeDiagnostics.shared.noteAudioInterruptionBegan() }
        } else if let duration = RuntimeDiagnostics.shared.noteAudioInterruptionEnded() {
            durationText = String(format: " 持续=%.1fs", duration)
            // 系统中断后不信任本地“已激活”缓存，后续恢复时重新申请音频会话。
            PlaybackAudioSession.shared.invalidate()
        }
        let phase = began ? "开始" : "结束"
        DispatchQueue.main.async { [weak self] in
            self?.logAudioRoute("系统音频中断\(phase) 源uptime=\(observed) type=\(type) suspended=\(suspended)\(durationText)")
        }
    }
    private func logAudioRoute(_ event: String) {
        let session = AVAudioSession.sharedInstance()
        RuntimeDiagnostics.shared.record("\(event) uptime=\(ProcessInfo.processInfo.systemUptime) 输出=\(session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")) category=\(session.category.rawValue) mode=\(session.mode.rawValue) \(PlaybackAudioSession.shared.diagnosticSummary())")
    }
}

/// 自动化和所有前台场景共享会话；查询不会创建控制器。
@MainActor
enum DashCastAutomationAccess {
    static let session = DashCastAutomation(makeController: { ReceiverViewController() })
}
