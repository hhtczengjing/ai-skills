import Foundation
import CryptoKit

enum MarketplaceError: LocalizedError {
    case invalidURL(String)
    case insecureURL(String)
    case invalidResponse
    case httpStatus(Int)
    case payloadTooLarge(limit: Int)
    case invalidManifest(String)
    case invalidReleaseHistory(String)
    case unsupportedSchema(Int)
    case sourceIDChanged
    case duplicateSource
    case missingCachedManifest
    case checksumMismatch
    case sizeMismatch(expected: Int, actual: Int)
    case invalidUTF8
    case emptyScript
    case incompatible(String)
    case storeUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let value):
            return "无效的插件源地址：\(value)"
        case .insecureURL(let value):
            return "插件源必须使用 HTTPS（DEBUG 仅允许 localhost HTTP）：\(value)"
        case .invalidResponse:
            return "插件源返回了无效响应"
        case .httpStatus(let code):
            return "插件源请求失败（HTTP \(code)）"
        case .payloadTooLarge(let limit):
            return "下载内容超过限制（\(limit / 1024 / 1024) MB）"
        case .invalidManifest(let reason):
            return "插件清单无效：\(reason)"
        case .invalidReleaseHistory(let reason):
            return "历史版本记录无效：\(reason)"
        case .unsupportedSchema(let version):
            return "不支持的清单版本 \(version)，请更新 App"
        case .sourceIDChanged:
            return "该地址的源 ID 与之前不一致。为避免插件来源被接管，请删除源后重新添加"
        case .duplicateSource:
            return "这个插件源已经添加过了"
        case .missingCachedManifest:
            return "本地没有可用的插件清单缓存"
        case .checksumMismatch:
            return "下载文件的 SHA-256 与清单不一致，已取消安装"
        case .sizeMismatch(let expected, let actual):
            return "下载文件大小不符（预期 \(expected)，实际 \(actual)）"
        case .invalidUTF8:
            return "下载内容不是有效的 UTF-8 脚本文本"
        case .emptyScript:
            return "下载的脚本为空"
        case .incompatible(let reason):
            return reason
        case .storeUnavailable(let message):
            return message
        }
    }
}

/// 插件源地址策略。预览 WebView 本身允许 HTTP localhost，但市场下载的是
/// 可执行代码，因此远程源必须 HTTPS；DEBUG 仅放开回环地址方便本地 fixture。
enum MarketplaceURLPolicy {
    static func normalize(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return nil
        }
        return url.absoluteURL
    }

    static func validate(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), let host = url.host,
              url.user == nil, url.password == nil else {
            throw MarketplaceError.invalidURL(url.absoluteString)
        }
        if scheme == "https" { return }
        #if DEBUG
        if scheme == "http", isLoopback(host) { return }
        #endif
        throw MarketplaceError.insecureURL(url.absoluteString)
    }

    static func isLoopback(_ host: String) -> Bool {
        switch host.lowercased() {
        case "localhost", "127.0.0.1", "::1":
            return true
        default:
            return false
        }
    }
}

struct MarketplaceManifest: Equatable {
    let schemaVersion: Int
    let id: String
    let name: String
    let description: String?
    let homepageURL: String?
    let updatedAt: String?
    let plugins: [MarketplacePlugin]
    /// 单条插件条目解码/校验失败的数量，用于提示“部分内容不可用”。
    let invalidPluginCount: Int
    /// 当前版本与内联 releaseHistory 合并后的版本；远程历史由 Store 再合并。
    let releasesByPluginID: [String: [MarketplaceRelease]]

    func releases(for plugin: MarketplacePlugin) -> [MarketplaceRelease] {
        releasesByPluginID[plugin.id] ?? [plugin.currentRelease]
    }
}

