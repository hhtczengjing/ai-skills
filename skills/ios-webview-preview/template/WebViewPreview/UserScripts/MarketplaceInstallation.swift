import Foundation

/// 已安装脚本对应的远程市场信息。
///
/// 只有从市场安装/更新的脚本才会有这个字段；手工创建的脚本为 nil。
/// 版本判断以这里的 `installedVersion` + `packageSHA256` 为准，而不是
/// 用户可以随意修改的 `Script.version`（源码 `@version`）。
struct MarketplaceInstallation: Codable, Equatable {
    /// manifest 顶层的稳定源 ID。
    var sourceID: String
    /// 源内稳定的插件 ID。
    var pluginID: String
    /// 最近一次安装/更新的 manifest 版本。
    var installedVersion: String
    /// 最近一次安装/更新的安装包 SHA-256。
    var packageSHA256: String
    /// 官方源码规范化后的哈希，用来检测用户是否改过源码。
    var baseSourceHash: String
    /// 用户选择“保留当前版本”的具体更新（version|sha256）。
    var skippedUpdateKey: String?
    /// 最近一次安装/更新时的来源名快照；来源删除后仍可用于展示。
    var sourceName: String? = nil
}
