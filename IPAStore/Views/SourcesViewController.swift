import UIKit

/// 订阅源列表: 应用第一屏。
/// 支持添加/移除订阅源、整体刷新、进入源内应用列表。
final class SourcesViewController: UIViewController {

    private var sources: [SourceStore.StoredSource] = []

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    private let emptyLabel: UILabel = {
        let label = UILabel()
        label.text = "还没有订阅源\n点击右上角 + 添加 AltStore 格式订阅源"
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.isHidden = true
        return label
    }()

    private var isRefreshingAll = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "订阅源"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add,
            target: self,
            action: #selector(addSourceTapped)
        )
        setupTableView()
        setupEmptyLabel()
        seedDefaultSourceIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadFromStore()
    }

    // MARK: - 界面搭建

    private func setupTableView() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "SourceCell")
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)

        let refreshControl = UIRefreshControl()
        refreshControl.addTarget(self, action: #selector(refreshControlChanged), for: .valueChanged)
        tableView.refreshControl = refreshControl

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupEmptyLabel() {
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])
    }

    // MARK: - 数据

    private func reloadFromStore() {
        sources = SourceStore.shared.sources
        emptyLabel.isHidden = !sources.isEmpty
        tableView.isHidden = sources.isEmpty
        tableView.reloadData()
    }

    /// 首次启动时自动添加 AltStore 官方订阅源, 失败则等待用户手动添加。
    private func seedDefaultSourceIfNeeded() {
        guard SourceStore.shared.sources.isEmpty,
              !UserDefaults.standard.bool(forKey: "IPAStore.seedDefaultSourceDone") else { return }
        Task { [weak self] in
            do {
                _ = try await SourceStore.shared.addSource(urlString: SourceStore.defaultSourceURLString)
                UserDefaults.standard.set(true, forKey: "IPAStore.seedDefaultSourceDone")
                self?.reloadFromStore()
            } catch {
                // 静默失败: 网络不可用时下次启动重试。
            }
        }
    }

    // MARK: - 动作

    @objc private func addSourceTapped() {
        let alert = UIAlertController(title: "添加订阅源",
                                      message: "输入 AltStore 格式订阅源的 URL",
                                      preferredStyle: .alert)
        alert.addTextField { textField in
            textField.placeholder = "https://example.com/apps.json"
            textField.keyboardType = .URL
            textField.autocorrectionType = .no
            textField.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "添加", style: .default) { [weak self] _ in
            let text = alert.textFields?.first?.text ?? ""
            self?.addSource(urlString: text)
        })
        present(alert, animated: true)
    }

    private func addSource(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        navigationItem.rightBarButtonItem?.isEnabled = false
        Task { [weak self] in
            defer { self?.navigationItem.rightBarButtonItem?.isEnabled = true }
            do {
                let stored = try await SourceStore.shared.addSource(urlString: trimmed)
                self?.reloadFromStore()
                self?.showInfo("已添加订阅源 \(stored.name)")
            } catch {
                self?.showError(error)
            }
        }
    }

    @objc private func refreshControlChanged() {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        Task { [weak self] in
            await SourceStore.shared.refreshAll()
            self?.isRefreshingAll = false
            self?.tableView.refreshControl?.endRefreshing()
            self?.reloadFromStore()
        }
    }

    private func confirmRemoveSource(at indexPath: IndexPath) {
        let source = sources[indexPath.row]
        let alert = UIAlertController(title: "移除订阅源",
                                      message: "确定移除 \(source.name) 吗? 只移除订阅, 不影响已下载的 IPA。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "移除", style: .destructive) { [weak self] _ in
            SourceStore.shared.removeSource(url: source.url)
            self?.reloadFromStore()
        })
        present(alert, animated: true)
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension SourcesViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sources.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "SourceCell", for: indexPath)
        let source = sources[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = source.name
        content.textProperties.lineBreakMode = .byTruncatingTail
        content.secondaryText = "\(SourceStore.shared.appCount(for: source)) 个应用 · \(source.url.host ?? source.url.absoluteString)"
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let source = sources[indexPath.row]
        let appsViewController = AppsViewController(source: source)
        navigationController?.pushViewController(appsViewController, animated: true)
    }

    func tableView(_ tableView: UITableView,
                   commit editingStyle: UITableViewCell.EditingStyle,
                   forRowAt indexPath: IndexPath) {
        if editingStyle == .delete {
            confirmRemoveSource(at: indexPath)
        }
    }

    func tableView(_ tableView: UITableView,
                   titleForDeleteConfirmationButtonForRowAt indexPath: IndexPath) -> String? {
        "移除"
    }
}