struct MarketplacePlugin: Codable, Equatable {
    let id: String
    let name: String
    let version: String
    let description: String?
    let author: String?
    let homepageURL: String?
    let downloadURL: String
    let sha256: String
    let size: Int?
    let minAppVersion: String?
    let requiredNativeAPIs: [String]?
    let releaseNotes: String?
    let iconURL: String?
    let screenshotURLs: [String]?
    /// 可选的独立历史版本 JSON；错误类型按 nil 处理，不影响当前插件。
    var releaseHistoryURL: String? = nil

    func resolvedHomepageURL(relativeTo baseURL: URL) -> URL? {
        guard let homepageURL else { return nil }
        return URL(string: homepageURL, relativeTo: baseURL)?.absoluteURL
    }

    func resolvedReleaseHistoryURL(relativeTo baseURL: URL) -> URL? {
        guard let releaseHistoryURL,
              !releaseHistoryURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return URL(string: releaseHistoryURL, relativeTo: baseURL)?.absoluteURL
    }

    func makeCurrentRelease(releasedAt: String? = nil) -> MarketplaceRelease {
        MarketplaceRelease(
            version: version,
            releasedAt: releasedAt,
            releaseNotes: releaseNotes,
            downloadURL: downloadURL,
            sha256: sha256,
            size: size,
            minAppVersion: minAppVersion,
            requiredNativeAPIs: requiredNativeAPIs
        )
    }

    var currentRelease: MarketplaceRelease {
        makeCurrentRelease()
    }
}

/// 一个可下载的具体发布版本。当前顶层 plugin 字段也会转换成该模型，
/// 历史版本则来自可选的 releaseHistory。
struct MarketplaceRelease: Codable, Equatable {
    let version: String
    let releasedAt: String?
    let releaseNotes: String?
    let downloadURL: String
    let sha256: String
    let size: Int?
    let minAppVersion: String?
    let requiredNativeAPIs: [String]?

    /// 远程历史里的相对包地址以历史文档的最终 URL 为基准；缓存时保存结果。
    func resolvingDownloadURL(relativeTo baseURL: URL) -> MarketplaceRelease {
        guard let resolved = URL(string: downloadURL, relativeTo: baseURL)?.absoluteURL else {
            return self
        }
        return MarketplaceRelease(
            version: version,
            releasedAt: releasedAt,
            releaseNotes: releaseNotes,
            downloadURL: resolved.absoluteString,
            sha256: sha256,
            size: size,
            minAppVersion: minAppVersion,
            requiredNativeAPIs: requiredNativeAPIs
        )
    }
}

/// 下载包共有的版本与兼容性字段，供校验、下载和兼容性检查复用。
protocol MarketplacePackage {
    var version: String { get }
    var downloadURL: String { get }
    var sha256: String { get }
    var size: Int? { get }
    var minAppVersion: String? { get }
    var requiredNativeAPIs: [String]? { get }
}

extension MarketplacePlugin: MarketplacePackage {}
extension MarketplaceRelease: MarketplacePackage {}

extension MarketplacePackage {
    var nativeAPIs: [String] { requiredNativeAPIs ?? [] }

    var packageKey: String {
        MarketplaceHasher.updateKey(version: version, sha256: sha256)
    }

    func resolvedDownloadURL(relativeTo baseURL: URL) -> URL? {
        URL(string: downloadURL, relativeTo: baseURL)?.absoluteURL
    }

    func matches(version otherVersion: String, sha256 otherSHA256: String) -> Bool {
        version == otherVersion && sha256.lowercased() == otherSHA256.lowercased()
    }
}

