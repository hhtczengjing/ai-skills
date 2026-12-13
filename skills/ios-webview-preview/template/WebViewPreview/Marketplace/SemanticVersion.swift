import Foundation

/// 轻量 SemVer 解析：支持 `1.2.0`、`1.2`、prerelease 和 build metadata。
/// 无法解析的版本返回 nil，调用方不应据此产生更新提示。
struct SemanticVersion: Equatable, Comparable {
    private enum PrereleaseIdentifier: Equatable, Comparable {
        case numeric(UInt64)
        case text(String)

        static func < (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.numeric(let a), .numeric(let b)):
                return a < b
            case (.numeric, .text):
                return true
            case (.text, .numeric):
                return false
            case (.text(let a), .text(let b)):
                return a < b
            }
        }
    }

    private let core: [Int]
    private let prerelease: [PrereleaseIdentifier]

    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }

        // build metadata 不参与优先级。
        if let plus = text.firstIndex(of: "+") {
            text = String(text[..<plus])
        }

        let coreText: String
        let prereleaseText: String?
        if let dash = text.firstIndex(of: "-") {
            coreText = String(text[..<dash])
            prereleaseText = String(text[text.index(after: dash)...])
        } else {
            coreText = text
            prereleaseText = nil
        }

        let parts = coreText.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, let number = Int(part), number >= 0 else { return nil }
            numbers.append(number)
        }
        core = numbers

        if let prereleaseText {
            let identifiers = prereleaseText.split(
                separator: ".", omittingEmptySubsequences: false
            )
            guard !identifiers.isEmpty else { return nil }
            var parsed: [PrereleaseIdentifier] = []
            for identifier in identifiers {
                guard !identifier.isEmpty else { return nil }
                let value = String(identifier)
                if value.allSatisfy({ $0.isNumber }) {
                    guard let number = UInt64(value) else { return nil }
                    parsed.append(.numeric(number))
                } else {
                    parsed.append(.text(value))
                }
            }
            prerelease = parsed
        } else {
            prerelease = []
        }
    }

    static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.core.count, rhs.core.count)
        for index in 0..<count {
            let left = index < lhs.core.count ? lhs.core[index] : 0
            let right = index < rhs.core.count ? rhs.core[index] : 0
            if left != right { return left < right }
        }

        // 没有 prerelease 的正式版优先级高于 prerelease。
        if lhs.prerelease.isEmpty || rhs.prerelease.isEmpty {
            if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
            return !lhs.prerelease.isEmpty
        }

        let count2 = min(lhs.prerelease.count, rhs.prerelease.count)
        for index in 0..<count2 {
            let left = lhs.prerelease[index]
            let right = rhs.prerelease[index]
            if left != right { return left < right }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

enum MarketplaceCompatibility {
    /// 返回不兼容原因；nil 表示当前 App 满足声明。
    static func issue(
        for package: MarketplacePackage,
        appVersion: String,
        supportedNativeAPIs: Set<String>
    ) -> String? {
        if let minimum = package.minAppVersion,
           let required = SemanticVersion(minimum),
           let current = SemanticVersion(appVersion),
           current < required {
            return "需要 App \(minimum) 或更高版本"
        }

        let missing = package.nativeAPIs
            .filter { !supportedNativeAPIs.contains($0) }
            .sorted()
        if !missing.isEmpty {
            return "缺少原生能力：\(missing.joined(separator: ", "))"
        }
        return nil
    }
}
