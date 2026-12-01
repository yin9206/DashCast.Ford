import UIKit
import AVFoundation

/// 与 iPhone 设置一致的系统分组表单；连接页和设置页写入同一份配置。
final class InstrumentSettingsViewController: UITableViewController, UITextFieldDelegate {
    enum Purpose { case settings, connect }
    private enum Section: Int, CaseIterable {
        case network, instrument, automatic, carPlay, authentication, background, weather, diagnostics, about
        var title: String {
            switch self {
            case .network: return "网络设置"
            case .instrument: return "仪表连接"
            case .automatic: return "自动连接"
            case .carPlay: return "CarPlay"
            case .authentication: return "CarPlay 认证（MFi）"
            case .background: return "后台保活"
            case .weather: return "天气"
            case .diagnostics: return "日志与诊断"
            case .about: return "关于"
            }
        }
    }
    private let purpose: Purpose
    private var draft: InstrumentSettings
    private let ssid = UITextField()
    private let password = UITextField()
    private let host = UITextField()
    private let channel = UITextField()
    private let carPlayPort = UITextField()
    private let remoteMFiURL = UITextField()
    private let remoteMFiToken = UITextField()
    private let background = UISwitch()
    private let liveActivity = UISwitch()
    private let silentAudio = UISwitch()
    private let autoConnect = UISwitch()
    private let autoStart = UISwitch()
    private let autoStop = UISwitch()
    private let squareCarPlay = UISwitch()
    private let headUnitTouch = UISwitch()
    private let drivingSide = UISegmentedControl(items: ["左舵", "右舵"])
    private var routeObserver: NSObjectProtocol?
    private var testingRemoteMFi = false
    var onSaved: ((InstrumentSettings) -> Void)?
    var onConnect: ((InstrumentSettings) -> Void)?

