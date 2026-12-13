import Foundation

enum MarketplaceUpdateKind: Equatable {
    case notInstalled
    case upToDate
    case updateAvailable
    case packageChanged
    case newerInstalled
    case skipped
    case incompatible
    case unknownVersion
}

struct MarketplaceUpdateState: Equatable {
    var kind: MarketplaceUpdateKind
    var remoteVersion: String
    var installed: Bool = false
    var locallyModified = false
    var incompatibility: String?
    var updateKey: String?

    var hasNormalUpdate: Bool {
        kind == .updateAvailable || kind == .packageChanged
    }

    var canForceUpdate: Bool {
        kind == .skipped && installed
    }
}

enum MarketplaceUpdateResolver {
    static func resolve(
        sourceID: String,
        plugin: MarketplacePlugin,
        installedScript: Script?,
        appVersion: String,
        supportedNativeAPIs: Set<String>
    ) -> MarketplaceUpdateState {
        let remoteVersion = plugin.version
        let compatibility = MarketplaceCompatibility.issue(
            for: plugin,
            appVersion: appVersion,
            supportedNativeAPIs: supportedNativeAPIs
        )

        guard let installedScript,
              let installation = installedScript.marketplace,
              installation.sourceID == sourceID,
              installation.pluginID == plugin.id else {
            var state = MarketplaceUpdateState(
                kind: compatibility == nil ? .notInstalled : .incompatible,
                remoteVersion: remoteVersion
            )
            state.incompatibility = compatibility
            return state
        }

        let currentHash = MarketplaceHasher.normalizedSourceHash(installedScript.source)
        let locallyModified = currentHash != installation.baseSourceHash
        let updateKey = MarketplaceHasher.updateKey(
            version: plugin.version,
            sha256: plugin.sha256
        )

        if let compatibility {
            return MarketplaceUpdateState(
                kind: .incompatible,
                remoteVersion: remoteVersion,
                installed: true,
                locallyModified: locallyModified,
                incompatibility: compatibility,
                updateKey: updateKey
            )
        }

        var kind: MarketplaceUpdateKind
        if let remote = SemanticVersion(plugin.version),
           let installed = SemanticVersion(installation.installedVersion) {
            if remote > installed {
                kind = .updateAvailable
            } else if remote == installed {
                kind = installation.packageSHA256.lowercased() == plugin.sha256.lowercased()
                    ? .upToDate
                    : .packageChanged
            } else {
                kind = .newerInstalled
            }
        } else {
            kind = .unknownVersion
        }

        if (kind == .updateAvailable || kind == .packageChanged),
           installation.skippedUpdateKey == updateKey {
            kind = .skipped
        }

        return MarketplaceUpdateState(
            kind: kind,
            remoteVersion: remoteVersion,
            installed: true,
            locallyModified: locallyModified,
            incompatibility: nil,
            updateKey: updateKey
        )
    }
}

struct MarketplaceItem {
    let source: MarketplaceSource
    let plugin: MarketplacePlugin
    let installedScript: Script?
    let state: MarketplaceUpdateState
    var releases: [MarketplaceRelease] = []

    var compositeID: String {
        "\(source.manifestID)/\(plugin.id)"
    }

    func isCurrentRelease(_ release: MarketplaceRelease) -> Bool {
        plugin.matches(version: release.version, sha256: release.sha256)
    }

    func isInstalledRelease(_ release: MarketplaceRelease) -> Bool {
        guard let installation = installedScript?.marketplace else { return false }
        return release.matches(
            version: installation.installedVersion,
            sha256: installation.packageSHA256
        )
    }
}

extension MarketplaceUpdateState {
    /// “我的脚本”里每条记录本来就已安装，因此省略“已安装/未安装”措辞。
    var settingsDisplayText: String? {
        switch kind {
        case .notInstalled:
            return nil
        case .upToDate:
            return locallyModified ? "本地已修改" : nil
        case .updateAvailable:
            return "可更新到 \(remoteVersion)" + (locallyModified ? " · 本地已修改" : "")
        case .packageChanged:
            return "安装包有变化" + (locallyModified ? " · 本地已修改" : "")
        case .newerInstalled:
            return "当前版本高于来源版本"
        case .skipped:
            return "已跳过此更新"
        case .incompatible:
            return "不兼容：\(incompatibility ?? "缺少必要条件")"
        case .unknownVersion:
            return "版本无法比较"
        }
    }

    var displayText: String {
        switch kind {
        case .notInstalled:
            return "未安装"
        case .upToDate:
            return locallyModified ? "已安装 · 本地已修改" : "已安装"
        case .updateAvailable:
            return "可更新到 \(remoteVersion)" + (locallyModified ? " · 本地已修改" : "")
        case .packageChanged:
            return "安装包有变化" + (locallyModified ? " · 本地已修改" : "")
        case .newerInstalled:
            return "已安装更新版本"
        case .skipped:
            return "已跳过此更新"
        case .incompatible:
            return "不兼容：\(incompatibility ?? "缺少必要条件")"
        case .unknownVersion:
            return "已安装 · 版本无法比较"
        }
    }
}
