import UIKit

/// 订阅源列表: 应用第一屏。
/// 支持添加/移除订阅源、整体刷新、进入源内应用列表，并支持跨全部订阅源全局搜索。
final class SourcesViewController: UIViewController {

    private var sources: [SourceStore.StoredSource] = []
    private var searchResults: [SourceStore.IndexedApp] = []
    private var totalSearchMatches = 0
    private var activeQuery = ""
    private var searchTask: Task<Void, Never>?
    private var iconLoadTasks: [IndexPath: Task<Void, Never>] = [:]

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let searchController = UISearchController(searchResultsController: nil)

    private var isShowingSearchResults: Bool {
        !activeQuery.isEmpty
    }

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
        setupSearchController()
        setupTableView()
        setupEmptyLabel()
        seedDefaultSourceIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadFromStore()
    }

    // MARK: - 界面搭建

    private func setupSearchController() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        searchController.searchBar.placeholder = "搜索全部订阅源中的应用"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    private func setupTableView() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "SourceCell")
        tableView.register(AppCell.self, forCellReuseIdentifier: AppCell.reuseIdentifier)
        tableView.keyboardDismissMode = .onDrag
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

    // MARK: - 数据与全局搜索

    private func reloadFromStore() {
        sources = SourceStore.shared.sources
        let text = searchController.searchBar.text ?? ""
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            performGlobalSearch(query: text, debounce: false)
        } else {
            activeQuery = ""
            searchResults = []
            totalSearchMatches = 0
            cancelAllIconTasks()
            updateEmptyState()
            tableView.reloadData()
        }
    }

    private func performGlobalSearch(query: String, debounce: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()

        if trimmed.isEmpty {
            cancelAllIconTasks()
            activeQuery = ""
            searchResults = []
            totalSearchMatches = 0
            updateEmptyState()
            tableView.reloadData()
            return
        }

        let sourcesSnapshot = sources
        searchTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                let allItems = SourceStore.shared.allIndexedApps(snapshot: sourcesSnapshot)
                return SourceStore.filter(items: allItems, query: trimmed, limit: 500)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.cancelAllIconTasks()
            self.activeQuery = trimmed
            self.searchResults = result.matches
            self.totalSearchMatches = result.totalCount
            self.updateEmptyState()
            self.tableView.reloadData()
        }
    }

    private func updateEmptyState() {
        if isShowingSearchResults {
            if sources.isEmpty {
                emptyLabel.text = "还没有订阅源\n点击右上角 + 添加 AltStore 格式订阅源"
                emptyLabel.isHidden = false
                tableView.isHidden = true
            } else if searchResults.isEmpty {
                emptyLabel.text = "在全部订阅源中未找到匹配“\(activeQuery)”的应用"
                emptyLabel.isHidden = false
                tableView.isHidden = true
            } else {
                emptyLabel.isHidden = true
                tableView.isHidden = false
            }
        } else {
            emptyLabel.text = "还没有订阅源\n点击右上角 + 添加 AltStore 格式订阅源"
            emptyLabel.isHidden = !sources.isEmpty
            tableView.isHidden = sources.isEmpty
        }
    }

    private func cancelAllIconTasks() {
        for task in iconLoadTasks.values {
            task.cancel()
        }
        iconLoadTasks.removeAll()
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

// MARK: - UISearchResultsUpdating

extension SourcesViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        performGlobalSearch(query: searchController.searchBar.text ?? "", debounce: true)
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension SourcesViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        isShowingSearchResults ? searchResults.count : sources.count
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        isShowingSearchResults ? 68 : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard isShowingSearchResults, !searchResults.isEmpty else { return nil }
        if totalSearchMatches > searchResults.count {
            return "全局搜索到 \(totalSearchMatches) 个结果（显示前 \(searchResults.count) 个）"
        }
        return "全局搜索到 \(totalSearchMatches) 个结果"
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if isShowingSearchResults {
            let cell = tableView.dequeueReusableCell(withIdentifier: AppCell.reuseIdentifier,
                                                     for: indexPath) as! AppCell
            let item = searchResults[indexPath.row]
            let app = item.app
            cell.nameLabel.text = app.name
            let extra = app.developerName?.isEmpty == false ? app.developerName! : app.bundleIdentifier
            cell.detailLabel.text = "\(item.sourceName) · \(extra)"

            iconLoadTasks[indexPath]?.cancel()
            let iconURL = app.iconURL
            iconLoadTasks[indexPath] = Task { [weak self, weak cell] in
                let image = await AsyncImageLoader.shared.loadImage(from: iconURL)
                guard !Task.isCancelled, let self, let cell else { return }
                self.iconLoadTasks[indexPath] = nil
                if self.isShowingSearchResults, self.tableView.cellForRow(at: indexPath) === cell {
                    cell.setIcon(image)
                }
            }
            return cell
        }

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
        if isShowingSearchResults {
            let item = searchResults[indexPath.row]
            let detailViewController = AppDetailViewController(app: item.app, sourceName: item.sourceName)
            navigationController?.pushViewController(detailViewController, animated: true)
            return
        }
        let source = sources[indexPath.row]
        let appsViewController = AppsViewController(source: source)
        navigationController?.pushViewController(appsViewController, animated: true)
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        !isShowingSearchResults
    }

    func tableView(_ tableView: UITableView,
                   commit editingStyle: UITableViewCell.EditingStyle,
                   forRowAt indexPath: IndexPath) {
        guard !isShowingSearchResults else { return }
        if editingStyle == .delete {
            confirmRemoveSource(at: indexPath)
        }
    }

    func tableView(_ tableView: UITableView,
                   titleForDeleteConfirmationButtonForRowAt indexPath: IndexPath) -> String? {
        "移除"
    }
}
