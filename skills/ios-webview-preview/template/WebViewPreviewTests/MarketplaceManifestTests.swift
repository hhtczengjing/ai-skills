import XCTest
@testable import WebViewPreview

final class MarketplaceManifestTests: XCTestCase {
    private let validHash = String(repeating: "a", count: 64)

    func testParsesValidPluginsAndSkipsInvalidEntries() throws {
        let root: [String: Any] = [
            "schemaVersion": 1,
            "id": "com.example.source",
            "name": "Example",
            "plugins": [
                [
                    "id": "hello",
                    "name": "Hello",
                    "version": "1.0.0",
                    "downloadURL": "plugins/hello.user.js",
                    "sha256": validHash
                ],
                [
                    "id": "broken",
                    "name": "Broken",
                    "version": "1.0.0",
                    "downloadURL": "broken.user.js"
                    // missing sha256
                ],
                [
                    "id": "hello",
                    "name": "Duplicate",
                    "version": "1.0.1",
                    "downloadURL": "hello-2.user.js",
                    "sha256": validHash
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: root)
        let manifest = try MarketplaceManifestParser.parse(data)

        XCTAssertEqual(manifest.id, "com.example.source")
        XCTAssertEqual(manifest.plugins.count, 1)
        XCTAssertEqual(manifest.plugins.first?.id, "hello")
        XCTAssertEqual(manifest.invalidPluginCount, 2)
    }

    func testRejectsUnsupportedSchema() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 99,
            "id": "com.example.source",
            "name": "Future",
            "plugins": []
        ])
        XCTAssertThrowsError(try MarketplaceManifestParser.parse(data)) { error in
            guard case MarketplaceError.unsupportedSchema(99)? = error as? MarketplaceError else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testRejectsUnsafeSourceID() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "id": "../escape",
            "name": "Bad",
            "plugins": []
        ])
        XCTAssertThrowsError(try MarketplaceManifestParser.parse(data))
    }

    func testResolvesRelativeDownloadURL() throws {
        let plugin = MarketplacePlugin(
            id: "hello",
            name: "Hello",
            version: "1.0.0",
            description: nil,
            author: nil,
            homepageURL: nil,
            downloadURL: "plugins/hello.user.js",
            sha256: validHash,
            size: nil,
            minAppVersion: nil,
            requiredNativeAPIs: nil,
            releaseNotes: nil,
            iconURL: nil,
            screenshotURLs: nil
        )
        let base = try XCTUnwrap(URL(string: "https://example.com/marketplace/manifest.json"))
        XCTAssertEqual(
            plugin.resolvedDownloadURL(relativeTo: base)?.absoluteString,
            "https://example.com/marketplace/plugins/hello.user.js"
        )
    }

    func testParsesReleaseHistoryAndSynthesizesCurrent() throws {
        let oldSHA = String(repeating: "b", count: 64)
        let root: [String: Any] = [
            "schemaVersion": 1,
            "id": "com.example.source",
            "name": "Example",
            "plugins": [[
                "id": "hello",
                "name": "Hello",
                "version": "1.1.0",
                "downloadURL": "plugins/hello-1.1.0.user.js",
                "sha256": validHash,
                "releaseNotes": "current notes",
                "releasedAt": "2026-12-10T10:00:00Z",
                "releaseHistory": [[
                    "version": "1.0.0",
                    "releasedAt": "2026-12-01T10:00:00Z",
                    "releaseNotes": "old notes",
                    "downloadURL": "plugins/hello-1.0.0.user.js",
                    "sha256": oldSHA,
                    "size": 317
                ]]
            ]]
        ]

        let manifest = try MarketplaceManifestParser.parse(
            JSONSerialization.data(withJSONObject: root)
        )
        let plugin = try XCTUnwrap(manifest.plugins.first)
        let releases = manifest.releases(for: plugin)

        XCTAssertEqual(releases.map(\.version), ["1.1.0", "1.0.0"])
        XCTAssertEqual(releases.first?.releasedAt, "2026-12-10T10:00:00Z")
        XCTAssertEqual(releases.first?.releaseNotes, "current notes")
        XCTAssertEqual(releases.last?.releaseNotes, "old notes")
        XCTAssertEqual(releases.last?.size, 317)
    }

    func testBadHistoryEntriesAreSkippedIndividually() throws {
        let root: [String: Any] = [
            "schemaVersion": 1,
            "id": "com.example.source",
            "name": "Example",
            "plugins": [[
                "id": "hello",
                "name": "Hello",
                "version": "1.1.0",
                "downloadURL": "plugins/hello-1.1.0.user.js",
                "sha256": validHash,
                "releasedAt": 123,
                "releaseHistory": [
                    [
                        "version": "1.0.0",
                        "downloadURL": "plugins/hello-1.0.0.user.js",
                        "sha256": String(repeating: "b", count: 64)
                    ],
                    [
                        "version": "0.9.0",
                        "downloadURL": "plugins/hello-0.9.0.user.js",
                        "sha256": "bad"
                    ],
                    [
                        "version": "0.8.0",
                        "downloadURL": "plugins/hello-0.8.0.user.js",
                        "sha256": validHash,
                        "size": 0
                    ],
                    [
                        "version": "0.7.0",
                        "downloadURL": "ftp://example.com/hello.user.js",
                        "sha256": validHash
                    ],
                    [
                        "version": "0.6.0",
                        "downloadURL": "plugins/hello-0.6.0.user.js",
                        "sha256": validHash,
                        "minAppVersion": "not semver"
                    ]
                ]
            ]]
        ]

        let manifest = try MarketplaceManifestParser.parse(
            JSONSerialization.data(withJSONObject: root)
        )
        XCTAssertEqual(manifest.plugins.count, 1)
        XCTAssertEqual(manifest.invalidPluginCount, 0)
        let releases = try XCTUnwrap(manifest.releasesByPluginID["hello"])
        XCTAssertEqual(releases.map(\.version), ["1.1.0", "1.0.0"])
        XCTAssertNil(releases.first?.releasedAt)
    }

    func testMistypedReleaseHistoryDoesNotInvalidateCurrentPlugin() throws {
        let root: [String: Any] = [
            "schemaVersion": 1,
            "id": "com.example.source",
            "name": "Example",
            "plugins": [[
                "id": "hello",
                "name": "Hello",
                "version": "1.0.0",
                "downloadURL": "plugins/hello.user.js",
                "sha256": validHash,
                "releaseHistory": "not an array"
            ]]
        ]

        let manifest = try MarketplaceManifestParser.parse(
            JSONSerialization.data(withJSONObject: root)
        )
        XCTAssertEqual(manifest.plugins.count, 1)
        XCTAssertEqual(manifest.releases(for: manifest.plugins[0]).count, 1)
    }

    func testReleaseDedupeSameVersionHashAndSorting() {
        let oldSHA = String(repeating: "b", count: 64)
        let newerSHA = String(repeating: "c", count: 64)
        let invalidSHA = String(repeating: "d", count: 64)
        let current = makeRelease(
            version: "1.0.0",
            sha: validHash,
            releaseNotes: "current wins"
        )
        let duplicate = makeRelease(
            version: "1.0.0",
            sha: validHash,
            releaseNotes: "duplicate dropped"
        )
        let sameVersionOtherHash = makeRelease(version: "1.0.0", sha: oldSHA)
        let newer = makeRelease(version: "2.0.0", sha: newerSHA)
        let invalid = makeRelease(version: "not-semver", sha: invalidSHA)

        let merged = MarketplaceReleaseHistory.merge(
            current: current,
            history: [duplicate, sameVersionOtherHash, newer, invalid]
        )

        XCTAssertEqual(merged.count, 4)
        XCTAssertEqual(merged.map(\.version), ["2.0.0", "1.0.0", "1.0.0", "not-semver"])
        XCTAssertEqual(merged[1].releaseNotes, "current wins")
        XCTAssertEqual(merged[2].sha256, oldSHA)
    }

    func testReleaseHistoryURLIsParsedLenientlyAndResolved() throws {
        var good = makePluginDictionary(id: "hello")
        good["releaseHistoryURL"] = "history/releases.json"
        var mistyped = makePluginDictionary(id: "other")
        mistyped["releaseHistoryURL"] = 123

        let manifest = try MarketplaceManifestParser.parse(
            JSONSerialization.data(withJSONObject: [
                "schemaVersion": 1,
                "id": "com.example.source",
                "name": "Example",
                "plugins": [good, mistyped]
            ])
        )

        XCTAssertEqual(manifest.invalidPluginCount, 0)
        XCTAssertEqual(manifest.plugins[0].releaseHistoryURL, "history/releases.json")
        XCTAssertNil(manifest.plugins[1].releaseHistoryURL)
        let manifestURL = URL(string: "https://example.com/marketplace/manifest.json")!
        XCTAssertEqual(
            manifest.plugins[0]
                .resolvedReleaseHistoryURL(relativeTo: manifestURL)?
                .absoluteString,
            "https://example.com/marketplace/history/releases.json"
        )
    }

    func testParsesRemoteHistoryAndResolvesPackageAgainstHistoryURL() throws {
        let historyURL = URL(
            string: "https://example.com/plugins/hello/release-history.json"
        )!
        let data = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "pluginID": "hello",
            "releases": [
                [
                    "version": "1.0.0",
                    "releaseNotes": "old",
                    "downloadURL": "hello-1.0.0.user.js",
                    "sha256": String(repeating: "b", count: 64),
                    "size": 317
                ],
                [
                    "version": "0.9.0",
                    "downloadURL": "broken.user.js"
                    // missing sha256
                ]
            ]
        ])

        let releases = try MarketplaceManifestParser.parseRemoteReleaseHistory(
            data,
            expectedPluginID: "hello",
            baseURL: historyURL
        )
        XCTAssertEqual(releases.count, 1)
        XCTAssertEqual(releases.first?.version, "1.0.0")
        XCTAssertEqual(
            releases.first?.downloadURL,
            "https://example.com/plugins/hello/hello-1.0.0.user.js"
        )
    }

    func testRemoteHistoryAcceptsBareArrayAndReleaseHistoryAlias() throws {
        let release = makeRemoteReleaseDictionary()
        let historyURL = URL(string: "https://example.com/history.json")!

        let bareArray = try JSONSerialization.data(withJSONObject: [release])
        let bareReleases = try MarketplaceManifestParser.parseRemoteReleaseHistory(
            bareArray,
            expectedPluginID: "hello",
            baseURL: historyURL
        )
        XCTAssertEqual(bareReleases.count, 1)

        let alias = try JSONSerialization.data(withJSONObject: [
            "releaseHistory": [release]
        ])
        let aliasReleases = try MarketplaceManifestParser.parseRemoteReleaseHistory(
            alias,
            expectedPluginID: "hello",
            baseURL: historyURL
        )
        XCTAssertEqual(aliasReleases.count, 1)
    }

    func testRemoteHistoryRejectsMismatchUnsupportedSchemaAndAllInvalidEntries() throws {
        let historyURL = URL(string: "https://example.com/history.json")!
        let mismatch = try JSONSerialization.data(withJSONObject: [
            "pluginID": "other",
            "releases": []
        ])
        XCTAssertThrowsError(try MarketplaceManifestParser.parseRemoteReleaseHistory(
            mismatch,
            expectedPluginID: "hello",
            baseURL: historyURL
        ))

        let future = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 2,
            "releases": []
        ])
        XCTAssertThrowsError(try MarketplaceManifestParser.parseRemoteReleaseHistory(
            future,
            expectedPluginID: "hello",
            baseURL: historyURL
        ))

        let invalid = try JSONSerialization.data(withJSONObject: [
            ["version": "1.0.0", "downloadURL": "hello.user.js"]
        ])
        XCTAssertThrowsError(try MarketplaceManifestParser.parseRemoteReleaseHistory(
            invalid,
            expectedPluginID: "hello",
            baseURL: historyURL
        ))
    }

    func testReleaseHistoryCacheRoundTrip() throws {
        let release = makeRelease(version: "1.0.0", sha: validHash)
        let cache = MarketplaceReleaseHistoryCache(
            releaseHistoryURL: "https://example.com/history.json",
            releases: [release]
        )
        let data = try JSONEncoder().encode(cache)
        let decoded = try JSONDecoder().decode(
            MarketplaceReleaseHistoryCache.self,
            from: data
        )
        XCTAssertEqual(decoded, cache)
    }

    private func makePluginDictionary(id: String) -> [String: Any] {
        [
            "id": id,
            "name": "Hello",
            "version": "1.0.0",
            "downloadURL": "plugins/hello.user.js",
            "sha256": validHash
        ]
    }

    private func makeRemoteReleaseDictionary() -> [String: Any] {
        [
            "version": "1.0.0",
            "downloadURL": "hello-1.0.0.user.js",
            "sha256": validHash
        ]
    }

    private func makeRelease(
        version: String,
        sha: String,
        releaseNotes: String? = nil
    ) -> MarketplaceRelease {
        MarketplaceRelease(
            version: version,
            releasedAt: nil,
            releaseNotes: releaseNotes,
            downloadURL: "plugins/hello.user.js",
            sha256: sha,
            size: nil,
            minAppVersion: nil,
            requiredNativeAPIs: nil
        )
    }
}
