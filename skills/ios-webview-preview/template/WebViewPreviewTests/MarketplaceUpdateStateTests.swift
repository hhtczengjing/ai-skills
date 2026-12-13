import XCTest
@testable import WebViewPreview

final class MarketplaceUpdateStateTests: XCTestCase {
    private let sourceID = "com.example.source"
    private let oldSHA = String(repeating: "a", count: 64)
    private let newSHA = String(repeating: "b", count: 64)

    func testNotInstalled() {
        let plugin = makePlugin(version: "1.0.0")
        let state = resolve(plugin: plugin, installed: nil)
        XCTAssertEqual(state.kind, .notInstalled)
        XCTAssertFalse(state.installed)
    }

    func testCleanUpdatePreservesUnmodifiedState() {
        let source = "console.log('v1');"
        let script = makeScript(
            source: source,
            installedVersion: "1.0.0",
            packageSHA: oldSHA
        )
        let plugin = makePlugin(version: "1.1.0", sha: newSHA)
        let state = resolve(plugin: plugin, installed: script)

        XCTAssertEqual(state.kind, .updateAvailable)
        XCTAssertTrue(state.installed)
        XCTAssertFalse(state.locallyModified)
        XCTAssertTrue(state.hasNormalUpdate)
    }

    func testLocallyModifiedUpdateIsFlagged() {
        let script = makeScript(
            source: "console.log('my edit');",
            installedVersion: "1.0.0",
            packageSHA: oldSHA,
            baseSource: "console.log('official v1');"
        )
        let plugin = makePlugin(version: "1.1.0", sha: newSHA)
        let state = resolve(plugin: plugin, installed: script)

        XCTAssertEqual(state.kind, .updateAvailable)
        XCTAssertTrue(state.locallyModified)
    }

    func testSkippedUpdateIsSuppressedButForceable() {
        let source = "console.log('v1');"
        let plugin = makePlugin(version: "1.1.0", sha: newSHA)
        let key = MarketplaceHasher.updateKey(version: plugin.version, sha256: plugin.sha256)
        let script = makeScript(
            source: source,
            installedVersion: "1.0.0",
            packageSHA: oldSHA,
            skippedKey: key
        )
        let state = resolve(plugin: plugin, installed: script)

        XCTAssertEqual(state.kind, .skipped)
        XCTAssertFalse(state.hasNormalUpdate)
        XCTAssertTrue(state.canForceUpdate)
    }

    func testSameVersionDifferentChecksumIsPackageChanged() {
        let source = "console.log('v1');"
        let script = makeScript(
            source: source,
            installedVersion: "1.0.0",
            packageSHA: oldSHA
        )
        let plugin = makePlugin(version: "1.0.0", sha: newSHA)
        let state = resolve(plugin: plugin, installed: script)

        XCTAssertEqual(state.kind, .packageChanged)
        XCTAssertTrue(state.hasNormalUpdate)
    }

    func testMissingNativeAPIIsIncompatible() {
        let plugin = makePlugin(version: "1.0.0", requiredAPIs: ["device.info"])
        let state = resolve(plugin: plugin, installed: nil)
        XCTAssertEqual(state.kind, .incompatible)
        XCTAssertNotNil(state.incompatibility)
    }

    func testSettingsStatusOmitsRedundantInstalledWording() {
        let source = "console.log('official');"
        let plugin = makePlugin(version: "1.0.0", sha: oldSHA)
        let clean = makeScript(
            source: source,
            installedVersion: "1.0.0",
            packageSHA: oldSHA
        )
        let cleanState = resolve(plugin: plugin, installed: clean)
        XCTAssertEqual(cleanState.kind, .upToDate)
        XCTAssertNil(cleanState.settingsDisplayText)

        let modified = makeScript(
            source: "console.log('my edit');",
            installedVersion: "1.0.0",
            packageSHA: oldSHA,
            baseSource: source
        )
        let modifiedState = resolve(plugin: plugin, installed: modified)
        XCTAssertEqual(modifiedState.settingsDisplayText, "本地已修改")
    }

    func testHistoricalReleaseUsesItsOwnCompatibilityRequirements() {
        let current = makePlugin(version: "2.0.0", requiredAPIs: ["device.info"])
        let oldRelease = makeRelease(version: "1.0.0", requiredAPIs: nil)
        let supported: Set<String> = ["cookie.get", "cookie.list"]

        XCTAssertNotNil(MarketplaceCompatibility.issue(
            for: current,
            appVersion: "1.0",
            supportedNativeAPIs: supported
        ))
        XCTAssertNil(MarketplaceCompatibility.issue(
            for: oldRelease,
            appVersion: "1.0",
            supportedNativeAPIs: supported
        ))
    }

    // MARK: - Helpers

    private func resolve(plugin: MarketplacePlugin, installed: Script?) -> MarketplaceUpdateState {
        MarketplaceUpdateResolver.resolve(
            sourceID: sourceID,
            plugin: plugin,
            installedScript: installed,
            appVersion: "1.0",
            supportedNativeAPIs: ["cookie.get", "cookie.list"]
        )
    }

    private func makePlugin(
        version: String,
        sha: String? = nil,
        requiredAPIs: [String]? = nil
    ) -> MarketplacePlugin {
        MarketplacePlugin(
            id: "hello",
            name: "Hello",
            version: version,
            description: nil,
            author: nil,
            homepageURL: nil,
            downloadURL: "plugins/hello.user.js",
            sha256: sha ?? newSHA,
            size: nil,
            minAppVersion: nil,
            requiredNativeAPIs: requiredAPIs,
            releaseNotes: nil,
            iconURL: nil,
            screenshotURLs: nil
        )
    }

    private func makeRelease(
        version: String,
        requiredAPIs: [String]?
    ) -> MarketplaceRelease {
        MarketplaceRelease(
            version: version,
            releasedAt: nil,
            releaseNotes: nil,
            downloadURL: "plugins/hello.user.js",
            sha256: oldSHA,
            size: nil,
            minAppVersion: nil,
            requiredNativeAPIs: requiredAPIs
        )
    }

    private func makeScript(
        source: String,
        installedVersion: String,
        packageSHA: String,
        baseSource: String? = nil,
        skippedKey: String? = nil
    ) -> Script {
        let installation = MarketplaceInstallation(
            sourceID: sourceID,
            pluginID: "hello",
            installedVersion: installedVersion,
            packageSHA256: packageSHA,
            baseSourceHash: MarketplaceHasher.normalizedSourceHash(baseSource ?? source),
            skippedUpdateKey: skippedKey
        )
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Script(
            id: "installed-hello",
            name: "Hello",
            version: installedVersion,
            source: source,
            enabled: true,
            createdAt: now,
            updatedAt: now,
            marketplace: installation
        )
    }
}