enum MarketplaceReleaseHistory {
    /// 当前版本排在数组首位；完全相同的 version + SHA 以当前顶层条目为准。
    /// 排序只影响展示，不会改变“当前发布版本”的定义。
    static func merge(
        current: MarketplaceRelease,
        history: [MarketplaceRelease]
    ) -> [MarketplaceRelease] {
        var seen = Set<String>()
        var releases: [(index: Int, release: MarketplaceRelease, semver: SemanticVersion?)] = []
        for (index, release) in ([current] + history).enumerated() {
            guard seen.insert(release.packageKey).inserted else { continue }
            releases.append((index, release, SemanticVersion(release.version)))
        }
        return releases.sorted { lhs, rhs in
            switch (lhs.semver, rhs.semver) {
            case let (left?, right?) where left != right:
                return left > right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.index < rhs.index
            }
        }.map { $0.release }
    }
}

struct MarketplaceSource: Codable, Equatable, Identifiable {
    let id: UUID
    var manifestURL: URL
    /// 最后一次成功响应的 URL（处理重定向后相对 downloadURL 的解析）。
    var resolvedManifestURL: URL?
    var manifestID: String
    var name: String
    var addedAt: Date
    var lastCheckedAt: Date?
    var lastSuccessfulAt: Date?
    var etag: String?
    var lastModified: String?
    var lastError: String?
}

struct MarketplaceManifestResponse {
    let manifest: MarketplaceManifest
    let rawData: Data
    let resolvedURL: URL
    let etag: String?
    let lastModified: String?
}

enum MarketplaceManifestResult {
    case notModified
    case success(MarketplaceManifestResponse)
}

enum MarketplaceHasher {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 只统一换行，不 trim、不做 Unicode 规范化，避免把用户编辑误判成官方版本。
    static func normalizedSourceHash(_ source: String) -> String {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return sha256Hex(Data(normalized.utf8))
    }

    static func updateKey(version: String, sha256: String) -> String {
        "\(version)|\(sha256.lowercased())"
    }
}

enum MarketplaceManifestParser {
    static let maxManifestBytes = 2 * 1024 * 1024

    static func parse(_ data: Data) throws -> MarketplaceManifest {
        guard data.count <= maxManifestBytes else {
            throw MarketplaceError.payloadTooLarge(limit: maxManifestBytes)
        }
        let object = try JSONSerialization.jsonObject(with: data, options: [])
        guard let root = object as? [String: Any] else {
            throw MarketplaceError.invalidManifest("根节点必须是对象")
        }
        guard let schemaVersion = root["schemaVersion"] as? Int else {
            throw MarketplaceError.invalidManifest("缺少 schemaVersion")
        }
        guard schemaVersion == 1 else {
            throw MarketplaceError.unsupportedSchema(schemaVersion)
        }
        guard let sourceID = root["id"] as? String,
              isValidStableID(sourceID) else {
            throw MarketplaceError.invalidManifest("id 缺失或包含非法字符")
        }
        guard let name = root["name"] as? String, !name.isEmpty else {
            throw MarketplaceError.invalidManifest("缺少 name")
        }
        guard let rawPlugins = root["plugins"] as? [Any] else {
            throw MarketplaceError.invalidManifest("plugins 必须是数组")
        }

        let decoder = JSONDecoder()
        var plugins: [MarketplacePlugin] = []
        var releasesByPluginID: [String: [MarketplaceRelease]] = [:]
        var seenPluginIDs = Set<String>()
        var invalidCount = 0
        for raw in rawPlugins {
            guard var dictionary = raw as? [String: Any] else {
                invalidCount += 1
                continue
            }
            let historyURL = dictionary.removeValue(forKey: "releaseHistoryURL") as? String
            guard let itemData = try? JSONSerialization.data(withJSONObject: dictionary),
                  var plugin = try? decoder.decode(MarketplacePlugin.self, from: itemData),
                  validate(plugin),
                  !seenPluginIDs.contains(plugin.id) else {
                invalidCount += 1
                continue
            }
            plugin.releaseHistoryURL = historyURL
            seenPluginIDs.insert(plugin.id)
            plugins.append(plugin)

            // 历史版本单独解码：任何坏条目只跳过自己，不影响当前插件。
            let current = plugin.makeCurrentRelease(
                releasedAt: dictionary["releasedAt"] as? String
            )
            let history = parseReleaseHistory(dictionary["releaseHistory"], decoder: decoder)
            releasesByPluginID[plugin.id] = MarketplaceReleaseHistory.merge(
                current: current,
                history: history
            )
        }

        return MarketplaceManifest(
            schemaVersion: schemaVersion,
            id: sourceID,
            name: name,
            description: root["description"] as? String,
            homepageURL: root["homepageURL"] as? String,
            updatedAt: root["updatedAt"] as? String,
            plugins: plugins,
            invalidPluginCount: invalidCount,
            releasesByPluginID: releasesByPluginID
        )
    }

