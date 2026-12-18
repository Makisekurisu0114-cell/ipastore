import UIKit

/// 下载与安装页。
/// 上半部分展示下载任务 (进度/失败/续传), 下半部分展示安装收件箱中等待交给
/// iDroid 安装的 IPA。安装动作通过系统分享面板完成: 用户把 IPA 分享给
/// iDroid (iDroid Assistant), iDroid 内置安装器完成解包安装, 全程无需签名。
final class DownloadsViewController: UIViewController {

    private enum Section: Int, CaseIterable {
        case downloads
        case records
    }

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "安装"
        view.backgroundColor = .systemGroupedBackground
        setupTableView()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        DownloadManager.shared.onUpdate = { [weak self] in
            self?.tableView.reloadData()
            self?.autoShareCompletedDownload()
        }
        tableView.reloadData()
        autoShareCompletedDownload()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        DownloadManager.shared.onUpdate = nil
    }

    // MARK: - 界面搭建

    private func setupTableView() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(DownloadCell.self, forCellReuseIdentifier: DownloadCell.reuseIdentifier)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "RecordCell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    // MARK: - 分享安装

    /// 调起系统分享面板, 把 IPA 交给用户选择的接收方 (iDroid / iDroid Assistant)。
    private func shareIPA(at url: URL, record: IPARecord?) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else {
            showError(DownloadError.invalidIPA("收件箱中找不到 IPA 文件, 可能已被删除, 请重新下载"))
            return
        }
        let activityViewController = UIActivityViewController(activityItems: [url],
                                                              applicationActivities: nil)
        activityViewController.popoverPresentationController?.sourceView = view
        activityViewController.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX,
                                                                                  y: view.bounds.midY,
                                                                                  width: 1,
                                                                                  height: 1)
        if let record {
            activityViewController.completionWithItemsHandler = { [weak self] _, completed, _, _ in
                if completed {
                    InstallCenter.shared.markShared(record)
                    self?.tableView.reloadData()
                }
            }
        }
        present(activityViewController, animated: true)
    }

    /// 下载完成且尚未分享过的 IPA: 当前页面可见时自动弹出分享面板, 引导交给 iDroid。
    private func autoShareCompletedDownload() {
        guard view.window != nil, presentedViewController == nil else { return }
        guard let item = DownloadManager.shared.items.first(where: {
            $0.state == .completed && !$0.autoShareAttempted && $0.localURL != nil
        }) else { return }
        item.autoShareAttempted = true
        if let url = item.localURL {
            let record = item.recordID.flatMap { id in
                InstallCenter.shared.records.first { $0.id == id }
            }
            shareIPA(at: url, record: record)
        }
    }

    // MARK: - 动作

    private func handleDownloadAction(_ item: DownloadItem) {
        switch item.state {
        case .waiting, .downloading, .validating:
            DownloadManager.shared.cancel(item)
        case .cancelled:
            DownloadManager.shared.retry(item)
        case .completed:
            if let url = item.localURL {
                let record = item.recordID.flatMap { id in
                    InstallCenter.shared.records.first { $0.id == id }
                }
                shareIPA(at: url, record: record)
            }
        case .failed:
            DownloadManager.shared.retry(item)
        }
    }

    private func actionTitle(for item: DownloadItem) -> (title: String, enabled: Bool)? {
        switch item.state {
        case .waiting, .downloading, .validating:
            return ("取消", true)
        case .cancelled:
            return ("续传", true)
        case .completed:
            return ("分享安装", true)
        case .failed:
            return ("重试", true)
        }
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension DownloadsViewController: UITableViewDataSource, UITableViewDelegate {

    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .downloads:
            return DownloadManager.shared.items.count
        case .records:
            return InstallCenter.shared.records.count
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .downloads:
            return DownloadManager.shared.items.isEmpty ? nil : "下载任务"
        case .records:
            return InstallCenter.shared.records.isEmpty ? nil : "安装收件箱 (待交给 iDroid)"
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section)! {
        case .downloads:
            let cell = tableView.dequeueReusableCell(withIdentifier: DownloadCell.reuseIdentifier,
                                                     for: indexPath) as! DownloadCell
            let item = DownloadManager.shared.items[indexPath.row]
            let action = actionTitle(for: item)
            cell.configure(title: "\(item.appName) v\(item.version)",
                           status: item.stateDescription,
                           progress: item.state == .downloading ? item.progress : nil,
                           actionTitle: action?.title)
            cell.onAction = { [weak self] in
                self?.handleDownloadAction(item)
            }
            return cell

        case .records:
            let cell = tableView.dequeueReusableCell(withIdentifier: "RecordCell", for: indexPath)
            let record = InstallCenter.shared.records[indexPath.row]
            var content = cell.defaultContentConfiguration()
            content.text = "\(record.appName) v\(record.version)"
            content.secondaryText = record.status == .ready
                ? "已就绪 · 来自 \(record.sourceName)"
                : "已分享 · 来自 \(record.sourceName)"
            content.secondaryTextProperties.color = .secondaryLabel
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section)! {
        case .downloads:
            break
        case .records:
            let record = InstallCenter.shared.records[indexPath.row]
            shareIPA(at: record.ipaURL, record: record)
        }
    }

    func tableView(_ tableView: UITableView,
                   commit editingStyle: UITableViewCell.EditingStyle,
                   forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        switch Section(rawValue: indexPath.section)! {
        case .downloads:
            let item = DownloadManager.shared.items[indexPath.row]
            DownloadManager.shared.remove(item)
        case .records:
            let record = InstallCenter.shared.records[indexPath.row]
            InstallCenter.shared.removeRecord(record)
            tableView.reloadData()
        }
    }

    func tableView(_ tableView: UITableView,
                   titleForDeleteConfirmationButtonForRowAt indexPath: IndexPath) -> String? {
        "删除"
    }
}
