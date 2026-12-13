import Foundation
import CryptoKit

/// index.json / sources.json 的日期兼容编码。
///
/// 旧版本 JSONEncoder 默认写入 timeIntervalSinceReferenceDate，而手工编辑和
/// 测试数据通常使用 timeIntervalSince1970。新写入统一使用 ISO 8601 字符串；
/// 读取数值时按 App 使用年代区分 epoch 与旧 reference date，避免保存时日期漂移。
enum PersistenceDateCoding {
    private static let epochThreshold: TimeInterval = 978_307_200
    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    private static let fractionalISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self),
               let date = isoFormatter.date(from: text)
                ?? fractionalISOFormatter.date(from: text) {
                return date
            }
            let seconds = try container.decode(Double.self)
            if seconds >= epochThreshold {
                return Date(timeIntervalSince1970: seconds)
            }
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
        return decoder
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(isoFormatter.string(from: date))
        }
        return encoder
    }
}

/// 用户脚本持久化错误。安装/更新必须在 index 原子写入成功后才能报告成功。
enum ScriptStoreError: LocalizedError {
    case directoryCreationFailed(Error)
    case indexReadFailed(Error)
    case emptyIndex
    case indexCorrupted(Error)
    case sourceEncodingFailed
    case sidecarWriteFailed(Error)
    case indexWriteFailed(Error)
    case builtinReadOnly

    var errorDescription: String? {
        switch self {
        case .directoryCreationFailed(let error):
            return "无法创建脚本目录：\(error.localizedDescription)"
        case .indexReadFailed(let error):
            return "无法读取 scripts/index.json：\(error.localizedDescription)"
        case .emptyIndex:
            return "scripts/index.json 是空文件，已停止写入以避免覆盖数据"
        case .indexCorrupted(let error):
            return "scripts/index.json 格式损坏，已停止写入以避免覆盖数据：\(error.localizedDescription)"
        case .sourceEncodingFailed:
            return "脚本源码无法编码为 UTF-8"
        case .sidecarWriteFailed(let error):
            return "无法写入脚本源码文件：\(error.localizedDescription)"
        case .indexWriteFailed(let error):
            return "无法保存 scripts/index.json：\(error.localizedDescription)"
        case .builtinReadOnly:
            return "内置脚本不可修改"
        }
    }
}

/// 用户脚本的持久化层。所有方法都在调用方所在线程（实际就是 UI 主线程）执行，
/// 不引入串行队列。文件写采用 `.atomic` 原子写策略。
///
/// 布局：
/// ```
/// Documents/scripts/
///   index.json     // [Script] 的 JSON 数组（注入实际使用这里的 source）
///   <id>.js        // 脚本源码冗余副本，便于人读 / 外部修改
/// ```
enum ScriptStore {
    /// 测试用沙箱目录覆盖；生产代码保持 nil。
    static var directoryOverride: URL?

    /// 目录懒创建，返回 Documents/scripts 的绝对 URL。
    static var scriptsDirectory: URL {
        if let directoryOverride {
            return directoryOverride.appendingPathComponent("scripts", isDirectory: true)
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("scripts", isDirectory: true)
    }

    private static var indexURL: URL { scriptsDirectory.appendingPathComponent("index.json") }

    /// 历史 index 里的 id 也可能来自外部脚本。只允许安全文件名；其他 id
    /// 用哈希派生 sidecar 名，避免 `../` 等路径穿越。
    private static func scriptFileURL(id: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let isSafe = !id.isEmpty
            && id != "." && id != ".."
            && id.rangeOfCharacter(from: allowed.inverted) == nil
        let filename: String
        if isSafe {
            filename = id
        } else {
            let digest = SHA256.hash(data: Data(id.utf8))
                .map { String(format: "%02x", $0) }
                .joined()
            filename = "unsafe-\(digest.prefix(32))"
        }
        return scriptsDirectory.appendingPathComponent("\(filename).js")
    }

    /// 确保目录存在；失败直接抛出，避免后续写入静默失败。
    private static func ensureDirectory() throws {
        let dir = scriptsDirectory
        guard !FileManager.default.fileExists(atPath: dir.path) else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw ScriptStoreError.directoryCreationFailed(error)
        }
    }

    // MARK: - Reading

    /// 读所有脚本。沙箱里的用户脚本 + 内置脚本（BuiltinScripts）合并返回。
    /// index.json 不存在 → 只返回内置脚本；损坏时抛出，调用方不得静默覆盖。
    static func loadAll() throws -> [Script] {
        try loadUserScripts() + BuiltinScripts.all
    }

    /// 只读沙箱里的用户脚本（不含 builtin）。市场更新逻辑也需要用它按 ID 查记录。
    static func loadUserScripts() throws -> [Script] {
        try ensureDirectory()
        let url = indexURL
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ScriptStoreError.indexReadFailed(error)
        }

        if data.isEmpty {
            throw ScriptStoreError.emptyIndex
        }

