import UIKit

/// 多源订阅管理：添加、刷新、删除。源 URL 首版不支持编辑，删除后重新添加即可。
final class MarketplaceSourcesViewController: UITableViewController {

    /// 从插件详情编辑器返回时，继续通知设置页刷新。
    var onScriptsChanged: (() -> Void)?

    private var snapshots: [MarketplaceSourceSnapshot] = []
    private var isAdding = false
    private let relativeDateFormatter = RelativeDateTimeFormatter()

    private lazy var addButton = UIBarButtonItem(
        barButtonSystemItem: .add,
        target: self,
        action: #selector(promptAddSource)
    )

    private lazy var activityItem: UIBarButtonItem = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.startAnimating()
        return UIBarButtonItem(customView: indicator)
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
        button.setTitle("添加插件源", for: .normal)
        button.addTarget(self, action: #selector(promptAddSource), for: .touchUpInside)
        return button
    }()

    private lazy var emptyBackground: UIView = {
        let stack = UIStackView(arrangedSubviews: [emptyLabel, emptyButton])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -32)
        ])
        return container
    }()

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "脚本市场"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = addButton
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "source-cell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 80

        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(refreshAll), for: .valueChanged)
        refreshControl = refresh

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(marketplaceDidChange),
            name: .marketplaceDidChange,
            object: nil
        )
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func marketplaceDidChange() {
        reload()
    }

    private func reload() {
        let store = MarketplaceStore.shared
        snapshots = store.sourceSnapshots()
        if snapshots.isEmpty, let loadError = store.sourceLoadError {
            emptyLabel.text = "插件源数据读取失败\n\(loadError)"
            emptyButton.isHidden = true
        } else {
            emptyLabel.text = "尚未添加插件源\n可手动添加 HTTPS 的 marketplace.json"
            emptyButton.isHidden = false
        }
        tableView.backgroundView = snapshots.isEmpty ? emptyBackground : nil
        tableView.reloadData()
    }

    @objc private func promptAddSource() {
        let alert = UIAlertController(
            title: "添加插件来源",
            message: "输入脚本市场的 marketplace.json 地址。仅支持 HTTPS；DEBUG 可使用 localhost。",
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.placeholder = "https://example.com/marketplace.json"
            textField.keyboardType = .URL
            textField.autocapitalizationType = .none
            textField.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "添加", style: .default) { [weak self, weak alert] _ in
            let rawURL = alert?.textFields?.first?.text ?? ""
            self?.addSource(rawURL)
        })
        present(alert, animated: true)
    }

    private func addSource(_ rawURL: String) {
        guard !isAdding else { return }
        isAdding = true
        navigationItem.rightBarButtonItem = activityItem
        MarketplaceStore.shared.addSource(rawURL: rawURL) { [weak self] result in
            guard let self else { return }
            self.isAdding = false
            self.navigationItem.rightBarButtonItem = self.addButton
            self.reload()
            if case .failure(let error) = result {
                self.presentError(error)
            }
        }
    }

    @objc private func refreshAll() {
        MarketplaceStore.shared.refreshAll(force: true) { [weak self] in
            self?.refreshControl?.endRefreshing()
            self?.reload()
        }
    }

    private func confirmRemove(_ source: MarketplaceSource) {
        let alert = UIAlertController(
            title: "删除来源「\(source.name)」？",
            message: "已安装的脚本会保留，但不再检查来自该源的更新。重新添加同一来源可恢复更新关联。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除来源", style: .destructive) { [weak self] _ in
            do {
                try MarketplaceStore.shared.removeSource(source)
                self?.reload()
            } catch {
                self?.presentError(error)
            }
        })
        present(alert, animated: true)
    }

    private func presentError(_ error: Error) {
        let alert = UIAlertController(
            title: "操作失败",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }

    // MARK: - Table view

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        snapshots.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "source-cell", for: indexPath)
        let snapshot = snapshots[indexPath.row]
        let source = snapshot.source

        var config = cell.defaultContentConfiguration()
        config.text = source.name
        config.textProperties.numberOfLines = 1

        var lines: [String] = [
            source.manifestURL.absoluteString,
            "\(snapshot.manifest?.plugins.count ?? 0) 个插件 · ID: \(source.manifestID)"
        ]
        if let invalidCount = snapshot.manifest?.invalidPluginCount, invalidCount > 0 {
            lines.append("\(invalidCount) 个插件条目无效，已跳过")
        }
        if snapshot.isRefreshing {
            lines.append("正在刷新…")
        } else if let lastSuccess = source.lastSuccessfulAt {
            let relative = relativeDateFormatter.localizedString(for: lastSuccess, relativeTo: Date())
            lines.append("最近成功：\(relative)")
        } else if let lastChecked = source.lastCheckedAt {
            let relative = relativeDateFormatter.localizedString(for: lastChecked, relativeTo: Date())
            lines.append("最近检查：\(relative)")
        }
        if let error = source.lastError {
            lines.append("最近错误：\(error)")
        }

        config.secondaryText = lines.joined(separator: "\n")
        config.secondaryTextProperties.numberOfLines = 0
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        openPlugins(for: snapshots[indexPath.row].source)
    }

    private func openPlugins(for source: MarketplaceSource) {
        let plugins = MarketplaceViewController(sourceID: source.id)
        plugins.onScriptsChanged = onScriptsChanged
        navigationController?.pushViewController(plugins, animated: true)
    }

    override func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let source = snapshots[indexPath.row].source
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, completion in
            completion(false)
            self?.confirmRemove(source)
        }
        let refresh = UIContextualAction(style: .normal, title: "刷新") { [weak self] _, _, completion in
            MarketplaceStore.shared.refresh(sourceID: source.id, force: true) { result in
                self?.reload()
                if case .failure(let error) = result {
                    self?.presentError(error)
                }
                completion(true)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete, refresh])
    }
}
