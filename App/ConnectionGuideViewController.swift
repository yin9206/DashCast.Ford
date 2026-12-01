import UIKit

/// 连接说明弹窗：左对齐富文本 + 悬挂缩进，替代 UIAlertController 的居中纯文本。
/// 遵循 Apple HIG：支持 Dynamic Type / VoiceOver，提供关闭按钮、点击遮罩、下滑手势三条关闭路径，
/// 不覆盖系统返回手势，底部按钮满足 44pt 触控目标。
final class ConnectionGuideViewController: UIViewController, UIGestureRecognizerDelegate {

    var onOpenSettings: (() -> Void)?

    private let logName: String
    private let dim = UIView()
    private let card = UIView()
    private let grabber = UIView()
    private let textView = UITextView()

    init(logName: String) {
        self.logName = logName
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildDim()
        buildCard()
        applyText()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if previous?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applyText()
        }
    }

    // MARK: - 背景遮罩：点击卡片外部关闭
    private func buildDim() {
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dim.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dim)
        NSLayoutConstraint.activate([
            dim.topAnchor.constraint(equalTo: view.topAnchor),
            dim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dim.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(close))
        tap.delegate = self
        dim.addGestureRecognizer(tap)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.view === dim
    }

    // MARK: - 卡片
    private func buildCard() {
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        let title = UILabel()
        title.text = "连接说明"
        title.font = font(15, weight: .semibold, style: .headline)
        title.textColor = .label
        title.setContentHuggingPriority(.required, for: .horizontal)

        let closeButton = UIButton(type: .system)
        closeButton.setTitle("关闭", for: .normal)
        closeButton.titleLabel?.font = font(15, weight: .regular, style: .body)
        closeButton.accessibilityLabel = "关闭连接说明"
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            closeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        let header = UIStackView(arrangedSubviews: [title, closeButton])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8

        let topSeparator = separator()

        grabber.backgroundColor = .separator
        grabber.layer.cornerRadius = 2
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.isUserInteractionEnabled = true
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(close))
        swipe.direction = .down
        grabber.addGestureRecognizer(swipe)
        let grabberBar = UIView()
        grabberBar.backgroundColor = .separator
        grabberBar.layer.cornerRadius = 2
        grabberBar.translatesAutoresizingMaskIntoConstraints = false
        grabber.addSubview(grabberBar)
        NSLayoutConstraint.activate([
            grabberBar.widthAnchor.constraint(equalToConstant: 36),
            grabberBar.heightAnchor.constraint(equalToConstant: 4),
            grabberBar.centerXAnchor.constraint(equalTo: grabber.centerXAnchor),
            grabberBar.centerYAnchor.constraint(equalTo: grabber.centerYAnchor)
        ])

        textView.isEditable = false
        textView.isSelectable = false
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        textView.alwaysBounceVertical = true
        textView.accessibilityLabel = "连接说明正文"
        textView.translatesAutoresizingMaskIntoConstraints = false

        let bottomSeparator = separator()

        let settingsButton = UIButton(type: .system)
        settingsButton.setTitle("去设置", for: .normal)
        settingsButton.titleLabel?.font = font(15, weight: .regular, style: .body)
        settingsButton.accessibilityLabel = "前往设置"
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)

        let okButton = UIButton(type: .system)
        okButton.setTitle("好", for: .normal)
        okButton.titleLabel?.font = font(15, weight: .semibold, style: .body)
        okButton.accessibilityLabel = "关闭连接说明"
        okButton.addTarget(self, action: #selector(close), for: .touchUpInside)

        let buttons = UIStackView(arrangedSubviews: [settingsButton, okButton])
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 8

        let stack = UIStackView(arrangedSubviews: [grabber, header, topSeparator, textView, bottomSeparator, buttons])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let safe = view.safeAreaLayoutGuide
        // 固定卡片高度，让 UITextView 在 stack 中分配到确定的剩余高度并可滚动；
        // 上限受安全区域约束，覆盖 iPhone SE 到 Pro Max。
        let cardHeight = min(560, UIScreen.main.bounds.height - 120)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 480),
            card.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -32),
            card.heightAnchor.constraint(equalToConstant: cardHeight),
            card.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -48),

            grabber.heightAnchor.constraint(equalToConstant: 32),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            topSeparator.heightAnchor.constraint(equalToConstant: 0.5),
            bottomSeparator.heightAnchor.constraint(equalToConstant: 0.5),
            buttons.heightAnchor.constraint(equalToConstant: 44),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),

            settingsButton.heightAnchor.constraint(equalToConstant: 44),
            okButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func separator() -> UIView {
        let v = UIView()
        v.backgroundColor = .separator
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    // MARK: - 富文本：左对齐 + 悬挂缩进
    private func applyText() {
        textView.attributedText = buildAttributedText()
    }

    private func buildAttributedText() -> NSAttributedString {
        let result = NSMutableAttributedString()
        append("① 连接车机（无线亿连）", style: .heading, to: result)
        appendStep(1, "车机以分屏/半屏打开「无线亿连」", to: result)
        appendStep(2, "iPhone 连上车机 Wi-Fi，并允许「本地网络」", to: result)
        appendStep(3, "扫码，或在「设置」填 Wi-Fi 名称和密码（IP 可留空自动发现）", to: result)
        appendStep(4, "点「连接车机」，成功时车机显示占位图", to: result)

        append("② 开启 CarPlay（已内置 MFi 证书，通常无需设置）", style: .heading, to: result)
        appendBullet("内置证书自动加载；如需换证，把 certificate.p7b、leaf.cer、private.x963 放入「文件 App → 我的 iPhone → ford carplay → Identity」覆盖", to: result)
        appendBullet("远程 MFi（xcertplay API，支持 MFI v2/v3 与 BAA）：在「设置 → CarPlay 认证（MFi）」切到「远程 MFi 服务」，填服务地址和可选 Bearer Token，点「测试远程认证连接」通过后开启", to: result)

        append("③ 画质与声音（蒙迪欧 27 英寸屏）", style: .heading, to: result)
        appendBullet("分辨率默认「自动匹配车机」；若车机全屏展开，可在「设置 → CarPlay 分辨率」选「2016 × 756（蒙迪欧半屏）」", to: result)
        appendBullet("帧率在「设置 → CarPlay 帧率」选上限，默认跟随车机", to: result)
        appendBullet("声音请保持手机蓝牙连接车机", to: result)

        append("④ 连接失败怎么办", style: .heading, to: result)
        appendBullet("日志有「会话请求 #1」但无「收到控制连接」= iOS 会话停滞（非密码错）：彻底关闭 App → 锁屏 1–2 分钟 → 开关 Wi-Fi → 重开", to: result)
        appendBullet("出现「回连地址选择首选接口」= 未找到同网段地址：检查手机是否已加入车机 Wi-Fi", to: result)

        append("日志与诊断：「设置 → 日志与诊断」可导出摘要或完整日志；完整日志也在「文件 App → 我的 iPhone → ford carplay → Logs → \(logName)」", style: .note, to: result)
        return result
    }

    private enum TextKind { case heading, body, note }

    private func append(_ text: String, style: TextKind, to result: NSMutableAttributedString) {
        let p = paragraph(headIndent: 0, spacingBefore: style == .heading ? 12 : 0)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font(style == .heading ? 15 : (style == .note ? 12 : 14),
                        weight: style == .heading ? .semibold : .regular,
                        style: style == .heading ? .headline : (style == .note ? .footnote : .body)),
            .foregroundColor: style == .note ? UIColor.secondaryLabel : UIColor.label,
            .paragraphStyle: p
        ]
        result.append(NSAttributedString(string: text + "\n", attributes: attributes))
    }

    private func appendStep(_ number: Int, _ text: String, to result: NSMutableAttributedString) {
        let p = paragraph(headIndent: 24, spacingBefore: 0)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font(14, weight: .regular, style: .body),
            .foregroundColor: UIColor.label,
            .paragraphStyle: p
        ]
        result.append(NSAttributedString(string: "\(number))\t\(text)\n", attributes: attributes))
    }

    private func appendBullet(_ text: String, to result: NSMutableAttributedString) {
        let p = paragraph(headIndent: 24, spacingBefore: 0)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font(14, weight: .regular, style: .body),
            .foregroundColor: UIColor.label,
            .paragraphStyle: p
        ]
        result.append(NSAttributedString(string: "•\t\(text)\n", attributes: attributes))
    }

    private func paragraph(headIndent: CGFloat, spacingBefore: CGFloat) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = .left
        p.headIndent = headIndent
        p.firstLineHeadIndent = 0
        p.tabStops = [NSTextTab(textAlignment: .left, location: headIndent, options: [:])]
        p.paragraphSpacingBefore = spacingBefore
        p.lineBreakMode = .byWordWrapping
        return p
    }

    private func font(_ size: CGFloat, weight: UIFont.Weight, style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    }

    // MARK: - 动作
    @objc private func close() {
        dismiss(animated: true)
    }

    @objc private func openSettings() {
        dismiss(animated: true) { [weak self] in self?.onOpenSettings?() }
    }
}
