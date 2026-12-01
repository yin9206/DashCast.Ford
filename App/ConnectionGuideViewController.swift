import UIKit

/// 连接说明弹窗：左对齐富文本 + 悬挂缩进，替代 UIAlertController 的居中纯文本。
/// 遵循 Apple HIG：支持 Dynamic Type / VoiceOver，提供关闭按钮、点击遮罩、下滑手势三条关闭路径，
/// 不覆盖系统返回手势，底部按钮满足 44pt 触控目标。
final class ConnectionGuideViewController: UIViewController, UIGestureRecognizerDelegate {

    var onOpenSettings: (() -> Void)?

    private let dim = UIView()
    private let card = UIView()
    private let grabber = UIView()
    private let textView = UITextView()

    init() {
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

        appendHeading("连接车机", symbol: "wifi", color: .systemBlue, to: result)
        appendStep(1, "车机以分屏 / 半屏打开「无线亿连」", color: .systemBlue, to: result)
        appendStep(2, "手机连上同一 Wi-Fi，并允许「本地网络」", color: .systemBlue, to: result)
        appendStep(3, "回到 App 点「连接车机」，成功时车机显示占位图", color: .systemBlue, to: result)

        appendHeading("开启 CarPlay", symbol: "play.rectangle.fill", color: .systemGreen, to: result)
        appendStep(1, "证书已内置，无需额外设置", color: .systemGreen, to: result)
        appendStep(2, "手机蓝牙连接车机，声音经蓝牙输出", color: .systemGreen, to: result)

        appendHeading("更多设置", symbol: "slider.horizontal.3", color: .systemIndigo, to: result)
        appendStep(1, "分辨率、帧率、MFi 认证：均在「设置」", color: .systemIndigo, to: result)
        appendStep(2, "日志导出：「设置 → 日志与诊断」", color: .systemIndigo, to: result)

        appendHint("连不上？", "多半是 iOS 会话停滞：彻底关闭 App，锁屏 1–2 分钟，开关 Wi-Fi 后重试。", to: result)
        return result
    }

    /// 分组标题：彩色圆角徽标 + 标题文字，用颜色区分三个步骤。
    private func appendHeading(_ text: String, symbol: String, color: UIColor, to result: NSMutableAttributedString) {
        let p = paragraph(headIndent: 0, spacingBefore: 18)
        let line = NSMutableAttributedString()
        line.append(badge(symbol, color: color))
        line.append(NSAttributedString(string: "  " + text + "\n", attributes: [
            .font: font(15, weight: .semibold, style: .headline),
            .foregroundColor: UIColor.label,
            .kern: 0.3
        ]))
        line.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: line.length))
        result.append(line)
    }

    private func appendStep(_ number: Int, _ text: String, color: UIColor, to result: NSMutableAttributedString) {
        let p = paragraph(headIndent: 26, spacingBefore: 6)
        let base: [NSAttributedString.Key: Any] = [
            .font: font(14, weight: .regular, style: .body),
            .foregroundColor: UIColor.label
        ]
        var numberAttrs = base
        numberAttrs[.font] = font(15, weight: .bold, style: .body)
        numberAttrs[.foregroundColor] = color
        let line = NSMutableAttributedString()
        line.append(NSAttributedString(string: "\(number)\t", attributes: numberAttrs))
        line.append(NSAttributedString(string: text + "\n", attributes: base))
        line.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: line.length))
        result.append(line)
    }

    /// 排障提示：橙色警示徽标 + 橙色短标题 + 灰色说明，与主流程区分。
    private func appendHint(_ title: String, _ detail: String, to result: NSMutableAttributedString) {
        let p = paragraph(headIndent: 0, spacingBefore: 16)
        let strong: [NSAttributedString.Key: Any] = [
            .font: font(12, weight: .semibold, style: .footnote),
            .foregroundColor: UIColor.systemOrange
        ]
        let normal: [NSAttributedString.Key: Any] = [
            .font: font(12, weight: .regular, style: .footnote),
            .foregroundColor: UIColor.secondaryLabel
        ]
        let line = NSMutableAttributedString()
        line.append(badge("exclamationmark.triangle.fill", color: .systemOrange, side: 18))
        line.append(NSAttributedString(string: "  " + title, attributes: strong))
        line.append(NSAttributedString(string: detail + "\n", attributes: normal))
        line.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: line.length))
        result.append(line)
    }

    /// 生成彩色圆角徽标（彩色底 + 白色符号），风格接近系统「设置」的图标，
    /// 随 Dynamic Type 缩放；深色模式下仍为白符号，对比度稳定。
    private func badge(_ symbol: String, color: UIColor, side: CGFloat = 22) -> NSAttributedString {
        let scaled = UIFontMetrics(forTextStyle: .headline).scaledValue(for: side)
        let image = UIGraphicsImageRenderer(size: CGSize(width: scaled, height: scaled)).image { _ in
            let rect = CGRect(x: 0, y: 0, width: scaled, height: scaled)
            color.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: scaled * 0.3).fill()
            let config = UIImage.SymbolConfiguration(pointSize: scaled * 0.56, weight: .semibold)
            if let glyph = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let size = glyph.size
                glyph.draw(at: CGPoint(x: (scaled - size.width) / 2, y: (scaled - size.height) / 2))
            }
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -(scaled * 0.18), width: scaled, height: scaled)
        return NSAttributedString(attachment: attachment)
    }

    private func paragraph(headIndent: CGFloat, spacingBefore: CGFloat) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = .left
        p.headIndent = headIndent
        p.firstLineHeadIndent = 0
        p.tabStops = [NSTextTab(textAlignment: .left, location: headIndent, options: [:])]
        p.paragraphSpacingBefore = spacingBefore
        p.lineSpacing = 4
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
