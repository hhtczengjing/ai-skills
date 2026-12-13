import Foundation

extension Notification.Name {
    static let marketplaceDidChange = Notification.Name("marketplaceDidChange")
    /// 覆盖更新已安装脚本的源码后发出；与当前停留在哪一个页面无关。
    static let marketplaceScriptsDidChange = Notification.Name("marketplaceScriptsDidChange")
}

enum MarketplaceUpdateAction {
    case overwrite
    case saveAsCopy
}

struct MarketplaceSourceSnapshot {
    let source: MarketplaceSource
    let manifest: MarketplaceManifest?
    let isRefreshing: Bool
}

/// 只缓存远程历史层；manifest 更新后仍与最新当前/内联版本重新合并。
struct MarketplaceReleaseHistoryCache: Codable, Equatable {
    let releaseHistoryURL: String
    let releases: [MarketplaceRelease]
}

/// 多源订阅、manifest 缓存、更新判定和安装/更新落盘的中心对象。
/// 所有公开方法都应在主线程调用（URLSession delegate queue 也是 main）。
@MainActor
final class MarketplaceStore {
    static let shared = MarketplaceStore()

    private let fileManager = FileManager.default
    private let sourcesDirectory: URL
    private let sourcesURL: URL
    private let manifestsCacheDirectory: URL
    private let releaseHistoryCacheDirectory: URL
    private let client = MarketplaceClient.shared

    private(set) var sources: [MarketplaceSource] = []
    private var manifests: [UUID: MarketplaceManifest] = [:]
    private var releaseHistoryCache: [String: MarketplaceReleaseHistoryCache] = [:]
    private var attemptedReleaseHistoryCacheKeys = Set<String>()
    private var releaseHistoryCompletions: [String: [(Result<[MarketplaceRelease], Error>) -> Void]] = [:]
    private var refreshingSourceIDs = Set<UUID>()
    private(set) var sourceLoadError: String?

    private let refreshInterval: TimeInterval = 30 * 60

    private init() {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        sourcesDirectory = documents.appendingPathComponent("marketplace", isDirectory: true)
        sourcesURL = sourcesDirectory.appendingPathComponent("sources.json")

        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        manifestsCacheDirectory = caches
            .appendingPathComponent("Marketplace", isDirectory: true)
            .appendingPathComponent("manifests", isDirectory: true)
        releaseHistoryCacheDirectory = caches
            .appendingPathComponent("Marketplace", isDirectory: true)
            .appendingPathComponent("release-history", isDirectory: true)

        do {
            try fileManager.createDirectory(at: sourcesDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: manifestsCacheDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(
                at: releaseHistoryCacheDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            sourceLoadError = "无法创建脚本市场目录：\(error.localizedDescription)"
        }
        loadSources()
    }

    // MARK: - Sources

    func sourceSnapshots() -> [MarketplaceSourceSnapshot] {
        sources.map { source in
            MarketplaceSourceSnapshot(
                source: source,
                manifest: manifest(for: source),
                isRefreshing: refreshingSourceIDs.contains(source.id)
            )
        }
    }

    func isRefreshing(_ sourceID: UUID) -> Bool {
        refreshingSourceIDs.contains(sourceID)
    }

    func addSource(
        rawURL: String,
        completion: @escaping (Result<MarketplaceSource, Error>) -> Void
    ) {
        if let sourceLoadError {
            completion(.failure(MarketplaceError.storeUnavailable(sourceLoadError)))
            return
        }
        guard let url = MarketplaceURLPolicy.normalize(rawURL) else {
            completion(.failure(MarketplaceError.invalidURL(rawURL)))
            return
        }
        do {
            try MarketplaceURLPolicy.validate(url)
        } catch {
            completion(.failure(error))
            return
        }
        guard !sources.contains(where: {
            $0.manifestURL.absoluteString == url.absoluteString
                || $0.manifestURL.standardized.absoluteString == url.standardized.absoluteString
        }) else {
            completion(.failure(MarketplaceError.duplicateSource))
            return
        }

        client.fetchManifest(from: url, etag: nil, lastModified: nil) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(.notModified):
                completion(.failure(MarketplaceError.invalidResponse))
            case .success(.success(let response)):
                guard !self.sources.contains(where: {
                    $0.manifestID == response.manifest.id
                }) else {
                    completion(.failure(MarketplaceError.duplicateSource))
                    return
                }

                let now = Date()
                let source = MarketplaceSource(
                    id: UUID(),
                    manifestURL: url,
                    resolvedManifestURL: response.resolvedURL,
                    manifestID: response.manifest.id,
                    name: response.manifest.name,
                    addedAt: now,
                    lastCheckedAt: now,
                    lastSuccessfulAt: now,
                    etag: response.etag,
                    lastModified: response.lastModified,
                    lastError: nil
                )
                self.sources.append(source)
                do {
                    try self.persistSources()
                } catch {
                    self.sources.removeAll { $0.id == source.id }
                    completion(.failure(error))
                    return
                }
                self.manifests[source.id] = response.manifest
                self.cacheManifest(response.rawData, for: source)
                self.postChange()
                completion(.success(source))
            }
        }
    }

