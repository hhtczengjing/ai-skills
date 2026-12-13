import XCTest
@testable import WebViewPreview

final class SemanticVersionTests: XCTestCase {
    func testNumericComponentsCompareNumerically() {
        XCTAssertLessThan(try XCTUnwrap(SemanticVersion("1.9.0")),
                          try XCTUnwrap(SemanticVersion("1.10.0")))
        XCTAssertEqual(SemanticVersion("1.0"), SemanticVersion("1.0.0"))
        XCTAssertGreaterThan(SemanticVersion("2.0.1")!, SemanticVersion("2.0")!)
    }

    func testPrereleasePrecedence() {
        let alpha = SemanticVersion("1.0.0-alpha.1")
        let beta = SemanticVersion("1.0.0-beta.2")
        let release = SemanticVersion("1.0.0")
        XCTAssertLessThan(alpha!, beta!)
        XCTAssertLessThan(beta!, release!)
    }

    func testBuildMetadataAndVPrefixAreIgnored() {
        XCTAssertEqual(SemanticVersion("v1.2.3+abc"), SemanticVersion("1.2.3+def"))
        XCTAssertNil(SemanticVersion("not-a-version"))
        XCTAssertNil(SemanticVersion("1..3"))
    }
}
