import Foundation
import Testing
@testable import AllezKit

@Test
func parsesXcconfig() {
    let contents = """
    // Comment
    CURRENT_PROJECT_VERSION = 7
    MARKETING_VERSION = 1.2.3
    """
    #expect(VersionSource.parseXcconfig(contents: contents, key: "MARKETING_VERSION") == "1.2.3")
    #expect(VersionSource.parseXcconfig(contents: contents, key: "OTHER") == nil)
}

@Test
func parsesSwiftConstant() {
    let source = """
    /// The version.
    let version = "0.3.0"
    """
    #expect(VersionSource.parseSwiftConstant(source: source, name: "version") == "0.3.0")
    #expect(VersionSource.parseSwiftConstant(source: "let version = \"\"", name: "version") == nil)
    #expect(VersionSource.parseSwiftConstant(source: source, name: "other") == nil)
}

@Test
func decodesIdentity() throws {
    let full = try ReleaseIdentity.decode(data: Data("""
    {"signingIdentity": "A", "notaryProfile": "p"}
    """.utf8))
    #expect(full == ReleaseIdentity(signingIdentity: "A", notaryProfile: "p"))

    let notaryOnly = try ReleaseIdentity.decode(data: Data(#"{"notaryProfile": "p"}"#.utf8))
    #expect(notaryOnly == ReleaseIdentity(signingIdentity: nil, notaryProfile: "p"))

    #expect(throws: (any Error).self) {
        try ReleaseIdentity.decode(data: Data(#"{"signingIdentity": "A"}"#.utf8))
    }
}
