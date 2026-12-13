import XCTest
@testable import WebViewPreview

final class ScriptStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScriptStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        ScriptStore.directoryOverride = tempDirectory
    }

    override func tearDownWithError() throws {
        ScriptStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    func testLegacyIndexWithoutMarketplaceAndSidecarStillLoads() throws {
        let scriptsDirectory = tempDirectory.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
        let indexURL = scriptsDirectory.appendingPathComponent("index.json")
        let json = """
        [
          {
            "id": "legacy",
            "name": "Legacy",
            "source": "console.log('hello')",
            "enabled": true,
            "createdAt": 1735689600,
            "updatedAt": 1735689600
          }
        ]
        """
        try Data(json.utf8).write(to: indexURL)

        let scripts = try ScriptStore.loadUserScripts()
        XCTAssertEqual(scripts.count, 1)
        XCTAssertEqual(scripts.first?.id, "legacy")
        XCTAssertNil(scripts.first?.version)
        XCTAssertNil(scripts.first?.marketplace)

        // 缺失的 <id>.js 会 best-effort 重建，但不会导致脚本从列表消失。
        let sidecar = scriptsDirectory.appendingPathComponent("legacy.js")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path))
    }

    func testSaveToggleAndDeleteRoundTrip() throws {
        var script = Script.newDraft()
        script.name = "Round Trip"
        script.enabled = true
        try ScriptStore.save(script)

        var loaded = try XCTUnwrap(try ScriptStore.loadUserScripts().first)
        XCTAssertEqual(loaded.name, "Round Trip")
        let originalUpdatedAt = loaded.updatedAt

        let toggled = try XCTUnwrap(try ScriptStore.toggleEnabled(id: script.id))
        XCTAssertFalse(toggled.enabled)
        XCTAssertEqual(toggled.updatedAt, originalUpdatedAt)

        loaded = try XCTUnwrap(try ScriptStore.loadUserScripts().first)
        XCTAssertFalse(loaded.enabled)

        try ScriptStore.delete(id: script.id)
        XCTAssertTrue(try ScriptStore.loadUserScripts().isEmpty)
    }

    func testLegacyMarketplaceInstallationWithoutSourceNameDecodes() throws {
        let scriptsDirectory = tempDirectory.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
        let indexURL = scriptsDirectory.appendingPathComponent("index.json")
        let json = """
        [
          {
            "id": "market-legacy",
            "name": "Market Legacy",
            "source": "console.log('hello')",
            "enabled": true,
            "createdAt": 1735689600,
            "updatedAt": 1735689600,
            "marketplace": {
              "sourceID": "com.example.alpha",
              "pluginID": "hello",
              "installedVersion": "1.0.0",
              "packageSHA256": "abc",
              "baseSourceHash": "def",
              "skippedUpdateKey": null
            }
          }
        ]
        """
        try Data(json.utf8).write(to: indexURL)

        let script = try XCTUnwrap(try ScriptStore.loadUserScripts().first)
        XCTAssertEqual(script.marketplace?.sourceID, "com.example.alpha")
        XCTAssertNil(script.marketplace?.sourceName)
    }

    func testLegacyAppleReferenceDateNumbersAreDecodedCorrectly() throws {
        let scriptsDirectory = tempDirectory.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
        let indexURL = scriptsDirectory.appendingPathComponent("index.json")
        let expected = Date(timeIntervalSince1970: 1_700_000_000)
        let referenceSeconds = expected.timeIntervalSinceReferenceDate
        let json = """
        [
          {
            "id": "reference-date",
            "name": "Reference Date",
            "source": "console.log('hello')",
            "enabled": true,
            "createdAt": \(referenceSeconds),
            "updatedAt": \(referenceSeconds)
          }
        ]
        """
        try Data(json.utf8).write(to: indexURL)

        let script = try XCTUnwrap(try ScriptStore.loadUserScripts().first)
        XCTAssertEqual(script.createdAt, expected)
        XCTAssertEqual(script.updatedAt, expected)
    }

    func testRememberMarketplaceSourceNameOnlyChangesMatchingSource() throws {
        let first = makeMarketplaceScript(
            id: "first",
            sourceID: "com.example.alpha",
            sourceName: nil,
            skippedKey: "1.1.0|abc"
        )
        let second = makeMarketplaceScript(
            id: "second",
            sourceID: "com.example.alpha",
            sourceName: "Old Name",
            skippedKey: nil
        )
        let other = makeMarketplaceScript(
            id: "other",
            sourceID: "com.example.beta",
            sourceName: nil,
            skippedKey: nil
        )
        try ScriptStore.save(first)
        try ScriptStore.save(second)
        try ScriptStore.save(other)

        let changed = try ScriptStore.rememberMarketplaceSourceName(
            "Alpha Fixture Source",
            forSourceID: "com.example.alpha"
        )
        XCTAssertTrue(changed)

        let loaded = try ScriptStore.loadUserScripts()
        let loadedFirst = try XCTUnwrap(loaded.first { $0.id == first.id })
        let loadedSecond = try XCTUnwrap(loaded.first { $0.id == second.id })
        let loadedOther = try XCTUnwrap(loaded.first { $0.id == other.id })

        XCTAssertEqual(loadedFirst.marketplace?.sourceName, "Alpha Fixture Source")
        XCTAssertEqual(loadedSecond.marketplace?.sourceName, "Alpha Fixture Source")
        XCTAssertNil(loadedOther.marketplace?.sourceName)
        XCTAssertEqual(loadedFirst.source, first.source)
        XCTAssertEqual(loadedFirst.updatedAt, first.updatedAt)
        XCTAssertEqual(loadedFirst.marketplace?.skippedUpdateKey, "1.1.0|abc")

        let unchanged = try ScriptStore.rememberMarketplaceSourceName(
            "Alpha Fixture Source",
            forSourceID: "com.example.alpha"
        )
        XCTAssertFalse(unchanged)
    }

    func testCorruptIndexIsNotOverwrittenBySave() throws {
        let scriptsDirectory = tempDirectory.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
        let indexURL = scriptsDirectory.appendingPathComponent("index.json")
        let corrupted = Data("{ this is not json".utf8)
        try corrupted.write(to: indexURL)

        XCTAssertThrowsError(try ScriptStore.loadUserScripts())
        XCTAssertThrowsError(try ScriptStore.save(Script.newDraft()))

        let after = try Data(contentsOf: indexURL)
        XCTAssertEqual(after, corrupted)
    }

    private func makeMarketplaceScript(
        id: String,
        sourceID: String,
        sourceName: String?,
        skippedKey: String?
    ) -> Script {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let installation = MarketplaceInstallation(
            sourceID: sourceID,
            pluginID: "hello",
            installedVersion: "1.0.0",
            packageSHA256: String(repeating: "a", count: 64),
            baseSourceHash: String(repeating: "b", count: 64),
            skippedUpdateKey: skippedKey,
            sourceName: sourceName
        )
        return Script(
            id: id,
            name: id,
            version: "1.0.0",
            source: "console.log('\(id)');",
            enabled: true,
            createdAt: now,
            updatedAt: now,
            marketplace: installation
        )
    }
}
