import UIKit

/// 某个插件的全部可安装发布版本。当前版本信息仍留在插件详情页。
final class ReleaseHistoryViewController: UITableViewController {

    private var item: MarketplaceItem
    private var isBusy = false
    private var installedScriptID: String?
    private var didRequestRemoteHistory = false

    private lazy var activityIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.startAnimating()
        return indicator
    }()

    init(item: MarketplaceItem) {
        self.item = item
        self.installedScriptID = item.installedScript?.id
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "历史版本"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "release-cell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 88

        if item.plugin.releaseHistoryURL != nil {
            let refresh = UIRefreshControl()
            refresh.addTarget(
                self,
                action: #selector(refreshRemoteHistory),
                for: .valueChanged
            )
            refreshControl = refresh
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(marketplaceDidChange),
            name: .marketplaceDidChange,
            object: nil
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadItem()
        guard !didRequestRemoteHistory,
              item.plugin.releaseHistoryURL != nil else { return }
        didRequestRemoteHistory = true
        loadRemoteHistory()
    }

    @objc private func refreshRemoteHistory() {
        loadRemoteHistory()
    }

    private func loadRemoteHistory() {
        guard item.plugin.releaseHistoryURL != nil else {
            refreshControl?.endRefreshing()
            return
        }
        if refreshControl?.isRefreshing == false {
            navigationItem.prompt = "正在加载历史版本…"
        }
        MarketplaceStore.shared.loadReleaseHistory(for: item) { [weak self] result in
            guard let self else { return }
            self.refreshControl?.endRefreshing()
            self.reloadItem()
            switch result {
            case .success:
                self.navigationItem.prompt = nil
            case .failure:
                self.navigationItem.prompt = "历史版本刷新失败，显示当前及缓存记录"
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func marketplaceDidChange() {
        guard !isBusy else { return }
        reloadItem()
    }

    private func reloadItem() {
        let updated: MarketplaceItem?
        if let installedScriptID {
            updated = try? MarketplaceStore.shared.item(forScriptID: installedScriptID)
        } else {
            updated = try? MarketplaceStore.shared.allItems()
                .first(where: { $0.compositeID == item.compositeID })
        }
        if let updated {
            item = updated
            if let installed = updated.installedScript {
                installedScriptID = installed.id
            }
        }
        tableView.reloadData()
    }

    private func refreshItemBeforeAction() {
        guard let installedScriptID,
              let updated = try? MarketplaceStore.shared.item(forScriptID: installedScriptID) else {
            return
        }
        item = updated
    }

    private func setBusy(_ busy: Bool) {
        isBusy = busy
        navigationItem.rightBarButtonItem = busy
            ? UIBarButtonItem(customView: activityIndicator)
            : nil
        tableView.allowsSelection = !busy
        tableView.reloadData()
    }

    private func compatibilityIssue(for release: MarketplaceRelease) -> String? {
        MarketplaceCompatibility.issue(
            for: release,
            appVersion: MarketplaceStore.shared.appVersion,
            supportedNativeAPIs: AppNativeRegistry.supportedAPIs
        )
    }

    // MARK: - Actions

    private func selectRelease(_ release: MarketplaceRelease) {
        refreshItemBeforeAction()
        if let issue = compatibilityIssue(for: release) {
            presentError(MarketplaceError.incompatible(issue))
            return
        }

        if item.installedScript == nil {
            confirmInstall(release)
        } else if item.state.locallyModified {
            presentLocalEditConflict(for: release)
        } else {
            confirmChange(release)
        }
    }

    private func confirmInstall(_ release: MarketplaceRelease) {
        let apiText = release.nativeAPIs.isEmpty
            ? "无"
            : release.nativeAPIs.joined(separator: ", ")
        let alert = UIAlertController(
            title: "安装 v\(release.version)？",
            message: """
            来源：\(item.source.name)
            声明的原生 API：\(apiText)

            安装后默认关闭；确认信任该来源后再手动启用。
            """,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "安装", style: .default) { [weak self] _ in
            self?.performInstall(release)
        })
        present(alert, animated: true)
    }

    private func performInstall(_ release: MarketplaceRelease) {
        setBusy(true)
        MarketplaceStore.shared.install(item: item, release: release) { [weak self] result in
            guard let self else { return }
            self.setBusy(false)
            switch result {
            case .success(let script):
                self.installedScriptID = script.id
                self.reloadItem()
                self.presentNotice(
                    title: "安装完成",
                    message: "已安装 \(release.version)。脚本默认关闭，可在「用户脚本」中启用。"
                )
            case .failure(let error):
                self.presentError(error)
            }
        }
    }

    private func confirmChange(_ release: MarketplaceRelease) {
        let actionName = changeActionName(for: release)
        let notes = release.releaseNotes.map { "\n版本说明：\($0)" } ?? ""
        let alert = UIAlertController(
            title: "\(actionName) v\(release.version)？",
            message: """
            \(notes)

            会保留脚本 ID、启用状态和创建时间。
            """,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: actionName, style: .default) { [weak self] _ in
            self?.performUpdate(action: .overwrite, release: release)
        })
        present(alert, animated: true)
    }

    private func changeActionName(for release: MarketplaceRelease) -> String {
        if item.isInstalledRelease(release) { return "重新安装" }
        if item.isCurrentRelease(release) { return "更新" }
        if isDowngrade(release) { return "降级" }
        return "切换"
    }

    private func isDowngrade(_ release: MarketplaceRelease) -> Bool {
        guard let installedVersion = item.installedScript?.marketplace?.installedVersion,
              let target = SemanticVersion(release.version),
              let current = SemanticVersion(installedVersion) else {
            return false
        }
        return target < current
    }

    private func presentLocalEditConflict(for release: MarketplaceRelease) {
        let alert = UIAlertController(
            title: "脚本已在本地修改",
            message: "安装 \(release.version) 会覆盖你对源码的修改。请选择处理方式。",
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: "覆盖本地修改", style: .destructive) { [weak self] _ in
            self?.performUpdate(action: .overwrite, release: release)
        })
        alert.addAction(UIAlertAction(title: "保留当前版本", style: .default) { [weak self] _ in
            self?.keepCurrentVersion(for: release)
        })
        alert.addAction(UIAlertAction(title: "另存为独立脚本", style: .default) { [weak self] _ in
            self?.performUpdate(action: .saveAsCopy, release: release)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(
                x: view.bounds.midX,
                y: view.bounds.midY,
                width: 1,
                height: 1
            )
        }
        present(alert, animated: true)
    }

    private func keepCurrentVersion(for release: MarketplaceRelease) {
        if item.isCurrentRelease(release), item.state.hasNormalUpdate {
            try? MarketplaceStore.shared.skipUpdate(for: item)
        }
        reloadItem()
    }

    private func performUpdate(
        action: MarketplaceUpdateAction,
        release: MarketplaceRelease
    ) {
        setBusy(true)
        MarketplaceStore.shared.update(
            item: item,
            action: action,
            release: release
        ) { [weak self] result in
            guard let self else { return }
            self.setBusy(false)
            switch result {
            case .success(let script):
                if action == .overwrite {
                    self.installedScriptID = script.id
                }
                self.reloadItem()
                if action == .overwrite {
                    self.presentNotice(title: "安装完成", message: "已安装 \(release.version)。")
                } else {
                    self.presentNotice(
                        title: "已另存为新脚本",
                        message: "副本默认关闭且不关联市场更新；原脚本和本地修改保持不变。"
                    )
                }
            case .failure(let error):
                self.presentError(error)
            }
        }
    }

    private func presentNotice(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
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
        item.releases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        item.releases.isEmpty ? nil : "按版本从新到旧排列；点按可安装或切换"
    }

    override func tableView(
        _ tableView: UITableView,
        cellForRowAt indexPath: IndexPath
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "release-cell", for: indexPath)
        let release = item.releases[indexPath.row]
        var config = cell.defaultContentConfiguration()
        config.textProperties.numberOfLines = 2
        config.secondaryTextProperties.numberOfLines = 0
        config.secondaryTextProperties.color = .secondaryLabel
        cell.accessoryType = .none
        cell.selectionStyle = .default

        var badges: [String] = []
        if item.isCurrentRelease(release) { badges.append("当前发布") }
        if item.isInstalledRelease(release) { badges.append("已安装") }
        config.text = (["v\(release.version)"] + badges).joined(separator: " · ")

        var lines: [String] = []
        if let date = formattedReleaseDate(release.releasedAt) {
            lines.append(date)
        }
        if let notes = release.releaseNotes, !notes.isEmpty {
            lines.append(notes)
        }
        if item.releases.filter({ $0.version == release.version }).count > 1 {
            lines.append("SHA-256 \(release.sha256.lowercased().prefix(12))…")
        }
        if let issue = compatibilityIssue(for: release) {
            lines.append("不兼容：\(issue)")
            config.secondaryTextProperties.color = .systemRed
            cell.selectionStyle = .none
        }
        config.secondaryText = lines.isEmpty ? nil : lines.joined(separator: "\n")
        if item.isInstalledRelease(release) {
            cell.accessoryType = .checkmark
        }
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !isBusy else { return }
        selectRelease(item.releases[indexPath.row])
    }

    private static let releaseDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let fractionalReleaseDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private func formattedReleaseDate(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.count == 10 { return raw }
        let date = Self.releaseDateFormatter.date(from: raw)
            ?? Self.fractionalReleaseDateFormatter.date(from: raw)
        guard let date else { return raw }
        return DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none)
    }
}
