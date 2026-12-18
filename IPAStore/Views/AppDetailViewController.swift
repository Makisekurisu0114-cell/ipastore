import UIKit

/// 应用详情: 头部信息、版本选择、简介、App Store 式下载安装入口。
/// 点击"下载并安装"后不弹任何提示, 下载与安装进度直接显示在当前页:
/// 按钮变为进度控制 (短按暂停/继续, 长按停止并自动清理下载缓存),
/// 安装完成后按钮变为"打开", 点击直接启动已安装的应用。
final class AppDetailViewController: UIViewController {

    private let app: StoreApp
    private let sourceName: String
    private var selectedVersion: AppVersion?
    private var versionButtons: [UIButton] = []

    private let scrollView = UIScrollView()
    private let contentStackView = UIStackView()
    /// 安装区: 进度条 + 状态文字 + 主按钮, 三者随状态显示或隐藏。
    private let installStack = UIStackView()
    private let progressView = UIProgressView(progressViewStyle: .bar)
    private let statusLabel = UILabel()
    private let installButton = UIButton(type: .system)
    /// 下载/安装状态变化通知的订阅令牌, 页面存活期间始终接收。
    private var observerTokens: [NSObjectProtocol] = []
    private let iconImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 16
        imageView.tintColor = .tertiaryLabel
        imageView.image = UIImage(systemName: "square.grid.2x2")
        return imageView
    }()

    init(app: StoreApp, sourceName: String) {
        self.app = app
        self.sourceName = sourceName
        self.selectedVersion = app.latestVersion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 Storyboard/XIB 初始化")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = app.name
        view.backgroundColor = .systemGroupedBackground
        setupScrollView()
        setupHeader()
        setupInstallSection()
        setupDescription()
        setupVersionSection()
        loadIcon()
        registerForChangeNotifications()
        refreshInstallSection()
    }

    deinit {
        observerTokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// 订阅下载与登记两条数据线的变化通知 (主线程)。
    /// 订阅与页面生命周期一致, 不再挂在 viewWillAppear 上,
    /// 下载/安装/安装完成的每一步都会实时刷新本页, 无需切换页面。
    private func registerForChangeNotifications() {
        let center = NotificationCenter.default
        observerTokens.append(center.addObserver(
            forName: DownloadManager.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshInstallSection()
        })
        observerTokens.append(center.addObserver(
            forName: InstallCenter.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshInstallSection()
        })
    }

    // MARK: - 界面搭建

    private func setupScrollView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)

        contentStackView.axis = .vertical
        contentStackView.spacing = 16
        contentStackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 20),
            contentStackView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            contentStackView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            contentStackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32)
        ])
    }

    private func setupHeader() {
        let headerStack = UIStackView()
        headerStack.axis = .horizontal
        headerStack.alignment = .center
        headerStack.spacing = 14

        headerStack.addArrangedSubview(iconImageView)
        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconImageView.widthAnchor.constraint(equalToConstant: 84),
            iconImageView.heightAnchor.constraint(equalToConstant: 84)
        ])

        let titleStack = UIStackView()
        titleStack.axis = .vertical
        titleStack.spacing = 4

        let nameLabel = UILabel()
        nameLabel.font = .preferredFont(forTextStyle: .title2)
        nameLabel.text = app.name
        nameLabel.numberOfLines = 0

        let developerLabel = UILabel()
        developerLabel.font = .preferredFont(forTextStyle: .subheadline)
        developerLabel.textColor = .secondaryLabel
        developerLabel.text = app.developerName ?? app.bundleIdentifier

        let bundleLabel = UILabel()
        bundleLabel.font = .preferredFont(forTextStyle: .footnote)
        bundleLabel.textColor = .tertiaryLabel
        bundleLabel.text = app.bundleIdentifier

        if let subtitle = app.subtitle, !subtitle.isEmpty {
            let subtitleLabel = UILabel()
            subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
            subtitleLabel.textColor = .secondaryLabel
            subtitleLabel.numberOfLines = 0
            subtitleLabel.text = subtitle
            titleStack.addArrangedSubview(subtitleLabel)
        }
        titleStack.addArrangedSubview(nameLabel)
        titleStack.addArrangedSubview(developerLabel)
        titleStack.addArrangedSubview(bundleLabel)

        headerStack.addArrangedSubview(titleStack)
        contentStackView.addArrangedSubview(headerStack)

        let sourceLabel = UILabel()
        sourceLabel.font = .preferredFont(forTextStyle: .caption1)
        sourceLabel.textColor = .tertiaryLabel
        sourceLabel.text = "来源订阅源: \(sourceName)"
        contentStackView.addArrangedSubview(sourceLabel)
    }

    private func setupInstallSection() {
        installStack.axis = .vertical
        installStack.spacing = 8

        progressView.isHidden = true
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.isHidden = true

        var configuration = UIButton.Configuration.filled()
        configuration.background.cornerRadius = 12
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        installButton.configuration = configuration
        installButton.addTarget(self, action: #selector(installTapped), for: .touchUpInside)
        installButton.addGestureRecognizer(
            UILongPressGestureRecognizer(target: self, action: #selector(installLongPressed(_:))))

        installStack.addArrangedSubview(progressView)
        installStack.addArrangedSubview(statusLabel)
        installStack.addArrangedSubview(installButton)
        contentStackView.addArrangedSubview(installStack)
    }

    private func setupDescription() {
        contentStackView.addArrangedSubview(makeSectionHeader("简介"))
        let descriptionLabel = UILabel()
        descriptionLabel.font = .preferredFont(forTextStyle: .body)
        descriptionLabel.numberOfLines = 0
        descriptionLabel.text = app.localizedDescription ?? "该应用没有提供简介。"
        contentStackView.addArrangedSubview(descriptionLabel)
    }

    private func setupVersionSection() {
        guard !app.versions.isEmpty else { return }
        contentStackView.addArrangedSubview(makeSectionHeader("全部版本 (从新到旧)"))

        let limitedVersions = app.versions.prefix(12)
        for (index, version) in limitedVersions.enumerated() {
            var configuration = UIButton.Configuration.plain()
            configuration.title = versionSummary(version)
            configuration.titleAlignment = .leading
            configuration.baseForegroundColor = .label
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
            configuration.background.cornerRadius = 10
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.preferredFont(forTextStyle: .subheadline)
                return outgoing
            }
            let button = UIButton(configuration: configuration)
            button.titleLabel?.numberOfLines = 0
            button.tag = index
            button.addTarget(self, action: #selector(versionTapped(_:)), for: .touchUpInside)
            versionButtons.append(button)
            contentStackView.addArrangedSubview(button)
        }
        highlightSelectedVersion()
    }

    private func makeSectionHeader(_ text: String) -> UILabel {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .title3)
        label.text = text
        return label
    }

    private func versionSummary(_ version: AppVersion) -> String {
        var parts = ["v\(version.version)"]
        let dateText = Formatters.displayDate(version.date)
        if !dateText.isEmpty {
            parts.append(dateText)
        }
        if let size = version.size {
            parts.append(Formatters.fileSize(size))
        }
        if version.version == app.latestVersion?.version {
            parts.append("最新")
        }
        return parts.joined(separator: "  ·  ")
    }

    private func highlightSelectedVersion() {
        let selectedIndex = app.versions.firstIndex { $0.version == selectedVersion?.version }
        for (index, button) in versionButtons.enumerated() {
            let color: UIColor = index == selectedIndex
                ? view.tintColor.withAlphaComponent(0.18)
                : .secondarySystemFill
            button.configuration?.background.backgroundColor = color
        }
    }

    private func loadIcon() {
        Task { [weak self] in
            guard let self else { return }
            let image = await AsyncImageLoader.shared.loadImage(from: self.app.iconURL)
            self.iconImageView.image = image ?? UIImage(systemName: "square.grid.2x2")
        }
    }

    // MARK: - 安装区状态机

    /// 当前选中版本对应的下载任务与已安装记录。
    private func installContext() -> (item: DownloadItem?, installedRecord: IPARecord?) {
        let item = selectedVersion.flatMap {
            DownloadManager.shared.item(for: app.bundleIdentifier, version: $0.version)
        }
        let installedRecord = InstallCenter.shared.records.first {
            $0.bundleIdentifier == app.bundleIdentifier
                && $0.status == .installed
                && (selectedVersion == nil || $0.version == selectedVersion?.version)
        }
        return (item, installedRecord)
    }

    /// 根据下载任务与安装记录刷新安装区。全程无弹窗, 进度就地展示。
    private func refreshInstallSection() {
        let context = installContext()

        installButton.isEnabled = true
        statusLabel.isHidden = true
        progressView.isHidden = true

        var title: String
        var enabled = true

        if let item = context.item {
            progressView.progress = Float(item.progress)
            statusLabel.text = item.stateDescription
            switch item.state {
            case .waiting, .downloading:
                title = "暂停"
                progressView.isHidden = false
                statusLabel.isHidden = false
            case .validating:
                title = "校验中..."
                statusLabel.isHidden = false
                enabled = false
            case .installing:
                title = "安装中..."
                statusLabel.isHidden = false
                enabled = false
            case .cancelled:
                title = "继续下载"
                progressView.isHidden = false
                statusLabel.isHidden = false
            case .failed:
                title = item.installFailed ? "重试安装" : "重试下载"
                statusLabel.isHidden = false
            case .completed:
                if IDroidInstaller.isAvailable {
                    // 安装已完成: 按钮直接变为 "打开" (与 App Store 一致)
                    if let record = context.installedRecord {
                        title = "打开"
                        statusLabel.isHidden = false
                        statusLabel.text = "v\(record.version) 已安装"
                    } else {
                        title = "已安装"
                    }
                } else {
                    title = "分享安装"
                    statusLabel.isHidden = false
                    statusLabel.text = "已下载, 通过分享面板交给 iDroid 安装"
                }
            }
        } else if let record = context.installedRecord {
            title = "打开"
            statusLabel.isHidden = false
            statusLabel.text = "v\(record.version) 已安装"
        } else if app.versions.isEmpty {
            title = "该应用没有可用版本"
            enabled = false
        } else if let version = selectedVersion {
            title = "下载并安装 v\(version.version)"
        } else {
            title = "下载并安装"
        }

        installButton.configuration?.title = title
        installButton.isEnabled = enabled
    }

    // MARK: - 动作

    @objc private func versionTapped(_ sender: UIButton) {
        guard sender.tag < app.versions.count else { return }
        selectedVersion = app.versions[sender.tag]
        highlightSelectedVersion()
        refreshInstallSection()
    }

    /// 主按钮短按: 暂停 / 继续 / 重试 / 打开 / 发起下载 (不弹提示)。
    @objc private func installTapped() {
        guard let version = selectedVersion else { return }
        let context = installContext()

        if let item = context.item {
            switch item.state {
            case .waiting, .downloading, .validating:
                DownloadManager.shared.cancel(item)  // 短按暂停, 保留断点
            case .cancelled:
                DownloadManager.shared.retry(item)
            case .installing:
                break
            case .failed:
                if item.installFailed, IDroidInstaller.isAvailable {
                    DownloadManager.shared.retryInstall(item)
                } else {
                    DownloadManager.shared.retry(item)
                }
            case .completed:
                if IDroidInstaller.isAvailable {
                    openInstalledApp()
                } else if let record = item.recordID.flatMap({ InstallCenter.shared.record(with: $0) }) {
                    presentShareSheet(forIPAAt: record.ipaURL, record: record)
                }
            }
            return
        }

        // 已安装该版本: 直接打开
        if context.installedRecord != nil {
            openInstalledApp()
            return
        }

        // 未安装: 发起下载, 按钮就地转入进度状态, 不弹提示
        do {
            _ = try DownloadManager.shared.startDownload(app: app,
                                                         version: version,
                                                         sourceName: sourceName)
        } catch {
            showError(error)
        }
    }

    /// 主按钮长按: 停止下载并自动清理下载缓存 (断点数据 + 已下载 IPA)。
    @objc private func installLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let version = selectedVersion,
              let item = DownloadManager.shared.item(for: app.bundleIdentifier, version: version.version) else {
            return
        }
        switch item.state {
        case .waiting, .downloading, .validating, .cancelled, .failed:
            DownloadManager.shared.stopAndClean(item)
        case .installing, .completed:
            break  // 安装阶段不可取消; 已安装的在已下载页管理
        }
    }

    private func openInstalledApp() {
        if !AppOpener.open(bundleIdentifier: app.bundleIdentifier) {
            showInfo("无法直接打开应用, 请在主屏幕点击图标启动")
        }
    }
}
