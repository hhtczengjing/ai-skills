import UIKit

/// 多源插件聚合浏览页。搜索和来源筛选都只在本地进行。
final class MarketplaceViewController: UITableViewController, UISearchResultsUpdating {

    /// 更新覆盖了已启用脚本时，通知设置页重新注入并 reload WebView。
    var onScriptsChanged: (() -> Void)?

    private var items: [MarketplaceItem] = []
    private var visibleItems: [MarketplaceItem] = []
    private var sourceSnapshots: [MarketplaceSourceSnapshot] = []
    private var sourceFilterID: String?
    private var didAutoRefresh = false
    /// 从来源页进入时只展示该本地来源；nil 保留全部来源的聚合浏览。
    private let sourceID: UUID?

    private lazy var searchController: UISearchController = {
        let controller = UISearchController(searchResultsController: nil)
        controller.searchResultsUpdater = self
        controller.obscuresBackgroundDuringPresentation = false
        controller.searchBar.placeholder = "搜索名称、作者或描述"
        return controller
    }()

    private lazy var filterButton: UIBarButtonItem = {
        UIBarButtonItem(
            image: UIImage(systemName: "line.3.horizontal.decrease.circle"),
            style: .plain,
            target: nil,
            action: nil
        )
    }()

    private lazy var emptyLabel: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
        label.font = .systemFont(ofSize: 15)
        return label
    }()

    private lazy var emptyButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("添加来源", for: .normal)
        button.addTarget(self, action: #selector(openSources), for: .touchUpInside)
        return button
    }()

    private lazy var emptyBackground: UIView = {
        let container = UIView()
        let stack = UIStackView(arrangedSubviews: [emptyLabel, emptyButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -32)
        ])
        return container
    }()

    init(sourceID: UUID? = nil) {
        self.sourceID = sourceID
        super.init(style: .insetGrouped)
        title = sourceID == nil ? "脚本市场" : "插件列表"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "脚本市场"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        if sourceID == nil {
            let sourcesButton = UIBarButtonItem(
                title: "来源",
                style: .plain,
                target: self,
                action: #selector(openSources)
            )
            navigationItem.rightBarButtonItems = [sourcesButton, filterButton]
        }

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "marketplace-cell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 72

        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(refreshManually), for: .valueChanged)
        refreshControl = refresh

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(marketplaceDidChange),
            name: .marketplaceDidChange,
            object: nil
        )
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didAutoRefresh else { return }
        didAutoRefresh = true
        refreshIfNeeded()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func marketplaceDidChange() {
        reload()
    }

    private func reload() {
        sourceSnapshots = MarketplaceStore.shared.sourceSnapshots()
        if let sourceID {
            if let snapshot = sourceSnapshots.first(where: { $0.source.id == sourceID }) {
                sourceFilterID = snapshot.source.manifestID
                title = snapshot.source.name
            } else {
                sourceFilterID = "__missing_source__"
                title = "插件列表"
            }
        }
        do {
            items = try MarketplaceStore.shared.allItems()
        } catch {
            items = []
            presentError(error)
        }
        rebuildFilterMenu()
        applyFilterAndSort()
        updateEmptyState()
        updateSourceWarning()
        tableView.reloadData()
    }

    private func rebuildFilterMenu() {
        let allAction = UIAction(title: "全部来源", state: sourceFilterID == nil ? .on : .off) {
            [weak self] _ in
            self?.sourceFilterID = nil
            self?.reload()
        }
        var actions = [allAction]
        for snapshot in sourceSnapshots {
            let id = snapshot.source.manifestID
            let action = UIAction(
                title: snapshot.source.name,
                state: self.sourceFilterID == id ? .on : .off
            ) { [weak self] _ in
                self?.sourceFilterID = id
                self?.reload()
            }
            actions.append(action)
        }
        filterButton.menu = UIMenu(title: "按来源筛选", children: actions)
    }

    private func applyFilterAndSort() {
        var result = items
        if let sourceFilterID {
            result = result.filter { $0.source.manifestID == sourceFilterID }
        }
        let query = searchController.searchBar.text?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !query.isEmpty {
            result = result.filter { item in
                [
                    item.plugin.name,
                    item.plugin.description,
                    item.plugin.author,
                    item.plugin.id,
                    item.source.name
                ].compactMap { $0 }.contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
            }
        }
        result.sort { lhs, rhs in
            let lhsUpdate = lhs.state.hasNormalUpdate ? 0 : 1
            let rhsUpdate = rhs.state.hasNormalUpdate ? 0 : 1
            if lhsUpdate != rhsUpdate { return lhsUpdate < rhsUpdate }
            return lhs.plugin.name.localizedStandardCompare(rhs.plugin.name) == .orderedAscending
        }
        visibleItems = result
    }

    private func updateEmptyState() {
        if !visibleItems.isEmpty {
            tableView.backgroundView = nil
            return
        }

        if sourceID != nil {
            emptyLabel.text = "该来源暂无可显示的插件\n可下拉刷新重试"
            emptyButton.isHidden = true
        } else if sourceSnapshots.isEmpty {
            emptyLabel.text = "尚未添加插件来源"
            emptyButton.isHidden = false
        } else if items.isEmpty {
            emptyLabel.text = "暂无可显示的插件\n可在「来源」中检查刷新状态"
            emptyButton.isHidden = true
        } else {
            emptyLabel.text = "没有匹配的插件"
            emptyButton.isHidden = true
        }
        tableView.backgroundView = emptyBackground
    }

    private func updateSourceWarning() {
        let snapshots = sourceID == nil
            ? sourceSnapshots
            : sourceSnapshots.filter { $0.source.id == sourceID }
        let hasError = snapshots.contains { $0.source.lastError != nil }
        navigationItem.prompt = hasError ? "来源刷新失败，正在显示缓存" : nil
    }

    private func refreshIfNeeded() {
        let snapshots = sourceID == nil
            ? sourceSnapshots
            : sourceSnapshots.filter { $0.source.id == sourceID }
        let stale = snapshots.contains { snapshot in
            guard let lastSuccess = snapshot.source.lastSuccessfulAt else { return true }
            return Date().timeIntervalSince(lastSuccess) > 30 * 60
        }
        guard stale else { return }
        if let sourceID {
            MarketplaceStore.shared.refresh(sourceID: sourceID, force: false) { [weak self] _ in
                self?.reload()
            }
        } else {
            MarketplaceStore.shared.refreshAll(force: false) { [weak self] in
                self?.reload()
            }
        }
    }

    @objc private func refreshManually() {
        let completion = { [weak self] in
            self?.refreshControl?.endRefreshing()
            self?.reload()
        }
        if let sourceID {
            MarketplaceStore.shared.refresh(sourceID: sourceID, force: true) { _ in
                completion()
            }
        } else {
            MarketplaceStore.shared.refreshAll(force: true) {
                completion()
            }
        }
    }

    @objc private func openSources() {
        let sources = MarketplaceSourcesViewController()
        navigationController?.pushViewController(sources, animated: true)
    }

    private func presentError(_ error: Error) {
        guard viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(
            title: "无法读取已安装脚本",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }

    // MARK: - UITableViewDataSource / Delegate

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        visibleItems.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "marketplace-cell", for: indexPath)
        let item = visibleItems[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.text = item.plugin.name
        config.textProperties.numberOfLines = 1

        let description = item.plugin.description ?? "暂无简介"
        config.secondaryText = """
        \(item.source.name) · v\(item.plugin.version)
        \(description)
        \(item.state.displayText)
        """
        config.secondaryTextProperties.numberOfLines = 3
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let detail = PluginDetailViewController(item: visibleItems[indexPath.row])
        detail.onScriptsChanged = onScriptsChanged
        navigationController?.pushViewController(detail, animated: true)
    }

    // MARK: - UISearchResultsUpdating

    func updateSearchResults(for searchController: UISearchController) {
        applyFilterAndSort()
        updateEmptyState()
        tableView.reloadData()
    }
}
