import UIKit

/// 应用列表单元格: 图标 + 名称 + 副标题。
final class AppCell: UITableViewCell {

    static let reuseIdentifier = "AppCell"

    let iconImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 10
        imageView.tintColor = .tertiaryLabel
        return imageView
    }()

    let nameLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .headline)
        return label
    }()

    let detailLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        label.numberOfLines = 1
        return label
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupLayout()
        setPlaceholderIcon()
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 Storyboard/XIB 初始化")
    }

    private func setupLayout() {
        accessoryType = .disclosureIndicator

        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(iconImageView)
        contentView.addSubview(nameLabel)
        contentView.addSubview(detailLabel)

        NSLayoutConstraint.activate([
            iconImageView.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            iconImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 48),
            iconImageView.heightAnchor.constraint(equalToConstant: 48),

            nameLabel.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 12),
            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),

            detailLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            detailLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            detailLabel.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor)
        ])
    }

    func setPlaceholderIcon() {
        iconImageView.image = UIImage(systemName: "square.grid.2x2")
    }

    func setIcon(_ image: UIImage?) {
        if let image {
            iconImageView.image = image
        } else {
            setPlaceholderIcon()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        nameLabel.text = nil
        detailLabel.text = nil
        setPlaceholderIcon()
    }
}

/// 下载/安装列表单元格: 名称 + 状态 + 进度条 + 操作按钮。
final class DownloadCell: UITableViewCell {

    static let reuseIdentifier = "DownloadCell"

    let nameLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .headline)
        label.numberOfLines = 1
        return label
    }()

    let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        label.numberOfLines = 2
        return label
    }()

    let progressView: UIProgressView = {
        let progress = UIProgressView(progressViewStyle: .bar)
        progress.isHidden = true
        return progress
    }()

    private let actionButton: UIButton = {
        let button = UIButton(type: .system)
        button.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        return button
    }()

    var onAction: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupLayout()
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 Storyboard/XIB 初始化")
    }

    private func setupLayout() {
        selectionStyle = .none

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        progressView.translatesAutoresizingMaskIntoConstraints = false
        actionButton.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(nameLabel)
        contentView.addSubview(statusLabel)
        contentView.addSubview(progressView)
        contentView.addSubview(actionButton)

        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            nameLabel.trailingAnchor.constraint(equalTo: actionButton.leadingAnchor, constant: -8),

            statusLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            statusLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            statusLabel.trailingAnchor.constraint(equalTo: actionButton.leadingAnchor, constant: -8),

            progressView.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: statusLabel.trailingAnchor),
            progressView.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 6),
            progressView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),

            actionButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            actionButton.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            actionButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
        ])

        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
    }

    @objc private func actionTapped() {
        onAction?()
    }

    /// 配置单元格。progress 传 nil 时隐藏进度条, actionTitle 传 nil 时隐藏按钮。
    func configure(title: String,
                   status: String,
                   progress: Double?,
                   actionTitle: String?,
                   actionEnabled: Bool = true) {
        nameLabel.text = title
        statusLabel.text = status
        if let progress {
            progressView.isHidden = false
            progressView.progress = Float(progress)
        } else {
            progressView.isHidden = true
        }
        if let actionTitle {
            actionButton.isHidden = false
            actionButton.setTitle(actionTitle, for: .normal)
            actionButton.isEnabled = actionEnabled
        } else {
            actionButton.isHidden = true
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onAction = nil
        nameLabel.text = nil
        statusLabel.text = nil
        progressView.isHidden = true
        progressView.progress = 0
        actionButton.isHidden = true
    }
}