    func removeSource(_ source: MarketplaceSource) throws {
        if let sourceLoadError {
            throw MarketplaceError.storeUnavailable(sourceLoadError)
        }
        // 索引损坏时不得阻止删除来源；ScriptStore 会拒绝覆盖损坏数据。
        try? ScriptStore.rememberMarketplaceSourceName(
            source.name,
            forSourceID: source.manifestID
        )
        sources.removeAll { $0.id == source.id }
        try persistSources()
        manifests.removeValue(forKey: source.id)
        try? fileManager.removeItem(at: cacheURL(for: source.id))
        let keyPrefix = releaseHistoryCacheKey(sourceID: source.id, pluginID: "")
        releaseHistoryCache = releaseHistoryCache.filter { !$0.key.hasPrefix(keyPrefix) }
        attemptedReleaseHistoryCacheKeys = attemptedReleaseHistoryCacheKeys.filter {
            !$0.hasPrefix(keyPrefix)
        }
        try? fileManager.removeItem(
            at: releaseHistoryCacheDirectory.appendingPathComponent(source.id.uuidString)
        )
        postChange()
    }

    func refreshAll(force: Bool, completion: (() -> Void)? = nil) {
        let ids = sources.map(\.id)
        guard !ids.isEmpty else {
            completion?()
            return
        }
        let group = DispatchGroup()
        for id in ids {
            group.enter()
            refresh(sourceID: id, force: force) { _ in
                group.leave()
            }
        }
        group.notify(queue: .main) {
            completion?()
        }
    }

    func refresh(
        sourceID: UUID,
        force: Bool,
        completion: ((Result<Void, Error>) -> Void)? = nil
    ) {
        guard let index = sources.firstIndex(where: { $0.id == sourceID }) else {
            completion?(.failure(MarketplaceError.invalidResponse))
            return
        }
        if refreshingSourceIDs.contains(sourceID) {
            completion?(.success(()))
            return
        }

        let source = sources[index]
        if !force,
           let lastSuccess = source.lastSuccessfulAt,
           Date().timeIntervalSince(lastSuccess) < refreshInterval {
            completion?(.success(()))
            return
        }

        refreshingSourceIDs.insert(sourceID)
        postChange()
        performRefresh(source: source, conditional: true, retryOn304: true) { [weak self] result in
            guard let self else { return }
            self.refreshingSourceIDs.remove(sourceID)
            self.postChange()
            completion?(result)
        }
    }

