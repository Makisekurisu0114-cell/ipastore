import UIKit

/// 某个订阅源内的应用列表。
final class AppsViewController: UIViewController {

    /// 订阅源地址, 界面出现时以地址在 SourceStore 中取最新数据, 避免快照过期。
    private let sourceURL: URL
    private let sourceName: String

    private var apps: [StoreApp] = []
    private var iconLoadTasks: [IndexPath: Task<Void, Never>] = [:]

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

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
        setupTableView()
        setupEmptyLabel()
        reloadFromStore()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadFromStore()
    }

    // MARK: - 界面搭建

    private func setupTableView() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(AppCell.self, forCellReuseIdentifier: AppCell.reuseIdentifier)
        tableView.rowHeight = 68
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

    // MARK: - 数据

    private func reloadFromStore() {
        guard let stored = SourceStore.shared.source(with: sourceURL) else {
            // 订阅源已被移除, 返回上一页。
            navigationController?.popViewController(animated: true)
            return
        }
        title = stored.name
        apps = SourceStore.shared.apps(for: stored)
        emptyLabel.isHidden = !apps.isEmpty
        tableView.isHidden = apps.isEmpty
        tableView.reloadData()
    }

    private func cancelAllIconTasks() {
        for task in iconLoadTasks.values {
            task.cancel()
        }
        iconLoadTasks.removeAll()
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension AppsViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        apps.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: AppCell.reuseIdentifier,
                                                 for: indexPath) as! AppCell
        let app = apps[indexPath.row]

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
        let app = apps[indexPath.row]
        let detailViewController = AppDetailViewController(app: app, sourceName: sourceName)
        navigationController?.pushViewController(detailViewController, animated: true)
    }
}