        // 兼容 epoch、ISO 8601 和旧版 reference-date 数字。
        let decoder = PersistenceDateCoding.makeDecoder()

        let scripts: [Script]
        do {
            scripts = try decoder.decode([Script].self, from: data)
        } catch {
            throw ScriptStoreError.indexCorrupted(error)
        }

        // sidecar 只是可读副本，index.source 才是注入数据源。缺失时 best-effort
        // 重建，不让脚本从列表里消失。
        for script in scripts {
            let fileURL = scriptFileURL(id: script.id)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                try? writeSidecar(script)
            }
        }
        return scripts
    }

    // MARK: - Writing

    /// 写一个脚本（新增或更新）。先写 .js 再原子更新 index.json。
    /// 内置 builtin id 直接拒绝：source 在 bundle 里，不应该被覆写。
    @discardableResult
    static func save(_ script: Script) throws -> Script {
        if BuiltinScripts.isBuiltin(script.id) {
            throw ScriptStoreError.builtinReadOnly
        }

        // 先读现有 index：如果它已损坏，绝不能继续写 sidecar 或覆盖 index。
        var all = try loadUserScripts()
        let existingIndex = all.firstIndex(where: { $0.id == script.id })

        guard let data = script.source.data(using: .utf8) else {
            throw ScriptStoreError.sourceEncodingFailed
        }
        do {
            try data.write(to: scriptFileURL(id: script.id), options: .atomic)
        } catch {
            throw ScriptStoreError.sidecarWriteFailed(error)
        }

        if let index = existingIndex {
            all[index] = script
        } else {
            all.append(script)
        }

        do {
            try writeIndex(all)
        } catch {
            // 新记录 index 写失败时清理刚写入的孤儿 sidecar；更新记录保留旧
            // index，因此注入仍使用旧 source，不会出现半安装状态。
            if existingIndex == nil {
                try? FileManager.default.removeItem(at: scriptFileURL(id: script.id))
            }
            throw error
        }
        return script
    }

    /// 删除指定 id 的脚本：从 index.json 移除，并尽力删除 .js。
    /// 内置 builtin id 抛出错误让 UI 静默忽略（UI 层已拦截）。
    static func delete(id: String) throws {
        if BuiltinScripts.isBuiltin(id) {
            throw ScriptStoreError.builtinReadOnly
        }
        var all = try loadUserScripts()
        all.removeAll { $0.id == id }
        try writeIndex(all)
        try? FileManager.default.removeItem(at: scriptFileURL(id: id))
    }

    /// 翻转 enabled 字段并保存。返回更新后的对象，未找到返回 nil。
    /// builtin id：不写沙箱，只更新 UserDefaults。
    @discardableResult
    static func toggleEnabled(id: String) throws -> Script? {
        if BuiltinScripts.isBuiltin(id) {
            BuiltinScripts.setEnabled(id, !BuiltinScripts.isEnabled(id))
            return BuiltinScripts.all.first { $0.id == id }
                .map { var s = $0; s.enabled = BuiltinScripts.isEnabled(id); return s }
        }
        var all = try loadUserScripts()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        all[index].enabled.toggle()
        // enabled 不是源码修改，不更新 updatedAt。
        try writeIndex(all)
        return all[index]
    }

    /// 只更新市场更新的 skip 标记，不重写源码或 updatedAt。
    @discardableResult
    static func setSkippedUpdateKey(_ key: String?, for id: String) throws -> Script? {
        var all = try loadUserScripts()
        guard let index = all.firstIndex(where: { $0.id == id }),
              all[index].marketplace != nil else { return nil }
        all[index].marketplace?.skippedUpdateKey = key
        try writeIndex(all)
        return all[index]
    }

    /// 来源删除前保存友好名称。只改匹配 sourceID 的市场元数据，不碰源码和 sidecar。
    @discardableResult
    static func rememberMarketplaceSourceName(
        _ sourceName: String,
        forSourceID sourceID: String
    ) throws -> Bool {
        var all = try loadUserScripts()
        var changed = false
        for index in all.indices {
            guard all[index].marketplace?.sourceID == sourceID,
                  all[index].marketplace?.sourceName != sourceName else { continue }
            all[index].marketplace?.sourceName = sourceName
            changed = true
        }
        guard changed else { return false }
        try writeIndex(all)
        return true
    }

    // MARK: - Private

    private static func writeSidecar(_ script: Script) throws {
        guard let data = script.source.data(using: .utf8) else {
            throw ScriptStoreError.sourceEncodingFailed
        }
        do {
            try data.write(to: scriptFileURL(id: script.id), options: .atomic)
        } catch {
            throw ScriptStoreError.sidecarWriteFailed(error)
        }
    }

    private static func writeIndex(_ scripts: [Script]) throws {
        try ensureDirectory()
        do {
            let data = try PersistenceDateCoding.makeEncoder().encode(scripts)
            try data.write(to: indexURL, options: .atomic)
        } catch let error as ScriptStoreError {
            throw error
        } catch {
            throw ScriptStoreError.indexWriteFailed(error)
        }
    }
}
