import XCTest
@testable import AgentCore

final class HandleNormalizerTests: XCTestCase {
    func testPhoneNumbers() {
        XCTAssertEqual(HandleNormalizer.normalize("+86 138-0013-8000"), "+8613800138000")
        XCTAssertEqual(HandleNormalizer.normalize("0086 13800138000"), "+8613800138000")
        XCTAssertEqual(HandleNormalizer.normalize("tel:+1 (415) 555-0100"), "+14155550100")
        XCTAssertEqual(HandleNormalizer.normalize("＋8613800138000"), "+8613800138000")
    }

    func testPhoneWithoutCountryCodeIsRejected() {
        XCTAssertNil(HandleNormalizer.normalize("13800138000"))
        XCTAssertNil(HandleNormalizer.normalize("+0123456789"))
        XCTAssertNil(HandleNormalizer.normalize("+86"))
        XCTAssertNil(HandleNormalizer.normalize("86+13800138000"))
        XCTAssertNil(HandleNormalizer.normalize("1069xyz"))
    }

    func testEmails() {
        XCTAssertEqual(HandleNormalizer.normalize(" Me@Example.COM "), "me@example.com")
        XCTAssertNil(HandleNormalizer.normalize("me@@example.com"))
        XCTAssertNil(HandleNormalizer.normalize("me@localhost"))
        XCTAssertNil(HandleNormalizer.normalize("@example.com"))
    }

    func testContactNeedsExactMatch() {
        let configuration = Harness.configuration()
        XCTAssertNotNil(configuration.contact(for: "+86 13800138000"))
        XCTAssertNil(configuration.contact(for: "+113800138000"))
        XCTAssertNil(configuration.contact(for: "13800138000"))
    }
}
