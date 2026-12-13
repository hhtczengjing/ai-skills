import XCTest
@testable import WebViewPreview

final class MarketplaceURLPolicyTests: XCTestCase {
    func testHTTPSIsAllowed() {
        XCTAssertNoThrow(try MarketplaceURLPolicy.validate(
            URL(string: "https://example.com/marketplace.json")!
        ))
    }

    func testDebugLoopbackHTTPIsAllowed() throws {
        let urls = [
            "http://localhost:8765/alpha/manifest.json",
            "http://127.0.0.1:8765/alpha/manifest.json",
            "http://[::1]:8765/alpha/manifest.json"
        ]
        for url in urls {
            #if DEBUG
            XCTAssertNoThrow(
                try MarketplaceURLPolicy.validate(try XCTUnwrap(URL(string: url))),
                "loopback HTTP should be allowed in DEBUG: \(url)"
            )
            #else
            XCTAssertThrowsError(try MarketplaceURLPolicy.validate(URL(string: url)!))
            #endif
        }
    }

    func testNonLoopbackHTTPIsRejected() {
        let urls = [
            "http://example.com/marketplace.json",
            "http://192.168.1.20:8765/alpha/manifest.json",
            "http://10.0.0.5/marketplace.json"
        ]
        for url in urls {
            XCTAssertThrowsError(
                try MarketplaceURLPolicy.validate(URL(string: url)!),
                "non-loopback HTTP must be rejected: \(url)"
            ) { error in
                guard case MarketplaceError.insecureURL? = error as? MarketplaceError else {
                    return XCTFail("unexpected error for \(url): \(error)")
                }
            }
        }
    }

    func testInvalidSchemesAndCredentialsAreRejected() {
        XCTAssertNil(MarketplaceURLPolicy.normalize("not a url"))
        XCTAssertNil(MarketplaceURLPolicy.normalize("file:///tmp/manifest.json"))
        XCTAssertNil(MarketplaceURLPolicy.normalize("ftp://example.com/manifest.json"))
        XCTAssertNil(MarketplaceURLPolicy.normalize("https://user:pass@example.com/marketplace.json"))
        XCTAssertThrowsError(try MarketplaceURLPolicy.validate(
            URL(string: "javascript:alert(1)")!
        ))
    }
}
