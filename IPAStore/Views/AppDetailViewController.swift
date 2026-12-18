import UIKit

/// 应用详情: 头部信息、版本选择、简介、下载并安装。
final class AppDetailViewController: UIViewController {

    private let app: StoreApp
    private let sourceName: String
    private var selectedVersion: AppVersion?
    private var versionButtons: [UIButton] = []

    private let scrollView = UIScrollView()
    private let contentStackView = UIStackView()
    private let installButton = UIButton(type: .system)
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
        setupInstallButton()
        setupDescription()
        setupVersionSection()
        loadIcon()
        updateInstallButtonTitle()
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

    private func setupInstallButton() {
        var configuration = UIButton.Configuration.filled()
        configuration.title = "下载并安装"
        configuration.background.cornerRadius = 12
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        installButton.configuration = configuration
        installButton.addTarget(self, action: #selector(installTapped), for: .touchUpInside)
        contentStackView.addArrangedSubview(installButton)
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
            let button = UIButton(type: .system)
            button.setTitle(versionSummary(version), for: .normal)
            button.titleLabel?.numberOfLines = 0
            button.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
            button.titleLabel?.adjustsFontSizeToFitWidth = false
            button.contentHorizontalAlignment = .leading
            button.contentEdgeInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
            button.backgroundColor = .secondarySystemFill
            button.layer.cornerRadius = 10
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
            button.backgroundColor = index == selectedIndex ? .tintColor.withAlphaComponent(0.18) : .secondarySystemFill
        }
    }

    private func updateInstallButtonTitle() {
        if let version = selectedVersion {
            installButton.configuration?.title = "下载并安装 v\(version.version)"
            installButton.isEnabled = true
        } else {
            installButton.configuration?.title = "该应用没有可用版本"
            installButton.isEnabled = false
        }
    }

    private func loadIcon() {
        Task { [weak self] in
            guard let self else { return }
            let image = await AsyncImageLoader.shared.loadImage(from: self.app.iconURL)
            self.iconImageView.image = image ?? UIImage(systemName: "square.grid.2x2")
        }
    }

    // MARK: - 动作

    @objc private func versionTapped(_ sender: UIButton) {
        guard sender.tag < app.versions.count else { return }
        selectedVersion = app.versions[sender.tag]
        highlightSelectedVersion()
        updateInstallButtonTitle()
    }

    @objc private func installTapped() {
        guard let version = selectedVersion else { return }
        do {
            let item = try DownloadManager.shared.startDownload(app: app,
                                                                version: version,
                                                                sourceName: sourceName)
            showInfo("已开始下载 \(item.appName) v\(item.version)\n进度和安装入口见下方安装页")
        } catch {
            showError(error)
        }
    }
}
