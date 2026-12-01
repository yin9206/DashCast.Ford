import UIKit

/// 首页展示本机 CarPlay 画面预览、实时连接状态提示、分步连接引导与快捷操作。
final class CarPlayDashboardView: UIView {
    struct GuideState {
        let identityReady: Bool
        let usingRemoteAuth: Bool
        let networkConfigured: Bool
        let headUnitConnected: Bool
        let carPlayRunning: Bool
        let videoDisplayed: Bool
    }

    let start = UIButton(type: .system), instrument = UIButton(type: .system), scan = UIButton(type: .system)
    let more = DashboardTile(title: "连接说明", symbol: "book.closed", color: .systemTeal)
    let settings = DashboardTile(title: "设置", symbol: "gearshape", color: .systemPurple)
    let preview = UIView()
    let placeholder = CarPlayPlaceholderView()
    let expand = UIButton(type: .system)
    let pictureInPicture = UIButton(type: .system)
    private let previewBadge = UILabel()
    private let headUnitDot = UIView()
    private let headUnitStatus = UILabel()
    private let carPlayDot = UIView()
    private let carPlayStatus = UILabel()
    private let liveHint = UILabel()
    private var guideSteps: [DashboardGuideStepView] = []
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .light
        backgroundColor = UIColor(red: 0.81, green: 0.9, blue: 0.98, alpha: 1)
        gradient.colors = [UIColor(red: 0.78, green: 0.89, blue: 0.98, alpha: 1).cgColor,
            UIColor(red: 0.83, green: 0.92, blue: 0.99, alpha: 1).cgColor, UIColor(red: 0.92, green: 0.94, blue: 0.95, alpha: 1).cgColor]
        gradient.locations = [0, 0.65, 1]; layer.insertSublayer(gradient, at: 0)
        let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false; scroll.alwaysBounceVertical = true; addSubview(scroll)
        let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 16; stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 18), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -32),
            stack.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor), stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36)
        ])

        let title = UILabel(); title.text = "ford carplay"; title.font = .systemFont(ofSize: 28, weight: .semibold)
        title.textColor = UIColor(red: 0.11, green: 0.19, blue: 0.24, alpha: 1)
        scan.setImage(UIImage(systemName: "qrcode.viewfinder", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26)), for: .normal)
        scan.tintColor = title.textColor; scan.accessibilityLabel = "扫码连接车机"
        scan.widthAnchor.constraint(equalToConstant: 46).isActive = true; scan.heightAnchor.constraint(equalToConstant: 46).isActive = true
        let header = UIStackView(arrangedSubviews: [title, UIView(), scan]); header.alignment = .center
        stack.addArrangedSubview(header); stack.setCustomSpacing(18, after: header)

        for (button, text) in [(instrument, "连接车机"), (start, "开启CarPlay")] {
            var style = UIButton.Configuration.filled(); style.title = text; style.cornerStyle = .capsule
            style.baseForegroundColor = UIColor(red: 0.13, green: 0.20, blue: 0.24, alpha: 1); style.baseBackgroundColor = .white.withAlphaComponent(0.9)
            style.contentInsets = .init(top: 15, leading: 6, bottom: 15, trailing: 6)
            style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in var result = attributes; result.font = .systemFont(ofSize: 16, weight: .semibold); return result }
            button.configuration = style
        }
        let actions = UIStackView(arrangedSubviews: [instrument, start]); actions.spacing = 12; actions.distribution = .fillEqually
        stack.addArrangedSubview(actions)

        preview.backgroundColor = UIColor.white.withAlphaComponent(0.55); preview.layer.cornerRadius = 22; preview.clipsToBounds = true
        preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 9.0 / 16).isActive = true
        stack.addArrangedSubview(preview)
        placeholder.translatesAutoresizingMaskIntoConstraints = false; preview.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: preview.leadingAnchor), placeholder.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: preview.topAnchor), placeholder.bottomAnchor.constraint(equalTo: preview.bottomAnchor)
        ])

        previewBadge.font = .systemFont(ofSize: 11, weight: .medium); previewBadge.textColor = .white
        previewBadge.backgroundColor = UIColor.black.withAlphaComponent(0.48); previewBadge.layer.cornerRadius = 10
        previewBadge.clipsToBounds = true; previewBadge.textAlignment = .center; previewBadge.isHidden = true
        previewBadge.translatesAutoresizingMaskIntoConstraints = false; preview.addSubview(previewBadge)
        NSLayoutConstraint.activate([
            previewBadge.topAnchor.constraint(equalTo: preview.topAnchor, constant: 10),
            previewBadge.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 10),
            previewBadge.heightAnchor.constraint(equalToConstant: 24)
        ])

        expand.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal); expand.accessibilityLabel = "横屏全屏显示 CarPlay"
        expand.tintColor = .white; expand.backgroundColor = UIColor.black.withAlphaComponent(0.45); expand.layer.cornerRadius = 14
        expand.translatesAutoresizingMaskIntoConstraints = false; expand.isHidden = true; preview.addSubview(expand)
        NSLayoutConstraint.activate([
            expand.topAnchor.constraint(equalTo: preview.topAnchor, constant: 8), expand.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -8),
            expand.widthAnchor.constraint(equalToConstant: 40), expand.heightAnchor.constraint(equalToConstant: 40)
        ])
        pictureInPicture.setImage(UIImage(systemName: "pip.enter"), for: .normal)
        pictureInPicture.accessibilityLabel = "开启画中画"
        pictureInPicture.tintColor = .white; pictureInPicture.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        pictureInPicture.layer.cornerRadius = 14; pictureInPicture.translatesAutoresizingMaskIntoConstraints = false
        pictureInPicture.isHidden = true; preview.addSubview(pictureInPicture)
        NSLayoutConstraint.activate([
            pictureInPicture.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -8),
            pictureInPicture.trailingAnchor.constraint(equalTo: expand.trailingAnchor),
            pictureInPicture.widthAnchor.constraint(equalToConstant: 40), pictureInPicture.heightAnchor.constraint(equalToConstant: 40)
        ])

        stack.addArrangedSubview(makeStatusCard())
        let tiles = UIStackView(arrangedSubviews: [more, settings]); tiles.spacing = 12; tiles.distribution = .fillEqually
        stack.addArrangedSubview(tiles)
        stack.addArrangedSubview(makeGuideCard())
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); gradient.frame = bounds }

    func updateStatus(headUnitText: String, headUnitColor: UIColor,
                      carPlayText: String, carPlayColor: UIColor,
                      hint: String, previewBadgeText: String?) {
        headUnitDot.backgroundColor = headUnitColor
        headUnitStatus.text = headUnitText
        carPlayDot.backgroundColor = carPlayColor
        carPlayStatus.text = carPlayText
        liveHint.text = hint
        if let badge = previewBadgeText, !badge.isEmpty {
            previewBadge.text = "  \(badge)  "
            previewBadge.isHidden = false
            preview.bringSubviewToFront(previewBadge)
        } else {
            previewBadge.isHidden = true
        }
    }

    func updateGuide(_ state: GuideState) {
        guard guideSteps.count == 4 else { return }
        guideSteps[0].configure(
            completed: state.identityReady,
            active: !state.identityReady,
            detail: state.identityReady
                ? (state.usingRemoteAuth
                    ? "已配置远程 MFi 认证服务（xcertplay API），可随时开启本机 CarPlay。"
                    : "本地认证文件已校验通过，可随时开启本机 CarPlay。")
                : (state.usingRemoteAuth
                    ? "请在「设置 → CarPlay 认证（MFi）」填写远程 MFi 服务地址并测试连接；暂未配置时也可先点「连接车机」测试亿连通道。"
                    : "安装包已内置 MFi 证书，正常情况下无需配置。若仍提示未就绪，请在「设置 → CarPlay 认证（MFi）」切换远程 MFi 服务，或将三件套放入「文件 App → ford carplay → Identity」覆盖内置。")
        )
        guideSteps[1].configure(
            completed: state.headUnitConnected,
            active: !state.headUnitConnected && !state.networkConfigured,
            detail: "蒙迪欧车机以分屏/半屏打开无线亿连；iPhone 连上车机 Wi-Fi 并允许本地网络权限，蓝牙连接车机播放声音。"
        )
        guideSteps[2].configure(
            completed: state.headUnitConnected,
            active: !state.headUnitConnected && state.networkConfigured,
            detail: state.headUnitConnected
                ? "车机无线亿连通道已建立，视频与触控回传已就绪。"
                : "点右上角扫码或在「设置」填写车机 Wi-Fi 名称和密码（IP 可留空自动发现），再点「连接车机」，成功后车机将显示占位画面。"
        )
        guideSteps[3].configure(
            completed: state.videoDisplayed,
            active: state.carPlayRunning && !state.videoDisplayed || (state.identityReady && state.headUnitConnected && !state.carPlayRunning),
            detail: state.videoDisplayed
                ? "本机 CarPlay 画面正常输出中，点击上方预览区或全屏按钮可横屏操作。"
                : "点击「开启CarPlay」，本机预览区出现 CarPlay 画面后将自动同步推送至车机大屏。"
        )
    }

    private func makeStatusCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .white.withAlphaComponent(0.92)
        card.layer.cornerRadius = 20
        let rows = UIStackView(arrangedSubviews: [
            makeStatusRow(label: "车机亿连", dot: headUnitDot, value: headUnitStatus),
            makeStatusRow(label: "本机 CarPlay", dot: carPlayDot, value: carPlayStatus)
        ])
        rows.axis = .vertical; rows.spacing = 8

        let divider = UIView()
        divider.backgroundColor = UIColor.separator.withAlphaComponent(0.35)
        divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        liveHint.font = .systemFont(ofSize: 13); liveHint.textColor = .secondaryLabel
        liveHint.numberOfLines = 0
        liveHint.text = "请按下方引导步骤完成连接；未放认证文件也可先点击「连接车机」测试亿连画面。"

        let content = UIStackView(arrangedSubviews: [rows, divider, liveHint])
        content.axis = .vertical; content.spacing = 10; content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16)
        ])
        return card
    }

    private func makeStatusRow(label: String, dot: UIView, value: UILabel) -> UIView {
        let name = UILabel()
        name.text = label; name.font = .systemFont(ofSize: 14, weight: .medium)
        name.textColor = UIColor(red: 0.13, green: 0.20, blue: 0.24, alpha: 1)
        name.setContentHuggingPriority(.required, for: .horizontal)

        dot.backgroundColor = .systemGray3; dot.layer.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 9).isActive = true

        value.font = .systemFont(ofSize: 14); value.textColor = .secondaryLabel
        value.textAlignment = .right; value.adjustsFontSizeToFitWidth = true; value.minimumScaleFactor = 0.8

        let row = UIStackView(arrangedSubviews: [dot, name, value])
        row.axis = .horizontal; row.alignment = .center; row.spacing = 8
        return row
    }

    private func makeGuideCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .white.withAlphaComponent(0.92)
        card.layer.cornerRadius = 20

        let title = UILabel()
        title.text = "连接引导步骤"
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = UIColor(red: 0.11, green: 0.19, blue: 0.24, alpha: 1)

        let steps = [
            DashboardGuideStepView(step: 1, title: "确认 CarPlay 认证（已内置，通常无需操作）"),
            DashboardGuideStepView(step: 2, title: "连接车机无线 Wi-Fi 与蓝牙"),
            DashboardGuideStepView(step: 3, title: "扫码或配置网络并连接车机"),
            DashboardGuideStepView(step: 4, title: "开启本机 CarPlay 并同步投屏")
        ]
        guideSteps = steps

        let content = UIStackView(arrangedSubviews: [title] + steps)
        content.axis = .vertical; content.spacing = 12; content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16)
        ])
        return card
    }
}

