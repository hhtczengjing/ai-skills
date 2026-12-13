import UIKit

/// 插件详情、兼容性披露、安装/更新与本地修改冲突处理。
final class PluginDetailViewController: UITableViewController {

    var onScriptsChanged: (() -> Void)?

    private var item: MarketplaceItem
    private var isBusy = false
    private var installedScriptID: String?

    private enum Section: Int, CaseIterable {
        case info
        case safety
        case actions
    }

    private enum InfoRow: Equatable {
        case status
        case metadata
        case description
        case releaseNotes
        case history
        case homepage
        case checksum
    }

    private enum Action: Equatable {
        case install
        case update
        case forceUpdate
        case skip
        case openEditor

        var title: String {
            switch self {
            case .install: return "安装插件"
            case .update: return "更新插件"
            case .forceUpdate: return "仍然更新"
            case .skip: return "跳过此更新"
            case .openEditor: return "在脚本编辑器中查看"
            }
        }
    }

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
        title = item.plugin.name
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "detail-cell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64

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
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func marketplaceDidChange() {
        reloadItem()
    }

    private func reloadItem() {
        let updated: MarketplaceItem?
        do {
            if let installedScriptID {
                // 重复安装同一 source/plugin 时，也只跟踪本页打开的那个脚本。
                updated = try MarketplaceStore.shared.item(forScriptID: installedScriptID)
            } else {
                updated = try MarketplaceStore.shared.allItems()
                    .first(where: { $0.compositeID == item.compositeID })
            }
        } catch {
            print("[Marketplace] failed to reload plugin item: \(error)")
            tableView.reloadData()
            return
        }
        guard let updated else {
            tableView.reloadData()
            return
        }
        item = updated
        if let installed = updated.installedScript {
            installedScriptID = installed.id
        }
        title = updated.plugin.name
        tableView.reloadData()
    }

    private func refreshItemBeforeAction() {
        guard let installedScriptID,
              let updated = try? MarketplaceStore.shared.item(forScriptID: installedScriptID) else {
            return
        }
        item = updated
    }

    private var infoRows: [InfoRow] {
        var rows: [InfoRow] = [.status, .metadata]
        if let description = item.plugin.description, !description.isEmpty {
            rows.append(.description)
        }
        if let notes = item.plugin.releaseNotes, !notes.isEmpty {
            rows.append(.releaseNotes)
        }
        rows.append(.history)
        if homepageURL != nil {
            rows.append(.homepage)
        }
        rows.append(.checksum)
        return rows
    }

    private var homepageURL: URL? {
        let base = item.source.resolvedManifestURL ?? item.source.manifestURL
        return item.plugin.resolvedHomepageURL(relativeTo: base)
    }

    private var actions: [Action] {
        var result: [Action] = []
        if item.installedScript != nil {
            result.append(.openEditor)
        }
        switch item.state.kind {
        case .notInstalled:
            if item.state.incompatibility == nil {
                result.append(.install)
            }
        case .updateAvailable, .packageChanged:
            result.append(.update)
            result.append(.skip)
        case .skipped:
            result.append(.forceUpdate)
        default:
            break
        }
        return result
    }

    private func setBusy(_ busy: Bool) {
        isBusy = busy
        navigationItem.rightBarButtonItem = busy
            ? UIBarButtonItem(customView: activityIndicator)
            : nil
        tableView.allowsSelection = !busy
        tableView.reloadData()
    }

    // MARK: - Actions

    private func compatibilityIssue(for release: MarketplaceRelease) -> String? {
        MarketplaceCompatibility.issue(
            for: release,
            appVersion: MarketplaceStore.shared.appVersion,
            supportedNativeAPIs: AppNativeRegistry.supportedAPIs
        )
    }

