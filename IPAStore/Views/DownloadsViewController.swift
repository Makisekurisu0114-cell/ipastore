import UIKit

/// 已下载管理页: 单一列表, 每个应用只显示一条记录。
///
/// 数据来自两处, 按应用 (bundle ID) 合并:
/// - DownloadManager 的活跃任务 (下载中/校验/安装中/失败/取消);
/// - InstallCenter 的持久登记 (已安装/安装失败/待分享)。
/// 任务下载完成自动归档为登记记录, 归档后任务与登记合并为一行,
/// 不会出现同一应用的两条记录。状态变化通过 NotificationCenter 实时
/// 送达本页 (页面生命周期内始终订阅), 无需切换页面刷新。
final class DownloadsViewController: UIViewController {

    /// 一行 = 一个应用的当前状态。item 与 record 至少有一个;
    /// 两者同时存在时以 item 的实时状态为准, record 提供重装/删除入口。
    private struct Row {
        let item: DownloadItem?
        let record: IPARecord?
    }

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let emptyView = UIView()
    private var rows: [Row] = []
    private var observerTokens: [NSObjectProtocol] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "已下载"
        view.backgroundColor = .systemGroupedBackground
        setupTableView()
        setupEmptyState()
        registerForChangeNotifications()
        refresh()
    }

    deinit {
        observerTokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: - 界面搭建

    private func setupTableView() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(DownloadCell.self, forCellReuseIdentifier: DownloadCell.reuseIdentifier)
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

    private func setupEmptyState() {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = "还没有下载记录\n\n在\"订阅源\"页选择应用, 点击\"下载并安装\"\n即可开始, 进度会实时显示在这里"
        emptyView.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: emptyView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: emptyView.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: emptyView.leadingAnchor, constant: 32),
            label.trailingAnchor.constraint(lessThanOrEqualTo: emptyView.trailingAnchor, constant: -32)
        ])
    }

    // MARK: - 状态订阅与行构建

    /// 订阅下载与登记两条数据线的变化通知, 页面存活期间始终生效。
    private func registerForChangeNotifications() {
        let center = NotificationCenter.default
        observerTokens.append(center.addObserver(
            forName: DownloadManager.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refresh()
        })
        observerTokens.append(center.addObserver(
            forName: InstallCenter.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refresh()
        })
    }

    private func refresh() {
        rebuildRows()
        tableView.reloadData()
        tableView.backgroundView = rows.isEmpty ? emptyView : nil
        autoShareCompletedDownload()
    }

    /// 合并活跃任务与登记记录, 按应用 (bundle ID) 去重:
    /// 1. 每个活跃任务一行, 优先取任务自己关联的登记, 否则按 bundle ID 匹配;
    /// 2. 已被任务关联 (或同名应用仍有活跃任务) 的登记不再单独成行;
    /// 3. 剩余登记 (历史安装/重装/待分享) 各自成行。
    private func rebuildRows() {
        let items = DownloadManager.shared.items
        let records = InstallCenter.shared.records
        var result: [Row] = []
        var consumed = Set<UUID>()

        for item in items {
            var record: IPARecord?
            if let recordID = item.recordID, let linked = InstallCenter.shared.record(with: recordID) {
                record = linked
            } else {
                record = records.first { $0.bundleIdentifier == item.bundleIdentifier }
            }
            if let record {
                consumed.insert(record.id)
            }
            result.append(Row(item: item, record: record))
        }

        for record in records where !consumed.contains(record.id) {
            // 该应用还有活跃任务时, 登记状态由任务行统一展示, 不重复成行
            if items.contains(where: { $0.bundleIdentifier == record.bundleIdentifier }) {
                continue
            }
            result.append(Row(item: nil, record: record))
        }

        rows = result
    }

    // MARK: - 分享安装 (普通 iOS 环境的回退路径)

    /// 调起系统分享面板, 把 IPA 交给用户选择的接收方 (iDroid / iDroid 助手)。
    private func shareIPA(at url: URL, record: IPARecord) {
        presentShareSheet(forIPAAt: url, record: record)
    }

    /// 仅在非 iDroid 环境 (无收件箱) 下, 下载完成后自动弹出分享面板引导交给 iDroid。
    private func autoShareCompletedDownload() {
        guard !IDroidInstaller.isAvailable else { return }
        guard view.window != nil, presentedViewController == nil else { return }
        guard let item = DownloadManager.shared.items.first(where: {
            $0.state == .completed && !$0.autoShareAttempted && $0.localURL != nil
        }) else { return }
        item.autoShareAttempted = true
        if let url = item.localURL,
           let record = item.recordID.flatMap({ InstallCenter.shared.record(with: $0) }) {
            shareIPA(at: url, record: record)
        }
    }

    // MARK: - 行状态与动作

    private func rowTitle(_ row: Row) -> String {
        if let item = row.item {
            return "\(item.appName) v\(item.version)"
        }
        if let record = row.record {
            return "\(record.appName) v\(record.version)"
        }
        return ""
    }

    private func rowStatus(_ row: Row) -> String {
        if let item = row.item {
            // 任务已完成且已有登记: 展示登记状态 (已安装/待分享) 更直观
            if item.state == .completed, let record = row.record {
                return recordStatusDescription(record)
            }
            return item.stateDescription
        }
        if let record = row.record {
            return recordStatusDescription(record)
        }
        return ""
    }

    private func rowProgress(_ row: Row) -> Double? {
        guard let item = row.item, item.state == .downloading else { return nil }
        return item.progress
    }

    private func actionTitle(for row: Row) -> String? {
        if let item = row.item {
            switch item.state {
            case .waiting, .downloading, .validating:
                return "暂停"
            case .cancelled:
                return "继续"
            case .failed:
                return item.installFailed && IDroidInstaller.isAvailable ? "重试安装" : "重试"
            case .installing, .completed:
                return nil
            }
        }
        guard let record = row.record else { return nil }
        switch record.status {
        case .ready, .shared:
            return "分享安装"
        case .failed:
            return IDroidInstaller.isAvailable ? "重试安装" : "分享安装"
        case .installing, .installed:
            return nil
        }
    }

    private func handleRowAction(_ row: Row) {
        if let item = row.item {
            switch item.state {
            case .waiting, .downloading, .validating:
                DownloadManager.shared.cancel(item)
            case .cancelled:
                DownloadManager.shared.retry(item)
            case .installing, .completed:
                break
            case .failed:
                if item.installFailed, IDroidInstaller.isAvailable {
                    DownloadManager.shared.retryInstall(item)
                } else {
                    DownloadManager.shared.retry(item)
                }
            }
            return
        }
        guard let record = row.record else { return }
        switch record.status {
        case .ready, .shared:
            shareIPA(at: record.ipaURL, record: record)
        case .failed:
            reinstall(record)
        case .installing, .installed:
            break
        }
    }

    /// 点击一条登记记录: 按状态给出处理 (重装/看失败原因/删除/分享)。
    private func handleRecordTap(_ record: IPARecord) {
        switch record.status {
        case .ready, .shared:
            shareIPA(at: record.ipaURL, record: record)
        case .installing:
            showInfo("安装中\n\(record.appName) v\(record.version)\n\(record.installDetail ?? "等待 iDroid 安装器")")
        case .installed:
            let alert = UIAlertController(
                title: record.appName,
                message: "v\(record.version) 已安装到 iDroid。\n可以重新安装 (覆盖), 或删除这条下载记录。",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "重新安装", style: .default) { [weak self] _ in
                self?.reinstall(record)
            })
            alert.addAction(UIAlertAction(title: "删除记录", style: .destructive) { _ in
                InstallCenter.shared.removeRecord(record)
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
        case .failed:
            let alert = UIAlertController(
                title: "安装失败",
                message: "\(record.appName) v\(record.version)\n\(record.installDetail ?? "未知原因")",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "重试", style: .default) { [weak self] _ in
                self?.reinstall(record)
            })
            alert.addAction(UIAlertAction(title: "删除记录", style: .destructive) { _ in
                InstallCenter.shared.removeRecord(record)
            })
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            present(alert, animated: true)
        }
    }

    /// 从已下载列表重新发起安装 (下载完成但安装失败/未安装的记录)。
    private func reinstall(_ record: IPARecord) {
        guard IDroidInstaller.isAvailable else {
            shareIPA(at: record.ipaURL, record: record)
            return
        }
        let started = IDroidInstaller.shared.install(record: record)
        if !started {
            InstallCenter.shared.markFailed(record, detail: "无法访问 iDroid 安装收件箱或 IPA 文件已丢失")
        }
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension DownloadsViewController: UITableViewDataSource, UITableViewDelegate {

    func numberOfSections(in tableView: UITableView) -> Int {
        1
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: DownloadCell.reuseIdentifier,
                                                 for: indexPath) as! DownloadCell
        let row = rows[indexPath.row]
        cell.configure(title: rowTitle(row),
                       status: rowStatus(row),
                       progress: rowProgress(row),
                       actionTitle: actionTitle(for: row))
        cell.onAction = { [weak self] in
            self?.handleRowAction(row)
        }
        return cell
    }

    private func recordStatusDescription(_ record: IPARecord) -> String {
        let origin = "来自 \(record.sourceName)"
        switch record.status {
        case .ready:
            return "待分享安装 · \(origin)"
        case .shared:
            return "已通过分享交给 iDroid · \(origin)"
        case .installing:
            return "安装中 (\(record.installDetail ?? "等待安装器")) · \(origin)"
        case .installed:
            return "已安装 · \(origin)"
        case .failed:
            return "安装失败: \(record.installDetail ?? "未知原因") · \(origin)"
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        // 任务行与登记行统一走登记弹窗 (重装/删除/看原因)
        let row = rows[indexPath.row]
        if let record = row.record {
            handleRecordTap(record)
        } else if let item = row.item, item.state == .failed {
            // 尚未归档的下载失败任务: 点按可查看失败原因
            showInfo("\(item.appName) v\(item.version)\n\(item.stateDescription)")
        }
    }

    func tableView(_ tableView: UITableView,
                   commit editingStyle: UITableViewCell.EditingStyle,
                   forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        let row = rows[indexPath.row]
        if let item = row.item {
            // 级联删除: 活跃任务 + 关联登记 + 本地 IPA 一次清干净
            DownloadManager.shared.remove(item)
        } else if let record = row.record {
            InstallCenter.shared.removeRecord(record)
        }
        refresh()
    }

    func tableView(_ tableView: UITableView,
                   titleForDeleteConfirmationButtonForRowAt indexPath: IndexPath) -> String? {
        "删除"
    }
}