    private func performRefresh(
        source: MarketplaceSource,
        conditional: Bool,
        retryOn304: Bool,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let current = sources.first(where: { $0.id == source.id }) ?? source
        let etag = conditional ? current.etag : nil
        let lastModified = conditional ? current.lastModified : nil

        client.fetchManifest(
            from: current.manifestURL,
            etag: etag,
            lastModified: lastModified
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.recordRefreshError(error, sourceID: source.id)
                completion(.failure(error))

            case .success(.notModified):
                if retryOn304, self.manifest(for: current) == nil {
                    self.performRefresh(
                        source: current,
                        conditional: false,
                        retryOn304: false,
                        completion: completion
                    )
                    return
                }
                self.recordRefreshSuccess(
                    sourceID: source.id,
                    name: nil,
                    resolvedURL: nil,
                    etag: current.etag,
                    lastModified: current.lastModified
                )
                completion(.success(()))

            case .success(.success(let response)):
                guard response.manifest.id == current.manifestID else {
                    let error = MarketplaceError.sourceIDChanged
                    self.recordRefreshError(error, sourceID: source.id)
                    completion(.failure(error))
                    return
                }
                self.manifests[source.id] = response.manifest
                self.cacheManifest(response.rawData, for: current)
                self.recordRefreshSuccess(
                    sourceID: source.id,
                    name: response.manifest.name,
                    resolvedURL: response.resolvedURL,
                    etag: response.etag,
                    lastModified: response.lastModified
                )
                completion(.success(()))
            }
        }
    }

    private func recordRefreshSuccess(
        sourceID: UUID,
        name: String?,
        resolvedURL: URL?,
        etag: String?,
        lastModified: String?
    ) {
        guard let index = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        sources[index].lastCheckedAt = Date()
        sources[index].lastSuccessfulAt = Date()
        sources[index].lastError = nil
        if let name { sources[index].name = name }
        if let resolvedURL { sources[index].resolvedManifestURL = resolvedURL }
        // 200 没带 validator 时要清掉旧值；304 传入的是 current 里的旧值。
        sources[index].etag = etag
        sources[index].lastModified = lastModified
        try? persistSources()
        postChange()
    }

    private func recordRefreshError(_ error: Error, sourceID: UUID) {
        guard let index = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        sources[index].lastCheckedAt = Date()
        sources[index].lastError = error.localizedDescription
        try? persistSources()
        postChange()
    }

    private func manifest(for source: MarketplaceSource) -> MarketplaceManifest? {
        if let manifest = manifests[source.id] { return manifest }
        let url = cacheURL(for: source.id)
        guard let data = try? Data(contentsOf: url),
              let manifest = try? MarketplaceManifestParser.parse(data) else {
            return nil
        }
        manifests[source.id] = manifest
        return manifest
    }

    private func cacheURL(for sourceID: UUID) -> URL {
        manifestsCacheDirectory.appendingPathComponent("\(sourceID.uuidString).json")
    }

    private func cacheManifest(_ data: Data, for source: MarketplaceSource) {
        do {
            try data.write(to: cacheURL(for: source.id), options: .atomic)
        } catch {
            print("[Marketplace] failed to cache manifest: \(error)")
        }
    }

    // MARK: - Items / update counts

    func allItems() throws -> [MarketplaceItem] {
        let installed = try ScriptStore.loadUserScripts()
        var installations: [String: [Script]] = [:]
        for script in installed {
            guard let info = script.marketplace else { continue }
            let key = Self.installationKey(sourceID: info.sourceID, pluginID: info.pluginID)
            installations[key, default: []].append(script)
        }

        var items: [MarketplaceItem] = []
        for source in sources {
            guard let manifest = manifest(for: source) else { continue }
            for plugin in manifest.plugins {
                let key = Self.installationKey(sourceID: source.manifestID, pluginID: plugin.id)
                let candidates = installations[key] ?? []
                guard !candidates.isEmpty else {
                    items.append(makeItem(
                        source: source,
                        manifest: manifest,
                        plugin: plugin,
                        installedScript: nil
                    ))
                    continue
                }

                // 正常情况下只有一个安装记录。若外部 index 复制出重复项，市场列表
                // 优先展示有更新的那个，避免汇总状态被第一条旧记录掩盖。
                let candidateItems = candidates.map {
                    makeItem(
                        source: source,
                        manifest: manifest,
                        plugin: plugin,
                        installedScript: $0
                    )
                }
                items.append(
                    candidateItems.first(where: { $0.state.hasNormalUpdate })
                        ?? candidateItems[0]
                )
            }
        }
        return items
    }

    /// 为某个具体安装记录解析市场条目，不做同 source/plugin 去重。
    func item(for script: Script) -> MarketplaceItem? {
        guard let installation = script.marketplace else { return nil }
        for source in sources where source.manifestID == installation.sourceID {
            guard let manifest = manifest(for: source),
                  let plugin = manifest.plugins.first(where: {
                      $0.id == installation.pluginID
                  }) else { continue }
            return makeItem(
                source: source,
                manifest: manifest,
                plugin: plugin,
                installedScript: script
            )
        }
        return nil
    }

    func item(forScriptID id: String) throws -> MarketplaceItem? {
        guard let script = try ScriptStore.loadUserScripts().first(where: { $0.id == id }) else {
            return nil
        }
        return item(for: script)
    }

    func sourceName(forManifestID sourceID: String) -> String? {
        sources.first(where: { $0.manifestID == sourceID })?.name
    }

    private func makeItem(
        source: MarketplaceSource,
        manifest: MarketplaceManifest,
        plugin: MarketplacePlugin,
        installedScript: Script?
    ) -> MarketplaceItem {
        let state = MarketplaceUpdateResolver.resolve(
            sourceID: source.manifestID,
            plugin: plugin,
            installedScript: installedScript,
            appVersion: appVersion,
            supportedNativeAPIs: AppNativeRegistry.supportedAPIs
        )
        let inlineReleases = manifest.releases(for: plugin)
        var history = inlineReleases
        if let historyURL = resolvedReleaseHistoryURL(for: plugin, source: source),
           let cached = cachedReleaseHistory(
            source: source,
            plugin: plugin,
            historyURL: historyURL
           ) {
            history.append(contentsOf: cached.releases)
        }
        let current = inlineReleases.first(where: {
            plugin.matches(version: $0.version, sha256: $0.sha256)
        }) ?? plugin.currentRelease
        let releases = MarketplaceReleaseHistory.merge(current: current, history: history)

        return MarketplaceItem(
            source: source,
            plugin: plugin,
            installedScript: installedScript,
            state: state,
            releases: releases
        )
    }

    // MARK: - Remote release history

    func loadReleaseHistory(
        for item: MarketplaceItem,
        completion: @escaping (Result<[MarketplaceRelease], Error>) -> Void
    ) {
        guard let historyURL = resolvedReleaseHistoryURL(
            for: item.plugin,
            source: item.source
        ) else {
            completion(.success(item.releases))
            return
        }

        let sourceID = item.source.id
        let pluginID = item.plugin.id
        let key = releaseHistoryCacheKey(sourceID: sourceID, pluginID: pluginID)
        if releaseHistoryCompletions[key] != nil {
            // 自动加载与下拉刷新共享同一个请求，避免旧响应覆盖新响应。
            releaseHistoryCompletions[key]?.append(completion)
            return
        }
        releaseHistoryCompletions[key] = [completion]

        client.fetchReleaseHistory(from: historyURL) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.finishReleaseHistoryRequest(key: key, result: .failure(error))
            case .success(let payload):
                // 下载期间来源可能被删除，或 manifest 已更换历史 URL。
                guard let source = self.sources.first(where: { $0.id == sourceID }),
                      let manifest = self.manifest(for: source),
                      let plugin = manifest.plugins.first(where: { $0.id == pluginID }),
                      self.resolvedReleaseHistoryURL(for: plugin, source: source) == historyURL else {
                    self.finishReleaseHistoryRequest(
                        key: key,
                        result: .failure(MarketplaceError.storeUnavailable(
                            "来源或历史版本地址已变化"
                        ))
                    )
                    return
                }

                do {
                    let releases = try MarketplaceManifestParser.parseRemoteReleaseHistory(
                        payload.data,
                        expectedPluginID: pluginID,
                        baseURL: payload.resolvedURL
                    )
                    let cache = MarketplaceReleaseHistoryCache(
                        releaseHistoryURL: historyURL.absoluteString,
                        releases: releases
                    )
                    self.releaseHistoryCache[key] = cache
                    self.attemptedReleaseHistoryCacheKeys.insert(key)

                    let fileURL = self.releaseHistoryCacheFileURL(
                        sourceID: sourceID,
                        pluginID: pluginID
                    )
                    do {
                        try self.fileManager.createDirectory(
                            at: fileURL.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        try JSONEncoder().encode(cache).write(to: fileURL, options: .atomic)
                    } catch {
                        print("[Marketplace] failed to cache release history: \(error)")
                    }

                    self.postChange()
                    self.finishReleaseHistoryRequest(key: key, result: .success(releases))
                } catch {
                    self.finishReleaseHistoryRequest(key: key, result: .failure(error))
                }
            }
        }
    }

    private func finishReleaseHistoryRequest(
        key: String,
        result: Result<[MarketplaceRelease], Error>
    ) {
        let completions = releaseHistoryCompletions.removeValue(forKey: key) ?? []
        for completion in completions {
            completion(result)
        }
    }

    private func resolvedReleaseHistoryURL(
        for plugin: MarketplacePlugin,
        source: MarketplaceSource
    ) -> URL? {
        let baseURL = source.resolvedManifestURL ?? source.manifestURL
        return plugin.resolvedReleaseHistoryURL(relativeTo: baseURL)
    }

    private func releaseHistoryCacheKey(sourceID: UUID, pluginID: String) -> String {
        "\(sourceID.uuidString)|\(pluginID)"
    }

    private func releaseHistoryCacheFileURL(sourceID: UUID, pluginID: String) -> URL {
        let pluginHash = MarketplaceHasher.sha256Hex(Data(pluginID.utf8))
        return releaseHistoryCacheDirectory
            .appendingPathComponent(sourceID.uuidString, isDirectory: true)
            .appendingPathComponent("\(pluginHash).json")
    }

    private func cachedReleaseHistory(
        source: MarketplaceSource,
        plugin: MarketplacePlugin,
        historyURL: URL
    ) -> MarketplaceReleaseHistoryCache? {
        let key = releaseHistoryCacheKey(sourceID: source.id, pluginID: plugin.id)
        if !attemptedReleaseHistoryCacheKeys.contains(key) {
            attemptedReleaseHistoryCacheKeys.insert(key)
            let fileURL = releaseHistoryCacheFileURL(
                sourceID: source.id,
                pluginID: plugin.id
            )
            if let data = try? Data(contentsOf: fileURL),
               let cached = try? JSONDecoder().decode(
                MarketplaceReleaseHistoryCache.self,
                from: data
               ) {
                releaseHistoryCache[key] = cached
            }
        }
        guard let cached = releaseHistoryCache[key],
              cached.releaseHistoryURL == historyURL.absoluteString else {
            return nil
        }
        return cached
    }

    func updateCount() -> Int {
        guard let items = try? allItems() else { return 0 }
        return items.filter { $0.state.hasNormalUpdate }.count
    }

    var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    static func installationKey(sourceID: String, pluginID: String) -> String {
        "\(sourceID)\u{1f}\(pluginID)"
    }

    // MARK: - Install / update

    func install(
        item: MarketplaceItem,
        release: MarketplaceRelease? = nil,
        completion: @escaping (Result<Script, Error>) -> Void
    ) {
        let target = release ?? item.plugin.currentRelease
        if let issue = compatibilityIssue(for: target) {
            completion(.failure(MarketplaceError.incompatible(issue)))
            return
        }
        downloadAndVerify(item: item, release: target) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let package):
                let metadata = ScriptMetadataParser.parse(from: package.source)
                let now = Date()
                let installation = makeInstallation(
                    item: item,
                    release: target,
                    source: package.source,
                    skippedUpdateKey: nil
                )
                let script = Script(
                    id: UUID().uuidString,
                    name: metadata.name ?? item.plugin.name,
                    version: metadata.version ?? target.version,
                    source: package.source,
                    enabled: false,
                    createdAt: now,
                    updatedAt: now,
                    marketplace: installation
                )
                do {
                    try ScriptStore.save(script)
                    self.postChange()
                    completion(.success(script))
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }

    func update(
        item: MarketplaceItem,
        action: MarketplaceUpdateAction,
        release: MarketplaceRelease? = nil,
        completion: @escaping (Result<Script, Error>) -> Void
    ) {
        guard let installed = item.installedScript else {
            completion(.failure(MarketplaceError.storeUnavailable("找不到已安装的脚本")))
            return
        }
        let target = release ?? item.plugin.currentRelease
        if let issue = compatibilityIssue(for: target) {
            completion(.failure(MarketplaceError.incompatible(issue)))
            return
        }
        let expectedCurrentHash = MarketplaceHasher.normalizedSourceHash(installed.source)

        downloadAndVerify(item: item, release: target) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let package):
                do {
                    // 下载期间 index 可能已被编辑/开关操作改写，更新前重新读取。
                    let current = try ScriptStore.loadUserScripts()
                        .first(where: { $0.id == installed.id })
                    guard let current else {
                        throw MarketplaceError.storeUnavailable("脚本已被删除")
                    }
                    if action == .overwrite,
                       MarketplaceHasher.normalizedSourceHash(current.source) != expectedCurrentHash {
                        throw MarketplaceError.storeUnavailable(
                            "脚本在下载期间又发生了变化，请重新确认更新"
                        )
                    }

                    let metadata = ScriptMetadataParser.parse(from: package.source)
                    let now = Date()

                    switch action {
                    case .overwrite:
                        // 安装当前远程包后 skip 已无意义；切换到历史包时保留用户原有选择。
                        let skippedKey = item.isCurrentRelease(target)
                            ? nil
                            : current.marketplace?.skippedUpdateKey
                        let newInstallation = self.makeInstallation(
                            item: item,
                            release: target,
                            source: package.source,
                            skippedUpdateKey: skippedKey
                        )
                        var updated = current
                        updated.name = metadata.name ?? item.plugin.name
                        updated.version = metadata.version ?? target.version
                        updated.source = package.source
                        updated.updatedAt = now
                        updated.marketplace = newInstallation
                        try ScriptStore.save(updated)
                        self.postChange()
                        NotificationCenter.default.post(
                            name: .marketplaceScriptsDidChange,
                            object: nil
                        )
                        completion(.success(updated))

                    case .saveAsCopy:
                        let copy = Script(
                            id: UUID().uuidString,
                            name: metadata.name ?? item.plugin.name,
                            version: metadata.version ?? target.version,
                            source: package.source,
                            enabled: false,
                            createdAt: now,
                            updatedAt: now,
                            // 副本不关联远程更新，避免两个本地副本同时跟踪同一插件。
                            marketplace: nil
                        )
                        try ScriptStore.save(copy)
                        if item.isCurrentRelease(target), item.state.hasNormalUpdate {
                            // 只有确实存在当前更新时才跳过；重装已是最新的当前包
                            // 不能留下 skip，否则之后回滚会意外抑制更新提示。
                            _ = try? ScriptStore.setSkippedUpdateKey(
                                target.packageKey,
                                for: current.id
                            )
                        }
                        self.postChange()
                        completion(.success(copy))
                    }
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }

    private func compatibilityIssue(for release: MarketplaceRelease) -> String? {
        MarketplaceCompatibility.issue(
            for: release,
            appVersion: appVersion,
            supportedNativeAPIs: AppNativeRegistry.supportedAPIs
        )
    }

    private func makeInstallation(
        item: MarketplaceItem,
        release: MarketplaceRelease,
        source: String,
        skippedUpdateKey: String?
    ) -> MarketplaceInstallation {
        MarketplaceInstallation(
            sourceID: item.source.manifestID,
            pluginID: item.plugin.id,
            installedVersion: release.version,
            packageSHA256: release.sha256.lowercased(),
            baseSourceHash: MarketplaceHasher.normalizedSourceHash(source),
            skippedUpdateKey: skippedUpdateKey,
            sourceName: item.source.name
        )
    }

    /// “保留当前版本”：不下载、不改源码，只跳过这个确切的远程包。
    func skipUpdate(for item: MarketplaceItem) throws {
        guard let script = item.installedScript,
              let key = item.state.updateKey else { return }
        _ = try ScriptStore.setSkippedUpdateKey(key, for: script.id)
        postChange()
    }

    private func downloadAndVerify(
        item: MarketplaceItem,
        release: MarketplaceRelease,
        completion: @escaping (Result<(source: String, data: Data), Error>) -> Void
    ) {
        let baseURL = item.source.resolvedManifestURL ?? item.source.manifestURL
        guard let url = release.resolvedDownloadURL(relativeTo: baseURL) else {
            completion(.failure(MarketplaceError.invalidURL(release.downloadURL)))
            return
        }
        client.downloadScript(from: url, expectedSize: release.size) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let data):
                let actual = MarketplaceHasher.sha256Hex(data)
                guard actual.lowercased() == release.sha256.lowercased() else {
                    completion(.failure(MarketplaceError.checksumMismatch))
                    return
                }
                guard let source = String(data: data, encoding: .utf8) else {
                    completion(.failure(MarketplaceError.invalidUTF8))
                    return
                }
                guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    completion(.failure(MarketplaceError.emptyScript))
                    return
                }
                completion(.success((source, data)))
            }
        }
    }

    // MARK: - Source persistence

    private func loadSources() {
        guard fileManager.fileExists(atPath: sourcesURL.path) else { return }
        do {
            let data = try Data(contentsOf: sourcesURL)
            let decoder = PersistenceDateCoding.makeDecoder()
            sources = try decoder.decode([MarketplaceSource].self, from: data)
        } catch {
            sourceLoadError = "无法读取 marketplace/sources.json：\(error.localizedDescription)"
        }
    }

    private func persistSources() throws {
        do {
            let data = try PersistenceDateCoding.makeEncoder().encode(sources)
            try data.write(to: sourcesURL, options: .atomic)
            sourceLoadError = nil
        } catch {
            throw MarketplaceError.storeUnavailable(
                "无法保存插件源：\(error.localizedDescription)"
            )
        }
    }

    private func postChange() {
        NotificationCenter.default.post(name: .marketplaceDidChange, object: nil)
    }
}