    /// 解析独立的历史版本文档。包下载地址以历史文档最终 URL 为基准。
    static func parseRemoteReleaseHistory(
        _ data: Data,
        expectedPluginID: String,
        baseURL: URL
    ) throws -> [MarketplaceRelease] {
        guard data.count <= maxManifestBytes else {
            throw MarketplaceError.payloadTooLarge(limit: maxManifestBytes)
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw MarketplaceError.invalidReleaseHistory("JSON 无法解析")
        }

        let rawReleases: [Any]
        switch object {
        case let array as [Any]:
            rawReleases = array
        case let dictionary as [String: Any]:
            if let rawSchema = dictionary["schemaVersion"] {
                guard let schema = rawSchema as? Int else {
                    throw MarketplaceError.invalidReleaseHistory("schemaVersion 类型错误")
                }
                guard schema == 1 else {
                    throw MarketplaceError.unsupportedSchema(schema)
                }
            }
            if let rawPluginID = dictionary["pluginID"] {
                guard let pluginID = rawPluginID as? String,
                      pluginID == expectedPluginID else {
                    throw MarketplaceError.invalidReleaseHistory("pluginID 与当前插件不匹配")
                }
            }
            guard let releases = (dictionary["releases"] as? [Any])
                ?? (dictionary["releaseHistory"] as? [Any]) else {
                throw MarketplaceError.invalidReleaseHistory("缺少 releases 数组")
            }
            rawReleases = releases
        default:
            throw MarketplaceError.invalidReleaseHistory("根节点必须是数组或对象")
        }

        let decoder = JSONDecoder()
        let releases = parseReleaseHistory(rawReleases, decoder: decoder).map {
            $0.resolvingDownloadURL(relativeTo: baseURL)
        }
        if !rawReleases.isEmpty && releases.isEmpty {
            throw MarketplaceError.invalidReleaseHistory("没有有效的版本条目")
        }
        return releases
    }

    private static func parseReleaseHistory(_ raw: Any?, decoder: JSONDecoder) -> [MarketplaceRelease] {
        guard let rawReleases = raw as? [Any] else { return [] }
        return rawReleases.compactMap { rawRelease in
            guard let dictionary = rawRelease as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: dictionary),
                  let release = try? decoder.decode(MarketplaceRelease.self, from: data),
                  validatePackage(release) else {
                return nil
            }
            return release
        }
    }

    static func isValidStableID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return value.rangeOfCharacter(from: allowed.inverted) == nil
    }

    private static func validate(_ plugin: MarketplacePlugin) -> Bool {
        guard isValidStableID(plugin.id), !plugin.name.isEmpty else { return false }
        return validatePackage(plugin)
    }

    private static func validatePackage(_ package: MarketplacePackage) -> Bool {
        guard !package.version.isEmpty,
              !package.downloadURL.isEmpty,
              package.sha256.range(
                of: "^[0-9a-fA-F]{64}$",
                options: .regularExpression
              ) != nil else {
            return false
        }
        if let size = package.size, size <= 0 { return false }
        if let minimum = package.minAppVersion, SemanticVersion(minimum) == nil {
            return false
        }
        guard let url = URL(string: package.downloadURL), url.scheme == nil ||
                ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return false
        }
        return true
    }
}