    private func confirmInstall(_ release: MarketplaceRelease) {
        if let issue = compatibilityIssue(for: release) {
            presentError(MarketplaceError.incompatible(issue))
            return
        }
        let apiText = release.nativeAPIs.isEmpty
            ? "无"
            : release.nativeAPIs.joined(separator: ", ")
        let alert = UIAlertController(
            title: "安装「\(item.plugin.name)」？",
            message: """
            来源：\(item.source.name)
            版本：\(release.version)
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

    private func confirmUpdate(_ release: MarketplaceRelease) {
        refreshItemBeforeAction()
        if let issue = compatibilityIssue(for: release) {
            presentError(MarketplaceError.incompatible(issue))
            return
        }
        if item.state.locallyModified {
            presentLocalEditConflict(for: release)
            return
        }

        let actionName = changeActionName(for: release)
        let notes = release.releaseNotes.map { "\n版本说明：\($0)" } ?? ""
        let alert = UIAlertController(
            title: "\(actionName)「\(item.plugin.name)」？",
            message: """
            目标版本：\(release.version)\(notes)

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
                    // 另存副本是未关联市场的新脚本，不能替换当前详情跟踪的原脚本 ID。
                    self.installedScriptID = script.id
                }
                self.reloadItem()
                if action == .overwrite {
                    // 注入刷新由 MarketplaceStore 的通知直接交给 WebViewController，
                    // 即使下载期间用户退出详情页也不会丢失。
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

    private func keepCurrentVersion(for release: MarketplaceRelease) {
        // 只有当前远程更新才能被 skip；历史/降级操作不能改写当前 skip 状态。
        if item.isCurrentRelease(release),
           item.state.hasNormalUpdate || item.state.kind == .skipped {
            do {
                try MarketplaceStore.shared.skipUpdate(for: item)
            } catch {
                presentError(error)
                return
            }
        }
        reloadItem()
    }

    private func skipUpdate() {
        do {
            try MarketplaceStore.shared.skipUpdate(for: item)
            reloadItem()
        } catch {
            presentError(error)
        }
    }

    private func openEditor() {
        guard let installed = item.installedScript else { return }
        let scripts: [Script]
        do {
            scripts = try ScriptStore.loadUserScripts()
        } catch {
            presentError(error)
            return
        }
        guard let current = scripts.first(where: { $0.id == installed.id }) else {
            presentError(MarketplaceError.storeUnavailable("脚本已被删除"))
            return
        }
        let editor = ScriptEditorViewController(script: current, mode: .edit)
        editor.onSave = { [weak self] _ in
            self?.reloadItem()
            self?.onScriptsChanged?()
        }
        navigationController?.pushViewController(editor, animated: true)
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

    // MARK: - Table view data source

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .info: return infoRows.count
        case .safety: return 2
        case .actions: return actions.count
        case .none: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .info: return "插件信息"
        case .safety: return "兼容性与安全"
        case .actions: return actions.isEmpty ? nil : "操作"
        case .none: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "detail-cell", for: indexPath)
        var config = cell.defaultContentConfiguration()
        config.textProperties.numberOfLines = 1
        config.secondaryTextProperties.numberOfLines = 0
        config.secondaryTextProperties.color = .secondaryLabel
        cell.accessoryType = .none
        cell.selectionStyle = .default

        switch Section(rawValue: indexPath.section) {
        case .info:
            configure(infoRow: infoRows[indexPath.row], config: &config, cell: cell)
        case .safety:
            if indexPath.row == 0 {
                config.text = "兼容性"
                let apis = item.plugin.nativeAPIs.isEmpty
                    ? "无声明的原生 API"
                    : item.plugin.nativeAPIs.joined(separator: ", ")
                let issue = item.state.incompatibility.map { "\n\($0)" } ?? "\n当前 App 满足版本与 API 要求"
                config.secondaryText = "需要：\(apis)\(issue)"
                if item.state.incompatibility != nil {
                    config.secondaryTextProperties.color = .systemRed
                }
            } else {
                config.text = "安全提示"
                config.secondaryText = """
                用户脚本可访问页面 DOM、网络及已注入的 $app 能力。API 声明仅用于兼容性检查，不是权限沙箱；checksum 只能验证下载一致性，不能证明来源可信。请只安装你信任的脚本。
                """
            }
        case .actions:
            let action = actions[indexPath.row]
            config.text = action.title
            config.textProperties.color = .systemBlue
            if action == .openEditor {
                cell.accessoryType = .disclosureIndicator
            }
        case .none:
            break
        }

        cell.contentConfiguration = config
        return cell
    }

    private func configure(
        infoRow: InfoRow,
        config: inout UIListContentConfiguration,
        cell: UITableViewCell
    ) {
        switch infoRow {
        case .status:
            config.text = "当前状态"
            config.secondaryText = item.state.displayText
            if item.state.kind == .incompatible {
                config.secondaryTextProperties.color = .systemRed
            }
        case .metadata:
            config.text = "基本信息"
            config.secondaryText = """
            作者：\(item.plugin.author ?? "未知")
            来源：\(item.source.name)
            版本：\(item.plugin.version)
            最低 App：\(item.plugin.minAppVersion ?? "无")
            """
        case .description:
            config.text = "简介"
            config.secondaryText = item.plugin.description
        case .releaseNotes:
            config.text = "当前版本说明"
            config.secondaryText = item.plugin.releaseNotes
        case .history:
            config.text = "历史版本"
            config.secondaryText = "查看发布记录、更新说明与安装旧版"
            cell.accessoryType = .disclosureIndicator
        case .homepage:
            config.text = "项目主页"
            config.secondaryText = homepageURL?.absoluteString
            cell.accessoryType = .disclosureIndicator
        case .checksum:
            config.text = "SHA-256"
            let hash = item.plugin.sha256.lowercased()
            config.secondaryText = String(hash.prefix(20)) + "…"
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !isBusy else { return }

        switch Section(rawValue: indexPath.section) {
        case .info where infoRows[indexPath.row] == .homepage:
            if let url = homepageURL {
                UIApplication.shared.open(url)
            }
        case .info where infoRows[indexPath.row] == .history:
            let history = ReleaseHistoryViewController(item: item)
            navigationController?.pushViewController(history, animated: true)
        case .actions:
            switch actions[indexPath.row] {
            case .install: confirmInstall(item.plugin.currentRelease)
            case .update, .forceUpdate: confirmUpdate(item.plugin.currentRelease)
            case .skip: skipUpdate()
            case .openEditor: openEditor()
            }
        default:
            break
        }
    }
}
