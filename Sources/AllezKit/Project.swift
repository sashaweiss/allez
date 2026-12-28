import ArgumentParser
import Foundation

/// A project to release: what it builds, where its version lives, and how
/// it's tested. Paths are relative to the repository root.
public struct Project: Sendable {
    /// The project's name, used in tag messages.
    public let name: String

    public let versionSource: VersionSource

    /// What to build, in order. All of it goes in one GitHub release.
    public let products: [Product]

    /// The command that tests the project, run from the repository root before
    /// building. It's given a directory to build tests in, apart from the
    /// release build.
    public let testCommand: (@Sendable (_ buildDirectory: URL) -> [String])?

    /// Tools the tests need on `PATH`, besides those the release itself needs.
    public let testTools: [String]

    /// Files to attach to the GitHub release besides the artifacts, given the
    /// repository root. Found before building, so missing files fail early.
    public let extraReleaseFiles: @Sendable (_ repository: URL) throws -> [URL]

    public init(
        name: String,
        versionSource: VersionSource,
        products: [Product],
        testCommand: (@Sendable (_ buildDirectory: URL) -> [String])? = nil,
        testTools: [String] = [],
        extraReleaseFiles: @escaping @Sendable (_ repository: URL) throws -> [URL] = { _ in [] },
    ) {
        self.name = name
        self.versionSource = versionSource
        self.products = products
        self.testCommand = testCommand
        self.testTools = testTools
        self.extraReleaseFiles = extraReleaseFiles
    }

    /// A configuration for the project's release command.
    public var commandConfiguration: CommandConfiguration {
        CommandConfiguration(
            commandName: "\(name)-release",
            abstract: "Builds, signs, notarizes, and publishes a release of \(name).",
            discussion: """
            The version comes from \(versionSource.location). The release is \
            tagged v<version>, and published to GitHub. Builds and artifacts go \
            in release/. If there's a CHANGELOG.md, the release's notes come from \
            its "## <version>" section.
            """,
        )
    }
}

// MARK: -

/// A descriptive wrapper around an artifact attached to a GitHub release.
public struct Product: Sendable {
    /// File name for the zip (without `.zip`).
    public let fileName: @Sendable (_ version: String) -> String

    /// The display name for this zip in the GitHub release.
    public let displayName: String?

    public let artifact: Artifact

    public init(
        fileName: @escaping @Sendable (_ version: String) -> String,
        displayName: String? = nil,
        artifact: Artifact,
    ) {
        self.fileName = fileName
        self.displayName = displayName
        self.artifact = artifact
    }
}

// MARK: -

/// A built artifact attached to a release.
public enum Artifact: Sendable {
    /// A command-line executable built with SwiftPM, and signed with the
    /// identity's `signingIdentity`. It must print its version for
    /// `--version`.
    ///
    /// Swift code may need libraries that macOS lacked before 26. Those aren't
    /// included, so an executable that needs them can't have a lower
    /// `minimumMacOS`.
    case swiftPMExecutable(
        packagePath: String,
        product: String,
        architecture: Architecture,
        minimumMacOS: String = "26.0",
    )

    /// A Mac app archived with xcodebuild, exported for Developer ID with
    /// automatic signing, and stapled.
    case xcodeApp(projectPath: String, scheme: String)
}

// MARK: -

/// A Mac architecture, by the name `swift build` and `lipo` use.
public enum Architecture: String, Sendable {
    case arm64
    case x86_64
}

// MARK: -

/// Where a project's version is declared.
public enum VersionSource: Sendable {
    /// A `<key> = <version>` setting in an xcconfig file.
    case xcconfig(path: String, key: String)

    /// A `let <name> = "<version>"` declaration in a Swift file.
    case swiftConstant(path: String, name: String)

    /// The `MARKETING_VERSION` of an Xcode project's Release configuration.
    case xcodeProject(path: String, scheme: String)

    /// Where to bump the version, for messages.
    var location: String {
        switch self {
        case let .xcconfig(path, key):
            "\(key) in \(path)"
        case let .swiftConstant(path, name):
            "`let \(name)` in \(path)"
        case let .xcodeProject(path, _):
            "MARKETING_VERSION in \(path)"
        }
    }

    /// Returns the value of `key` in xcconfig `contents`, if it's set.
    static func parseXcconfig(contents: String, key: String) -> String? {
        for line in contents.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if
                parts.count == 2,
                parts[0].trimmingCharacters(in: .whitespaces) == key
            {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// Returns the string `name` is declared as in Swift `source`, if it is.
    static func parseSwiftConstant(source: String, name: String) -> String? {
        let prefix = "let \(name) = \""
        for line in source.split(separator: "\n") {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(prefix), line.hasSuffix("\"") else {
                continue
            }
            let value = line.dropFirst(prefix.count).dropLast()
            if !value.isEmpty {
                return String(value)
            }
        }
        return nil
    }
}