private final class DashboardGuideStepView: UIView {
    private let badge = UILabel()
    private let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()

    init(step: Int, title: String) {
        super.init(frame: .zero)
        badge.text = "\(step)"
        badge.font = .systemFont(ofSize: 12, weight: .bold)
        badge.textColor = .white; badge.textAlignment = .center
        badge.backgroundColor = .systemGray3; badge.layer.cornerRadius = 11; badge.clipsToBounds = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.widthAnchor.constraint(equalToConstant: 22).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 22).isActive = true

        check.tintColor = .systemGreen; check.contentMode = .scaleAspectFit; check.isHidden = true
        check.translatesAutoresizingMaskIntoConstraints = false
        check.widthAnchor.constraint(equalToConstant: 22).isActive = true
        check.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let iconBox = UIView(); iconBox.translatesAutoresizingMaskIntoConstraints = false
        iconBox.widthAnchor.constraint(equalToConstant: 22).isActive = true
        iconBox.heightAnchor.constraint(equalToConstant: 22).isActive = true
        iconBox.addSubview(badge); iconBox.addSubview(check)
        NSLayoutConstraint.activate([
            badge.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor), badge.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            check.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor), check.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor)
        ])

        titleLabel.text = title; titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = UIColor(red: 0.13, green: 0.20, blue: 0.24, alpha: 1); titleLabel.numberOfLines = 0
        detailLabel.font = .systemFont(ofSize: 12.5); detailLabel.textColor = .secondaryLabel; detailLabel.numberOfLines = 0

        let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        textStack.axis = .vertical; textStack.spacing = 3

        let row = UIStackView(arrangedSubviews: [iconBox, textStack])
        row.axis = .horizontal; row.alignment = .top; row.spacing = 10; row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(completed: Bool, active: Bool, detail: String) {
        badge.isHidden = completed
        check.isHidden = !completed
        badge.backgroundColor = active ? .systemBlue : .systemGray3
        titleLabel.textColor = completed ? .systemGreen : (active ? .systemBlue : UIColor(red: 0.13, green: 0.20, blue: 0.24, alpha: 1))
        detailLabel.text = detail
    }
}

final class DashboardTile: UIButton {
    private let gradient = CAGradientLayer()
    init(title: String, symbol: String, color: UIColor) {
        super.init(frame: .zero); layer.cornerRadius = 22; clipsToBounds = true; accessibilityLabel = title
        gradient.colors = [UIColor.white.withAlphaComponent(0.94).cgColor, color.withAlphaComponent(0.13).cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 1); gradient.endPoint = CGPoint(x: 1, y: 0); layer.insertSublayer(gradient, at: 0)
        let label = UILabel(); label.text = title; label.font = .systemFont(ofSize: 20, weight: .semibold); label.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: symbol)); icon.tintColor = color.withAlphaComponent(0.75); icon.contentMode = .scaleAspectFit; icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label); addSubview(icon)
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 96), label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), label.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18), icon.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14), icon.widthAnchor.constraint(equalToConstant: 32), icon.heightAnchor.constraint(equalToConstant: 32)])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); gradient.frame = bounds }
}
