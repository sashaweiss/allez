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

@Test
func parsesChangelog() {
    let contents = """
    # Changelog

    ## 0.3.0 (2026-12-27)

    - One

    ### Fixes

    - Two

    ## 0.2.0

    ## 0.1.0
    - Three
    """
    let notes = { (version: String) in
        Changelog.parseNotes(contents: contents, version: version)
    }
    #expect(notes("0.3.0") == "- One\n\n### Fixes\n\n- Two")
    #expect(notes("0.2.0") == nil)
    #expect(notes("0.1.0") == "- Three")
    #expect(notes("0.1") == nil)
}

@Test
func findsChangelog() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(try Changelog.notes(repository: directory, version: "1.0.0") == nil)

    let file = directory.appending(path: "CHANGELOG.md")
    try "## 1.0.0\n- One\n".write(to: file, atomically: true, encoding: .utf8)
    #expect(try Changelog.notes(repository: directory, version: "1.0.0") == "- One")
    #expect(throws: ReleaseError.self) {
        try Changelog.notes(repository: directory, version: "1.1.0")
    }
}

@Test
func labelsAssets() {
    let zip = URL(filePath: "/tmp/foo-1.0.0.zip")
    #expect(Release.assetArgument(file: zip, displayName: nil) == "/tmp/foo-1.0.0.zip")
    #expect(Release.assetArgument(file: zip, displayName: "Foo for Mac")
        == "/tmp/foo-1.0.0.zip#Foo for Mac")
}