    init(settings: InstrumentSettings, purpose: Purpose) {
        draft = settings; self.purpose = purpose
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = purpose == .settings ? "设置" : "连接仪表"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: purpose == .settings ? "完成" : "连接", style: .done, target: self, action: #selector(save))
        ssid.text = draft.ssid; password.text = draft.password; host.text = draft.host; channel.text = String(draft.wifiChannel)
        ssid.placeholder = "输入 Wi-Fi 名称"; password.placeholder = "开放网络可留空"
        host.placeholder = draft.discoverInstrument ? "留空自动发现仪表" : "例如 192.168.137.1"
        for field in [ssid, password, host, channel] {
            field.font = .preferredFont(forTextStyle: .body); field.textAlignment = .right
            field.autocorrectionType = .no; field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing; field.delegate = self
            field.accessibilityLabel = field === ssid ? "Wi-Fi 名称" : field === password ? "Wi-Fi 密码" : field === host ? "仪表 IP 地址" : "Wi-Fi 信道"
        }
        password.isSecureTextEntry = true; host.keyboardType = .decimalPad; channel.keyboardType = .numberPad
        channel.placeholder = "36"
        carPlayPort.text = String(draft.carPlayPort); carPlayPort.placeholder = "7000"
        carPlayPort.keyboardType = .numberPad; carPlayPort.textAlignment = .right
        carPlayPort.font = .preferredFont(forTextStyle: .body)
        carPlayPort.accessibilityLabel = "CarPlay 控制端口"
        carPlayPort.frame = CGRect(x: 0, y: 0, width: 110, height: 32)
        remoteMFiURL.text = draft.remoteMFiURL; remoteMFiURL.placeholder = "http://192.168.1.10:8000"
        remoteMFiToken.text = draft.remoteMFiToken; remoteMFiToken.placeholder = "可选"
        for field in [remoteMFiURL, remoteMFiToken] {
            field.font = .preferredFont(forTextStyle: .body); field.textAlignment = .right
            field.autocorrectionType = .no; field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing; field.delegate = self
        }
        remoteMFiURL.keyboardType = .URL; remoteMFiURL.returnKeyType = .next
        remoteMFiURL.accessibilityLabel = "远程 MFi 服务地址"
        remoteMFiToken.isSecureTextEntry = true; remoteMFiToken.returnKeyType = .done
        remoteMFiToken.accessibilityLabel = "远程 MFi Bearer Token"
        remoteMFiToken.addTarget(self, action: #selector(remoteMFiTokenEdited), for: .editingChanged)

        ssid.returnKeyType = .next; password.returnKeyType = .next
        ssid.addTarget(self, action: #selector(networkEditingEnded), for: .editingDidEnd)
        password.addTarget(self, action: #selector(passwordEdited), for: .editingChanged)
        background.isOn = draft.keepBackground
        liveActivity.isOn = draft.liveActivityKeepAlive; silentAudio.isOn = draft.silentAudioKeepAlive
        liveActivity.accessibilityLabel = "实时活动与 BLE 保活"
        silentAudio.accessibilityLabel = "静音音频保活"
        autoConnect.isOn = draft.autoConnectInstrument; autoStart.isOn = draft.autoStartCarPlay
        autoConnect.accessibilityLabel = "打开 App 自动连接仪表"
        autoStart.accessibilityLabel = "连接仪表后自动开启 CarPlay"
        autoStop.isOn = draft.autoStopCarPlayOnDisconnect
        autoStop.accessibilityLabel = "仪表断开后自动停止 CarPlay"
        squareCarPlay.isOn = draft.squareCarPlay; squareCarPlay.accessibilityLabel = "CarPlay 方角画面"
        headUnitTouch.isOn = draft.forwardHeadUnitTouch; headUnitTouch.accessibilityLabel = "车机触控回传"
        drivingSide.selectedSegmentIndex = draft.rightHandDrive ? 1 : 0
        drivingSide.accessibilityLabel = "CarPlay 驾驶位置"
        tableView.keyboardDismissMode = .interactive
        tableView.rowHeight = UITableView.automaticDimension; tableView.estimatedRowHeight = 52
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.purpose == .settings else { return }
            self.tableView.reloadRows(at: [IndexPath(row: 1, section: Section.carPlay.rawValue)], with: .none)
        }
    }
    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }
    // 两个入口共用网络分组；连接页另外显示仪表 IP 和连接操作。
    override func numberOfSections(in tableView: UITableView) -> Int { purpose == .settings ? Section.allCases.count : 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == Section.network.rawValue { return 3 }
        if section == Section.instrument.rawValue { return 1 }
        guard purpose == .settings, let group = Section(rawValue: section) else { return 1 }
        switch group {
        case .network: return 3
        case .instrument: return 1
        case .automatic: return 3
        case .carPlay: return 8
        case .authentication: return draft.authMode == .remoteMFi ? 4 : 2
        case .background: return 3
        case .weather: return 2
        case .diagnostics: return 3
        case .about: return 1
        }
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if purpose == .connect && section == 2 { return nil }
        return Section(rawValue: section)?.title
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard purpose == .settings, Section(rawValue: section) == .authentication else { return nil }
        return draft.authMode == .remoteMFi
            ? "兼容 xcertplay Remote MFI 协议（GET /mfi/certificate、POST /mfi/sign、POST /mfi/reset），支持 MFI 与 BAA 证书及 Bearer Token。"
            : "安装包已内置 MFi 证书，默认无需操作。可用「文件 App → 我的 iPhone → ford carplay → Identity」中的三件套覆盖内置证书，或切换为远程 MFi 服务。"
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let section = Section(rawValue: indexPath.section)
        let detail = purpose == .settings && (
            (section == .carPlay && [0,1,3,4].contains(indexPath.row))
            || (section == .authentication && (indexPath.row == 0 || (draft.authMode == .localFiles && indexPath.row == 1)))
            || section == .weather || section == .diagnostics || section == .about
        )
        let cell = UITableViewCell(style: detail ? .value1 : .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if section == .network || section == .instrument {
            let fields = section == .network ? [ssid, password, channel] : [host]
            let titles = section == .network ? ["Wi-Fi 名称", "密码", "Wi-Fi 信道"] : ["仪表 IP 地址"]
            let title = UILabel(); title.font = .preferredFont(forTextStyle: .body)
            title.text = titles[indexPath.row]
            title.setContentHuggingPriority(.required, for: .horizontal)
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [title, fields[indexPath.row]]); row.spacing = 16; row.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(row)
            NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 13), row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -13),
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: 26)])
        } else if purpose == .connect {
            cell.textLabel?.text = "连接仪表"; cell.textLabel?.textColor = .systemBlue
            cell.textLabel?.textAlignment = .center; cell.selectionStyle = .default
        } else if section == .automatic {
            cell.textLabel?.text = ["打开 App 自动连接仪表", "连接仪表后自动开启 CarPlay", "仪表断开后自动停止 CarPlay"][indexPath.row]
            cell.textLabel?.numberOfLines = 0; cell.accessoryView = [autoConnect, autoStart, autoStop][indexPath.row]
        } else if section == .carPlay {
            switch indexPath.row {
            case 0: cell.textLabel?.text = "声音输出"; cell.detailTextLabel?.text = "本机输出（iPhone）"
            case 1:
                cell.textLabel?.text = "当前实际输出"; cell.detailTextLabel?.text = currentAudioOutput()
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            case 2: cell.textLabel?.text = "左右舵"; cell.accessoryView = drivingSide
            case 3:
                cell.textLabel?.text = "CarPlay 分辨率"; cell.detailTextLabel?.text = draft.resolutionSummary
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
                cell.accessoryType = .disclosureIndicator; cell.selectionStyle = .default
            case 4:
                cell.textLabel?.text = "CarPlay 帧率"; cell.detailTextLabel?.text = draft.frameRateSummary
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
                cell.accessoryType = .disclosureIndicator; cell.selectionStyle = .default
            case 5: cell.textLabel?.text = "车机触控回传"; cell.accessoryView = headUnitTouch
            case 6: cell.textLabel?.text = "方角画面"; cell.accessoryView = squareCarPlay
            default: cell.textLabel?.text = "CarPlay 控制端口"; cell.accessoryView = carPlayPort
            }
        } else if section == .authentication {
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "认证方式"
                cell.detailTextLabel?.text = draft.authMode.shortTitle
                cell.accessoryType = .disclosureIndicator; cell.selectionStyle = .default
            case 1 where draft.authMode == .localFiles:
                cell.textLabel?.text = "认证目录"
                cell.detailTextLabel?.text = "ford carplay / Identity"
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            case 1, 2:
                let field = indexPath.row == 1 ? remoteMFiURL : remoteMFiToken
                let title = UILabel(); title.font = .preferredFont(forTextStyle: .body)
                title.text = indexPath.row == 1 ? "服务地址" : "Bearer Token"
                title.setContentHuggingPriority(.required, for: .horizontal)
                title.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = UIStackView(arrangedSubviews: [title, field]); row.spacing = 16; row.translatesAutoresizingMaskIntoConstraints = false
                cell.contentView.addSubview(row)
                NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                    row.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                    row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 13), row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -13),
                    row.heightAnchor.constraint(greaterThanOrEqualToConstant: 26)])
            default:
                cell.textLabel?.text = testingRemoteMFi ? "正在测试远程认证…" : "测试远程认证连接"
                cell.textLabel?.textColor = testingRemoteMFi ? .secondaryLabel : .systemBlue
                cell.textLabel?.textAlignment = .center
                cell.selectionStyle = testingRemoteMFi ? .none : .default
            }
        } else if section == .background {
            cell.textLabel?.text = ["允许后台连接", "实时活动＋BLE 保活", "静音音频保活"][indexPath.row]
            cell.accessoryView = [background, liveActivity, silentAudio][indexPath.row]
        } else if section == .weather {
            if indexPath.row == 0 {
                cell.textLabel?.text = "天气缓存时间"; cell.detailTextLabel?.text = "\(draft.weatherCacheMinutes) 分钟"
            } else {
                cell.textLabel?.text = "天气数据来源"; cell.detailTextLabel?.text = "Open-Meteo · CC BY 4.0"
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            }
            cell.accessoryType = .disclosureIndicator; cell.selectionStyle = .default
        } else if section == .diagnostics {
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "导出诊断摘要"
                cell.textLabel?.textColor = .systemBlue
                cell.selectionStyle = .default
            case 1:
                cell.textLabel?.text = "导出完整日志"
                cell.detailTextLabel?.text = DiagnosticFileLog.shared.fileURL.lastPathComponent
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
                cell.selectionStyle = .default
                cell.accessoryType = .disclosureIndicator
            default:
                cell.textLabel?.text = "日志位置"
                cell.detailTextLabel?.text = "文件 App → ford carplay → Logs"
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            }
        } else {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
            cell.textLabel?.text = "当前版本"; cell.detailTextLabel?.text = "\(version)（\(build)）"
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if purpose == .connect { if indexPath.section == 2 { save() }; return }
        if indexPath.section == Section.carPlay.rawValue && indexPath.row == 3 {
            selectResolution(at: indexPath)
        } else if indexPath.section == Section.carPlay.rawValue && indexPath.row == 4 {
            selectFrameRate(at: indexPath)
        } else if indexPath.section == Section.authentication.rawValue {
            if indexPath.row == 0 { selectAuthMode(at: indexPath) }
            else if draft.authMode == .remoteMFi && indexPath.row == 3 { testRemoteMFiConnection() }
        } else if indexPath.section == Section.weather.rawValue {
            if indexPath.row == 0 { chooseWeatherCache() }
            else if let url = URL(string: "https://open-meteo.com/") { UIApplication.shared.open(url) }
        } else if indexPath.section == Section.diagnostics.rawValue {
            if indexPath.row == 0 { exportDiagnosticSummary(at: indexPath) }
            else if indexPath.row == 1 { shareFullLog(at: indexPath) }
        }
    }
    /// 生成包含环境、配置与最近连接链路事件的文本，通过系统分享面板导出。
    private func exportDiagnosticSummary(at indexPath: IndexPath) {
        view.endEditing(true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let session = AVAudioSession.sharedInstance()
        let header = """
        === ford carplay 诊断摘要 ===
        版本 \(version) build \(build) 时间 \(ISO8601DateFormatter().string(from: Date()))
        本机IPv4: \(ReceiverConfiguration.localIPv4Addresses().joined(separator: ","))
        个人热点地址: \(ReceiverConfiguration.personalHotspotAddress() ?? "无")
        声音输出: \(session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ","))
        车载Wi-Fi SSID: \(draft.ssid) 信道: \(draft.wifiChannel) 车机IP: \(draft.host)
        文件日志: \(DiagnosticFileLog.shared.fileURL.lastPathComponent)
        === 结构化统计 ===
        \(RuntimeDiagnostics.shared.summary())
        === 连接链路事件 ===
        """
        let text = header + "\n" + RecentEvents.shared.connectionSummary()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ford-carplay-诊断摘要.txt")
        try? text.write(to: temp, atomically: true, encoding: .utf8)
        let picker = UIActivityViewController(activityItems: [temp], applicationActivities: nil)
        presentShareSheet(picker, at: indexPath)
    }

    /// 分享当前会话的完整日志文件，便于排查时直接发送。
    private func shareFullLog(at indexPath: IndexPath) {
        view.endEditing(true)
        let url = DiagnosticFileLog.shared.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            let alert = UIAlertController(title: "暂无日志", message: "成功连接一次车机后会自动生成日志文件。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        let picker = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        presentShareSheet(picker, at: indexPath)
    }

    private func presentShareSheet(_ picker: UIActivityViewController, at indexPath: IndexPath) {
        if let popover = picker.popoverPresentationController {
            popover.sourceView = tableView.cellForRow(at: indexPath) ?? view
            popover.sourceRect = popover.sourceView?.bounds ?? .zero
        }
        present(picker, animated: true)
    }

    private func selectAuthMode(at indexPath: IndexPath) {
        let picker = UIAlertController(title: "CarPlay 认证方式", message: "远程 MFi 模式兼容 xcertplay Remote MFI HTTP 接口。", preferredStyle: .actionSheet)
        for mode in InstrumentSettings.AuthMode.allCases {
            let title = mode.title + (mode == draft.authMode ? " ✓" : "")
            picker.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                self.draft.authMode = mode
                self.tableView.reloadSections(IndexSet(integer: Section.authentication.rawValue), with: .automatic)
            })
        }
        picker.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = picker.popoverPresentationController {
            popover.sourceView = tableView.cellForRow(at: indexPath) ?? view
            popover.sourceRect = popover.sourceView?.bounds ?? .zero
        }
        present(picker, animated: true)
    }
    private func testRemoteMFiConnection() {
        guard !testingRemoteMFi else { return }
        view.endEditing(true)
        let address = remoteMFiURL.text ?? ""
        let token = remoteMFiToken.text ?? ""
        let client: RemoteMFiIdentity
        do {
            client = try RemoteMFiIdentity(serverAddress: address, token: token, timeout: 8, maximumAttempts: 1)
        } catch {
            showMessage(error.localizedDescription)
            return
        }
        testingRemoteMFi = true
        tableView.reloadRows(at: [IndexPath(row: 3, section: Section.authentication.rawValue)], with: .none)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try client.verifyConnection() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.testingRemoteMFi = false
                if self.draft.authMode == .remoteMFi {
                    self.tableView.reloadRows(at: [IndexPath(row: 3, section: Section.authentication.rawValue)], with: .none)
                }
                switch result {
                case .success(let probe):
                    let kind = probe.certificateType == .baa ? "BAA" : "MFI v\(probe.protocolMajor)"
                    self.showMessage("远程 MFi 连接成功！\n证书类型：\(kind)\n证书长度：\(probe.certificateBytes) 字节\n响应耗时：\(probe.elapsedMilliseconds) ms")
                case .failure(let error):
                    self.showMessage("远程 MFi 连接失败：\n\(error.localizedDescription)")
                }
            }
        }
    }
    private func selectResolution(at indexPath: IndexPath) {
        let picker = UIAlertController(title: "CarPlay 分辨率", message: "保存后重新开启 CarPlay 生效。“自动匹配车机”会按车机亿连协商尺寸渲染。", preferredStyle: .actionSheet)
        for resolution in InstrumentSettings.Resolution.allCases {
            let title = resolution.title + (resolution == draft.resolution ? " ✓" : "")
            picker.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                self.draft.resolution = resolution
                self.tableView.reloadRows(at: [indexPath], with: .none)
            })
        }
        picker.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = picker.popoverPresentationController {
            popover.sourceView = tableView.cellForRow(at: indexPath) ?? view
            popover.sourceRect = popover.sourceView?.bounds ?? .zero
        }
        present(picker, animated: true)
    }
    private func selectFrameRate(at indexPath: IndexPath) {
        let picker = UIAlertController(title: "CarPlay 帧率", message: "保存后重新开启 CarPlay 生效。30 fps 省电稳定（默认）；60 fps 更流畅但耗电发热更高，按需选择。", preferredStyle: .actionSheet)
        for rate in InstrumentSettings.FrameRate.allCases {
            let title = rate.title + (rate == draft.frameRate ? " ✓" : "")
            picker.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                self.draft.frameRate = rate
                self.tableView.reloadRows(at: [indexPath], with: .none)
            })
        }
        picker.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = picker.popoverPresentationController {
            popover.sourceView = tableView.cellForRow(at: indexPath) ?? view
            popover.sourceRect = popover.sourceView?.bounds ?? .zero
        }
        present(picker, animated: true)
    }
    private func chooseWeatherCache() {
        let alert = UIAlertController(title: "天气缓存时间", message: nil, preferredStyle: .actionSheet)
        for minutes in InstrumentSettings.weatherCacheOptions {
            alert.addAction(UIAlertAction(title: "\(minutes) 分钟", style: .default) { [weak self] _ in
                self?.draft.weatherCacheMinutes = minutes
                self?.tableView.reloadSections(IndexSet(integer: Section.weather.rawValue), with: .none)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = tableView.cellForRow(at: IndexPath(row: 0, section: Section.weather.rawValue)) ?? view
            popover.sourceRect = popover.sourceView?.bounds ?? .zero
        }
        present(alert, animated: true)
    }
    private func currentAudioOutput() -> String {
        let names = AVAudioSession.sharedInstance().currentRoute.outputs.map { port -> String in
            switch port.portType {
            case .builtInSpeaker: return "扬声器"
            case .builtInReceiver: return "听筒"
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE: return "蓝牙"
            case .carAudio: return "CarPlay"
            case .headphones: return "有线耳机"
            case .airPlay: return "AirPlay"
            default: return "其他设备"
            }
        }
        return names.isEmpty ? "未激活" : names.joined(separator: "、")
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === ssid { password.becomeFirstResponder() }
        else if textField === password { channel.becomeFirstResponder() }
        else if textField === remoteMFiURL { remoteMFiToken.becomeFirstResponder() }
        else { textField.resignFirstResponder() }
        return true
    }
    @objc private func passwordEdited() { draft.password = password.text ?? "" }
    @objc private func remoteMFiTokenEdited() {
        draft.remoteMFiToken = remoteMFiToken.text ?? ""
        draft.remoteMFiTokenDirty = true
    }
    @objc private func networkEditingEnded() {
        let name = ssid.text ?? ""
        guard name != draft.ssid else { return }
        draft.ssid = name
        do { password.text = try WiFiCredentials.password(for: name) ?? "" }
        catch { password.text = ""; showMessage("无法读取已保存的密码，请重新输入。") }
    }
    private func current() throws -> InstrumentSettings {
        var value = draft
        value.ssid = ssid.text ?? ""; value.password = password.text ?? ""; value.host = host.text ?? ""
        guard let number = Int((channel.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)), (1...196).contains(number) else {
            throw ConfigurationError("Wi-Fi 信道必须是 1～196 的整数。")
        }
        value.wifiChannel = UInt8(number)
        guard let portNumber = UInt16((carPlayPort.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)), portNumber > 0 else {
            throw ConfigurationError("CarPlay 控制端口必须是 1～65535 的整数。")
        }
        value.carPlayPort = portNumber
        value.keepBackground = background.isOn; value.passwordIsKnown = true
        value.liveActivityKeepAlive = liveActivity.isOn; value.silentAudioKeepAlive = silentAudio.isOn
        value.autoConnectInstrument = autoConnect.isOn; value.autoStartCarPlay = autoStart.isOn
        value.autoStopCarPlayOnDisconnect = autoStop.isOn
        value.forwardHeadUnitTouch = headUnitTouch.isOn
        value.squareCarPlay = squareCarPlay.isOn
        value.rightHandDrive = drivingSide.selectedSegmentIndex == 1
        value.remoteMFiURL = remoteMFiURL.text ?? ""
        value.remoteMFiToken = remoteMFiToken.text ?? ""
        return value
    }
    @objc private func save() {
        view.endEditing(true)
        do {
            let value = try current().save(requireInstrument: purpose == .connect)
            onSaved?(value)
            let callback = onConnect, shouldConnect = purpose == .connect
            dismiss(animated: true) { if shouldConnect { callback?(value) } }
        } catch { showMessage(error.localizedDescription) }
    }
    @objc private func cancel() { dismiss(animated: true) }
    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default)); present(alert, animated: true)
    }
}
