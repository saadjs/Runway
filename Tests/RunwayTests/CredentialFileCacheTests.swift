import Foundation
import XCTest
@testable import Runway

final class CredentialFileCacheTests: XCTestCase {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
    }

    func testReadsOnceAndInvalidatesOnEditReplacementAndDeletion() throws {
        let cache = CredentialFileCache<String>()
        var parses = 0
        func read() -> String? {
            cache.load(at: file) {
                parses += 1
                return String(data: $0, encoding: .utf8)
            }
        }
        XCTAssertNil(read())
        try Data("a".utf8).write(to: file)
        XCTAssertEqual(read(), "a")
        XCTAssertEqual(read(), "a")
        XCTAssertEqual(parses, 1)
        try Data("b".utf8).write(to: file, options: .atomic)
        XCTAssertEqual(read(), "b")
        try Data("cc".utf8).write(to: file)
        XCTAssertEqual(read(), "cc")
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(read())
        XCTAssertEqual(parses, 3)
    }

    func testRotatedCodexTokensNeverReplaceAnotherLogin() throws {
        let other = Data(#"{"tokens":{"access_token":"other","account_id":"second"}}"#.utf8)
        try other.write(to: file)
        let old = CodexAuth.Credentials(accessToken: "old", refreshToken: "a", accountId: "first")
        let new = CodexAuth.Credentials(accessToken: "new", refreshToken: "b", accountId: "first")
        let result = try CodexAuth.writeBack(new, replacing: old, newIDToken: nil, to: file)
        XCTAssertEqual(result.accountId, "second")
        XCTAssertEqual(try Data(contentsOf: file), other)
    }
}
