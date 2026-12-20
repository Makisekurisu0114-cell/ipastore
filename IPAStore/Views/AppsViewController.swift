import UIKit

/// 某个订阅源内的应用列表 (支持实时搜索过滤)。
final class AppsViewController: UIViewController {

    /// 订阅源地址, 界面出现时以地址在 SourceStore 中取最新数据, 避免快照过期。
    private let sourceURL: URL
    private let sourceName: String

    private var allIndexedApps: [SourceStore.IndexedApp] = []
    private var displayedApps: [SourceStore.IndexedApp] = []
    private var totalMatchCount = 0
    private var activeQuery = ""
    private var searchTask: Task<Void, Never>?
    private var iconLoadTasks: [IndexPath: Task<Void, Never>] = [:]

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let searchController = UISearchController(searchResultsController: nil)

    private let emptyLabel: UILabel = {
        let label = UILabel()
        label.text = "该订阅源暂无应用, 或尚未完成抓取\n可回到订阅源页下拉刷新"
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.isHidden = true
        return label
    }()

    init(source: SourceStore.StoredSource) {
        self.sourceURL = source.url
        self.sourceName = source.name
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 Storyboard/XIB 初始化")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        setupSearchController()
        setupTableView()
        setupEmptyLabel()
        reloadFromStore()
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
        searchController.searchBar.placeholder = "搜索应用名称、包名或开发者"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    private func setupTableView() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(AppCell.self, forCellReuseIdentifier: AppCell.reuseIdentifier)
        tableView.rowHeight = 68
        tableView.keyboardDismissMode = .onDrag
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)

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

    // MARK: - 数据与搜索

    private func reloadFromStore() {
        guard let stored = SourceStore.shared.source(with: sourceURL) else {
            // 订阅源已被移除, 返回上一页。
            navigationController?.popViewController(animated: true)
            return
        }
        title = stored.name
        allIndexedApps = SourceStore.shared.indexedApps(for: stored)
        applyFilter(query: searchController.searchBar.text ?? "", debounce: false)
    }

    private func applyFilter(query: String, debounce: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()

        if trimmed.isEmpty {
            cancelAllIconTasks()
            activeQuery = ""
            displayedApps = allIndexedApps
            totalMatchCount = allIndexedApps.count
            updateEmptyState()
            tableView.reloadData()
            return
        }

        let snapshot = allIndexedApps
        searchTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                SourceStore.filter(items: snapshot, query: trimmed, limit: 500)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.cancelAllIconTasks()
            self.activeQuery = trimmed
            self.displayedApps = result.matches
            self.totalMatchCount = result.totalCount
            self.updateEmptyState()
            self.tableView.reloadData()
        }
    }

    private func updateEmptyState() {
        if allIndexedApps.isEmpty {
            emptyLabel.text = "该订阅源暂无应用, 或尚未完成抓取\n可回到订阅源页下拉刷新"
            emptyLabel.isHidden = false
            tableView.isHidden = true
        } else if displayedApps.isEmpty {
            emptyLabel.text = "未找到匹配“\(activeQuery)”的应用"
            emptyLabel.isHidden = false
            tableView.isHidden = true
        } else {
            emptyLabel.isHidden = true
            tableView.isHidden = false
        }
    }

    private func cancelAllIconTasks() {
        for task in iconLoadTasks.values {
            task.cancel()
        }
        iconLoadTasks.removeAll()
    }
}

// MARK: - UISearchResultsUpdating

extension AppsViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        applyFilter(query: searchController.searchBar.text ?? "", debounce: true)
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension AppsViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        displayedApps.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard !displayedApps.isEmpty else { return nil }
        if activeQuery.isEmpty {
            return "共 \(allIndexedApps.count) 个应用"
        }
        if totalMatchCount > displayedApps.count {
            return "找到 \(totalMatchCount) 个结果（显示前 \(displayedApps.count) 个）"
        }
        return "找到 \(totalMatchCount) 个结果"
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: AppCell.reuseIdentifier,
                                                 for: indexPath) as! AppCell
        let app = displayedApps[indexPath.row].app

        cell.nameLabel.text = app.name
        let details = [app.developerName, app.subtitle].compactMap { $0 }.filter { !$0.isEmpty }
        cell.detailLabel.text = details.isEmpty ? app.bundleIdentifier : details.joined(separator: " · ")

        // 异步加载图标; 行复用时先取消旧任务, 回填前校验单元格仍对应当前行。
        iconLoadTasks[indexPath]?.cancel()
        let iconURL = app.iconURL
        iconLoadTasks[indexPath] = Task { [weak self, weak cell] in
            let image = await AsyncImageLoader.shared.loadImage(from: iconURL)
            guard !Task.isCancelled, let self, let cell else { return }
            self.iconLoadTasks[indexPath] = nil
            if self.tableView.cellForRow(at: indexPath) === cell {
                cell.setIcon(image)
            }
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = displayedApps[indexPath.row]
        let detailViewController = AppDetailViewController(app: item.app, sourceName: sourceName)
        navigationController?.pushViewController(detailViewController, animated: true)
    }
}
