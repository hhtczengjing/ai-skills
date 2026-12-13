import UIKit

/// 用户脚本管理列表。三段：
/// - 脚本市场入口（多源订阅、安装与更新）
/// - 内置脚本（source 从 bundle 读取）
/// - 自定义/已安装脚本（沙箱 index.json）
final class SettingsViewController: UITableViewController {

    /// 脚本有变更（新增 / 删除 / 启用切换 / 编辑保存 / 更新覆盖）时触发。
    var onChange: (() -> Void)?

    private enum Section: Int, CaseIterable {
        case marketplace = 0
        case seeded
        case userScripts

        var header: String {
            switch self {
            case .marketplace: return "发现"
            case .seeded: return "内置脚本"
            case .userScripts: return "我的脚本"
            }
        }
    }

    private var seededScripts: [Script] = []
    private var userScripts: [Script] = []
    private var marketplaceItems: [String: MarketplaceItem] = [:]
    private var lastErrorMessage: String?
    private var pendingLoadError: Error?
    private var didTriggerAutomaticRefresh = false

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "用户脚本"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add,
            target: self,
            action: #selector(addScript)
        )

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.allowsSelection = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(marketplaceDidChange),
            name: .marketplaceDidChange,
            object: nil
        )
        reloadFromStore()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadFromStore()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentPendingLoadErrorIfNeeded()
        refreshMarketplaceIfNeeded()
    }

    private func refreshMarketplaceIfNeeded() {
        guard !didTriggerAutomaticRefresh else { return }
        didTriggerAutomaticRefresh = true
        // 静默刷新；30 分钟内成功过的来源不会重复请求。
        MarketplaceStore.shared.refreshAll(force: false)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func marketplaceDidChange() {
        reloadFromStore()
    }

    private func reloadFromStore() {
        do {
            let all = try ScriptStore.loadAll()
            seededScripts = all.filter { BuiltinScripts.isBuiltin($0.id) }
            userScripts = all.filter { !BuiltinScripts.isBuiltin($0.id) }
            marketplaceItems = [:]
            for script in userScripts {
                if let item = MarketplaceStore.shared.item(for: script) {
                    marketplaceItems[script.id] = item
                }
            }
            lastErrorMessage = nil
            pendingLoadError = nil
        } catch {
            print("[Settings] failed to load scripts: \(error)")
            seededScripts = []
            userScripts = []
            marketplaceItems = [:]
            let message = error.localizedDescription
            if lastErrorMessage != message {
                lastErrorMessage = message
                pendingLoadError = error
                presentPendingLoadErrorIfNeeded()
            }
        }
        tableView.reloadData()
    }

    private func presentPendingLoadErrorIfNeeded() {
        guard let error = pendingLoadError, viewIfLoaded?.window != nil else { return }
        pendingLoadError = nil
        presentError(error)
    }

    private func presentError(_ error: Error) {
        guard viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(
            title: "脚本存储不可用",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }

    private func script(at indexPath: IndexPath) -> Script? {
        switch Section(rawValue: indexPath.section) {
        case .seeded:
            return seededScripts[indexPath.row]
        case .userScripts:
            return userScripts[indexPath.row]
        case .marketplace, .none:
            return nil
        }
    }

    // MARK: - Actions

    @objc private func addScript() {
        let draft = Script.newDraft()
        let editor = ScriptEditorViewController(script: draft, mode: .create)
        editor.onSave = { [weak self] _ in
            self?.reloadFromStore()
            self?.onChange?()
        }
        navigationController?.pushViewController(editor, animated: true)
    }

    private func openMarketplace() {
        let sources = MarketplaceSourcesViewController()
        sources.onScriptsChanged = { [weak self] in
            self?.reloadFromStore()
            self?.onChange?()
        }
        navigationController?.pushViewController(sources, animated: true)
    }

    private func openMarketplaceDetail(for script: Script) {
        let item: MarketplaceItem?
        do {
            item = try MarketplaceStore.shared.item(forScriptID: script.id)
        } catch {
            presentError(error)
            return
        }
        guard let item else {
            reloadFromStore()
            return
        }
        let detail = PluginDetailViewController(item: item)
        detail.onScriptsChanged = { [weak self] in
            self?.reloadFromStore()
            self?.onChange?()
        }
        navigationController?.pushViewController(detail, animated: true)
    }

    private func sourceDisplayName(for installation: MarketplaceInstallation) -> String {
        MarketplaceStore.shared.sourceName(forManifestID: installation.sourceID)
            ?? installation.sourceName
            ?? installation.sourceID
    }

    private func toggle(_ script: Script) {
        do {
            _ = try ScriptStore.toggleEnabled(id: script.id)
            reloadFromStore()
            onChange?()
        } catch {
            presentError(error)
            reloadFromStore()
        }
    }

    private func openEditor(for script: Script) {
        let editor = ScriptEditorViewController(script: script, mode: .edit)
        editor.onSave = { [weak self] _ in
            self?.reloadFromStore()
            self?.onChange?()
        }
        navigationController?.pushViewController(editor, animated: true)
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .marketplace: return 1
        case .seeded: return seededScripts.count
        case .userScripts: return userScripts.count
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let section = Section(rawValue: section) else { return nil }
        if section != .marketplace,
           self.tableView(tableView, numberOfRowsInSection: section.rawValue) == 0 {
            return nil
        }
        return section.header
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var config = cell.defaultContentConfiguration()
        config.textProperties.numberOfLines = 1
        config.secondaryTextProperties.color = .secondaryLabel
        config.secondaryTextProperties.numberOfLines = 3

        if Section(rawValue: indexPath.section) == .marketplace {
            let sourceCount = MarketplaceStore.shared.sources.count
            let updateCount = MarketplaceStore.shared.updateCount()
            config.text = "脚本市场"
            if sourceCount == 0 {
                config.secondaryText = "添加订阅源，发现和安装用户脚本"
            } else if updateCount > 0 {
                config.secondaryText = "\(sourceCount) 个来源 · \(updateCount) 个可更新"
            } else {
                config.secondaryText = "\(sourceCount) 个来源 · 已是最新"
            }
            config.image = UIImage(systemName: "puzzlepiece.extension")
            config.imageProperties.tintColor = .systemBlue
            cell.accessoryType = .disclosureIndicator
            cell.accessoryView = nil
            cell.contentConfiguration = config
            return cell
        }

        guard let script = script(at: indexPath) else { return cell }
        config.image = nil
        config.text = script.name

        let metadataVersion = script.version?.isEmpty == false ? script.version : nil
        let marketVersion = script.marketplace?.installedVersion
        let versionText: String?
        switch (metadataVersion, marketVersion) {
        case let (metadata?, market?) where metadata != market:
            versionText = "脚本 v\(metadata) · 安装记录 v\(market)"
        case let (metadata?, _):
            versionText = "v\(metadata)"
        case let (nil, market?):
            versionText = "v\(market)"
        default:
            versionText = nil
        }
        let source = script.marketplace.map { sourceDisplayName(for: $0) }
        let firstLine = [source, versionText]
            .compactMap { $0 }
            .joined(separator: " · ")

        var lines = [firstLine]
        if let installation = script.marketplace {
            if let item = marketplaceItems[script.id] {
                if let status = item.state.settingsDisplayText {
                    lines.append(status)
                }
            } else if MarketplaceStore.shared.sourceName(
                forManifestID: installation.sourceID
            ) == nil {
                lines.append("来源已移除，更新信息不可用")
            } else {
                lines.append("暂时无法获取更新信息")
            }
        }
        let secondary = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        config.secondaryText = secondary.isEmpty ? nil : secondary
        cell.contentConfiguration = config
        cell.accessoryType = .none

        let toggle = UISwitch()
        toggle.isOn = BuiltinScripts.isBuiltin(script.id)
            ? BuiltinScripts.isEnabled(script.id)
            : script.enabled
        toggle.addAction(UIAction { [weak self] _ in
            self?.toggle(script)
        }, for: .valueChanged)

        if let item = marketplaceItems[script.id] {
            let marketButton = UIButton(type: .system)
            marketButton.setTitle(item.state.hasNormalUpdate ? "更新" : "详情", for: .normal)
            marketButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            marketButton.addAction(UIAction { [weak self] _ in
                self?.openMarketplaceDetail(for: script)
            }, for: .touchUpInside)
            marketButton.sizeToFit()
            toggle.sizeToFit()

            // 不用 UIStackView 作为 accessoryView：UITableViewCell 会给它异常宽的
            // 布局，导致开关铺满整行。显式容器和 frame 让按钮与开关保持在右侧。
            let spacing: CGFloat = 8
            let height: CGFloat = 31
            let buttonWidth = ceil(marketButton.bounds.width)
            let toggleWidth = ceil(toggle.bounds.width)
            let container = UIView(frame: CGRect(
                x: 0,
                y: 0,
                width: buttonWidth + spacing + toggleWidth,
                height: height
            ))
            marketButton.frame = CGRect(x: 0, y: 0, width: buttonWidth, height: height)
            toggle.frame = CGRect(
                x: buttonWidth + spacing,
                y: 0,
                width: toggleWidth,
                height: height
            )
            container.addSubview(marketButton)
            container.addSubview(toggle)
            cell.accessoryView = container
        } else {
            cell.accessoryView = toggle
        }

        return cell
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if Section(rawValue: indexPath.section) == .marketplace {
            openMarketplace()
            return
        }
        if let script = script(at: indexPath) {
            openEditor(for: script)
        }
    }

    override func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let script = script(at: indexPath),
              !BuiltinScripts.isBuiltin(script.id) else { return nil }

        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, completion in
            do {
                try ScriptStore.delete(id: script.id)
                self?.reloadFromStore()
                self?.onChange?()
                completion(true)
            } catch {
                self?.presentError(error)
                completion(false)
            }
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
