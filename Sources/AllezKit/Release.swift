import Foundation

/// A problem that stops the release.
public struct ReleaseError: Error, CustomStringConvertible {
    public var description: String

    public init(_ description: String) {
        self.description = description
    }
}

/// Releases a project: checks the repository, tests, builds, signs,
/// notarizes, tags, and publishes to GitHub.
public struct Release {
    var project: Project
    var options: ReleaseOptions

    var verbose: Bool { options.verbose }

    public init(project: Project, options: ReleaseOptions) {
        self.project = project
        self.options = options
    }

    public func run() async throws {
        let repository = URL(
            filePath: try await outputOf(command: ["git", "rev-parse", "--show-toplevel"]),
        )
        let releaseDirectory = repository.appending(path: "release")

        log("Checking tools")
        try checkTools()
        try await checkArchitectures()

        let identity = try ReleaseIdentity.load(
            file: repository.appending(path: options.identity),
        )
        let version = try await readVersion(repository: repository)
        let tag = "v\(version)"
        print("Releasing \(project.name) \(version)")

        log("Checking the repository")
        let remote = try await findRemote(repository: repository)
        try await checkRepository(repository: repository, remote: remote, tag: tag)
        let notes = try Changelog.notes(repository: repository, version: version)
        let extraFiles = try project.extraReleaseFiles(repository)

        if let testCommand = project.testCommand {
            log("Testing")
            try await runCommand(
                testCommand(releaseDirectory.appending(path: "build/test")),
                directory: repository,
                verbose: verbose,
            )
        }

        var artifacts: [Artifact] = []
        for product in project.products {
            switch product {
            case let .swiftPMExecutable(packagePath, product, architectures, minimumMacOS):
                for architecture in architectures {
                    artifacts.append(try await makeExecutableArtifact(
                        package: repository.appending(path: packagePath),
                        product: product,
                        architecture: architecture,
                        minimumMacOS: minimumMacOS,
                        version: version,
                        identity: identity,
                        releaseDirectory: releaseDirectory,
                    ))
                }
            case let .xcodeApp(projectPath, scheme):
                artifacts.append(try await makeAppArtifact(
                    xcodeProject: repository.appending(path: projectPath),
                    scheme: scheme,
                    version: version,
                    identity: identity,
                    releaseDirectory: releaseDirectory,
                ))
            }
        }

        guard !options.dryRun else {
            let zips = artifacts.map { $0.zip.path }.joined(separator: ", ")
            print("Dry run: made \(zips); not publishing.")
            return
        }
        let releaseURL = try await publish(
            files: artifacts.flatMap { [$0.zip, $0.checksum] } + extraFiles,
            notes: notes,
            version: version,
            tag: tag,
            repository: repository,
            remote: remote,
        )
        print("Published the release, \(tag), on GitHub: \(releaseURL)")
    }

    /// A signed, notarized build, as published.
    struct Artifact {
        var zip: URL
        var checksum: URL
    }

    // MARK: - Checks

    /// Checks that the tools the release runs are on `PATH`.
    func checkTools() throws {
        var tools = ["git", "ditto", "xcrun", "shasum", "gh"]
        for product in project.products {
            switch product {
            case .swiftPMExecutable:
                tools += ["arch", "swift", "lipo", "codesign"]
            case .xcodeApp:
                tools += ["xcodebuild"]
            }
        }
        switch project.versionSource {
        case .xcconfig,
             .swiftConstant:
            break
        case .xcodeProject:
            tools += ["xcodebuild"]
        }
        tools += project.testTools

        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let directories = path.split(separator: ":").map { String($0) }
        for tool in Set(tools).sorted() {
            let isOnPath = directories.contains { directory in
                FileManager.default.isExecutableFile(atPath: "\(directory)/\(tool)")
            }
            guard isOnPath else {
                throw ReleaseError("Couldn't find \(tool) on PATH.")
            }
        }
    }

    /// Checks that this Mac can run each architecture an executable is built
    /// for, because builds run their own tools for that architecture.
    func checkArchitectures() async throws {
        for product in project.products {
            switch product {
            case let .swiftPMExecutable(_, _, architectures, _):
                for architecture in architectures {
                    try await checkArchitecture(architecture)
                }
            case .xcodeApp:
                break
            }
        }
    }

    private func checkArchitecture(_ architecture: Architecture) async throws {
        do {
            try await runCommand(
                ["arch", "-\(architecture.rawValue)", "/usr/bin/true"],
                verbose: verbose,
            )
        } catch is CommandFailedError {
            switch architecture {
            case .arm64:
                throw ReleaseError("Building for arm64 needs an Apple silicon Mac.")
            case .x86_64:
                throw ReleaseError(
                    "Building for x86_64 needs Rosetta. To install it, run "
                        + "`softwareupdate --install-rosetta`.",
                )
            }
        }
    }

    /// Returns the version declared in the project's version source.
    func readVersion(repository: URL) async throws -> String {
        let source = project.versionSource
        let version: String?
        switch source {
        case let .xcconfig(path, key):
            let contents = try String(
                contentsOf: repository.appending(path: path),
                encoding: .utf8,
            )
            version = VersionSource.parseXcconfig(contents: contents, key: key)
        case let .swiftConstant(path, name):
            let contents = try String(
                contentsOf: repository.appending(path: path),
                encoding: .utf8,
            )
            version = VersionSource.parseSwiftConstant(source: contents, name: name)
        case let .xcodeProject(path, scheme):
            version = try await xcodeBuildSettings(
                xcodeProject: repository.appending(path: path),
                scheme: scheme,
            )["MARKETING_VERSION"]
        }
        guard let version else {
            throw ReleaseError("Couldn't find \(source.location).")
        }
        return version
    }

    /// Returns `options.remote`, if it was given and exists, or else the
    /// repository's only remote.
    func findRemote(repository: URL) async throws -> String {
        let remotes = try await outputOf(command: ["git", "remote"], directory: repository)
            .split(separator: "\n")
            .map { String($0) }

        if let remote = options.remote {
            guard remotes.contains(remote) else {
                throw ReleaseError("There's no remote named \(remote).")
            }
            return remote
        }
        guard remotes.count == 1 else {
            throw ReleaseError("The repository has \(remotes.count) remotes; pass --remote.")
        }
        return remotes[0]
    }

    /// Checks that the repository is on a clean `main` matching `remote`'s,
    /// and that `tag` hasn't been used, by a tag or a GitHub release.
    func checkRepository(repository: URL, remote: String, tag: String) async throws {
        let git = { (arguments: [String]) in
            try await outputOf(command: ["git"] + arguments, directory: repository)
        }

        guard try await git(["rev-parse", "--abbrev-ref", "HEAD"]) == "main" else {
            throw ReleaseError("Releases must come from main.")
        }

        guard try await git(["status", "--porcelain"]).isEmpty else {
            throw ReleaseError("The working tree has uncommitted changes.")
        }

        _ = try await git(["fetch", remote, "main", "--tags"])
        let head = try await git(["rev-parse", "HEAD"])
        let remoteMain = try await git(["rev-parse", "\(remote)/main"])
        guard head == remoteMain else {
            throw ReleaseError("main doesn't match \(remote)/main.")
        }

        let bump = "bump \(project.versionSource.location)."
        guard try await git(["tag", "--list", tag]).isEmpty else {
            throw ReleaseError("The tag \(tag) already exists; \(bump)")
        }

        let releaseTags = try await outputOf(
            command: [
                "gh",
                "release",
                "list",
                "--limit",
                "1000",
                "--json",
                "tagName",
                "--jq",
                ".[].tagName",
            ],
            directory: repository,
        )
        guard !releaseTags.split(separator: "\n").contains(Substring(tag)) else {
            throw ReleaseError("A GitHub release for \(tag) already exists; \(bump)")
        }
    }

    // MARK: - Executables

    /// Builds, signs, and notarizes an executable for `architecture`, in
    /// `releaseDirectory`.
    func makeExecutableArtifact(
        package: URL,
        product: String,
        architecture: Architecture,
        minimumMacOS: String,
        version: String,
        identity: ReleaseIdentity,
        releaseDirectory: URL,
    ) async throws -> Artifact {
        let architecture = architecture.rawValue
        guard let signingIdentity = identity.signingIdentity else {
            throw ReleaseError("The release identity has no signingIdentity.")
        }

        log("Building for \(architecture)")
        let build = [
            "swift",
            "build",
            "-c",
            "release",
            "--product",
            product,
            "--triple",
            "\(architecture)-apple-macosx\(minimumMacOS)",
            "--scratch-path",
            releaseDirectory.appending(path: "build/\(architecture)").path,
        ]
        try await runCommand(build, directory: package, verbose: verbose)
        let binPath = try await outputOf(
            command: build + ["--show-bin-path"],
            directory: package,
        )
        let binary = URL(filePath: binPath).appending(path: product)

        let builtVersion = try await outputOf(command: [binary.path, "--version"])
        guard builtVersion == version else {
            throw ReleaseError("The build says it's version \(builtVersion), not \(version).")
        }
        let builtArchitectures = try await outputOf(command: ["lipo", "-archs", binary.path])
        guard builtArchitectures == architecture else {
            throw ReleaseError(
                "\(product) was built for \(builtArchitectures), not \(architecture).",
            )
        }

        let libraries = try await outputOf(command: [
            "xcrun",
            "swift-stdlib-tool",
            "--print",
            "--platform",
            "macosx",
            "--scan-executable",
            binary.path,
        ])
        guard libraries.isEmpty else {
            throw ReleaseError(
                "\(product) needs libraries that macOS \(minimumMacOS) lacks; raise its "
                    + "minimumMacOS.\n\(libraries)",
            )
        }

        let architectureDirectory = releaseDirectory.appending(path: architecture)
        try? FileManager.default.removeItem(at: architectureDirectory)
        try FileManager.default.createDirectory(
            at: architectureDirectory,
            withIntermediateDirectories: true,
        )
        let signedBinary = architectureDirectory.appending(path: product)
        try FileManager.default.copyItem(at: binary, to: signedBinary)

        log("Signing for \(architecture)")
        try await runCommand([
            "codesign",
            "--sign",
            signingIdentity,
            "--options",
            "runtime",
            "--timestamp",
            "--force",
            signedBinary.path,
        ], verbose: verbose)
        try await runCommand([
            "codesign",
            "--verify",
            "--strict",
            "--verbose=2",
            signedBinary.path,
        ], verbose: verbose)

        log("Notarizing for \(architecture)")
        let zip = releaseDirectory.appending(
            path: "\(project.name)-\(version)-macos-\(architecture).zip",
        )
        try? FileManager.default.removeItem(at: zip)
        try await runCommand([
            "ditto",
            "-c",
            "-k",
            // Leave out extended attributes, which ditto otherwise stores as a
            // ._<product> file that unzip extracts. The signature is in the
            // binary itself.
            "--norsrc",
            signedBinary.path,
            zip.path,
        ], verbose: verbose)
        try await notarize(zip: zip, identity: identity)

        return Artifact(zip: zip, checksum: try await writeChecksum(zip: zip))
    }

    // MARK: - Apps

    /// Archives an app, exports it for Developer ID, and notarizes and staples
    /// it, in `releaseDirectory`.
    func makeAppArtifact(
        xcodeProject: URL,
        scheme: String,
        version: String,
        identity: ReleaseIdentity,
        releaseDirectory: URL,
    ) async throws -> Artifact {
        let settings = try await xcodeBuildSettings(xcodeProject: xcodeProject, scheme: scheme)
        guard let teamID = settings["DEVELOPMENT_TEAM"] else {
            throw ReleaseError("The project has no DEVELOPMENT_TEAM.")
        }
        guard let appName = settings["FULL_PRODUCT_NAME"] else {
            throw ReleaseError("The project has no FULL_PRODUCT_NAME.")
        }

        let buildDirectory = releaseDirectory.appending(path: "build")
        let archive = buildDirectory.appending(path: "\(scheme).xcarchive")
        let exportDirectory = buildDirectory.appending(path: "export")
        let app = releaseDirectory.appending(path: appName)
        for item in [archive, exportDirectory, app] {
            try? FileManager.default.removeItem(at: item)
        }
        try FileManager.default.createDirectory(
            at: buildDirectory,
            withIntermediateDirectories: true,
        )

        log("Archiving")
        try await runCommand([
            "xcodebuild",
            "archive",
            "-project",
            xcodeProject.path,
            "-scheme",
            scheme,
            "-configuration",
            "Release",
            "-destination",
            "generic/platform=macOS",
            "-archivePath",
            archive.path,
            "-derivedDataPath",
            buildDirectory.appending(path: "DerivedData").path,
            "-allowProvisioningUpdates",
            // Otherwise, build plugins fail until they're trusted in Xcode.
            "-skipPackagePluginValidation",
        ], verbose: verbose)

        // Automatic signing picks the Developer ID identity from the export
        // method, and -allowProvisioningUpdates fetches the profile that
        // carries any entitlements.
        log("Exporting for Developer ID")
        let exportOptions = buildDirectory.appending(path: "ExportOptions.plist")
        let exportOptionsPlist: [String: String] = [
            "method": "developer-id",
            "teamID": teamID,
            "signingStyle": "automatic",
            "destination": "export",
        ]
        try PropertyListSerialization
            .data(fromPropertyList: exportOptionsPlist, format: .xml, options: 0)
            .write(to: exportOptions)
        try await runCommand([
            "xcodebuild",
            "-exportArchive",
            "-archivePath",
            archive.path,
            "-exportOptionsPlist",
            exportOptions.path,
            "-exportPath",
            exportDirectory.path,
            "-allowProvisioningUpdates",
        ], verbose: verbose)
        try FileManager.default.moveItem(at: exportDirectory.appending(path: appName), to: app)

        log("Notarizing")
        let zip = releaseDirectory.appending(path: "\(project.name)-\(version)-macos.zip")
        try await zipApp(app: app, zip: zip)
        try await notarize(zip: zip, identity: identity)

        // Zip again once stapled, so what ships carries the ticket.
        log("Stapling")
        try await runCommand(["xcrun", "stapler", "staple", app.path], verbose: verbose)
        try await zipApp(app: app, zip: zip)

        return Artifact(zip: zip, checksum: try await writeChecksum(zip: zip))
    }

    /// Returns the Release build settings of `scheme` in `xcodeProject`.
    func xcodeBuildSettings(xcodeProject: URL, scheme: String) async throws -> [String: String] {
        let json = try await outputOf(command: [
            "xcodebuild",
            "-showBuildSettings",
            "-json",
            "-project",
            xcodeProject.path,
            "-scheme",
            scheme,
            "-configuration",
            "Release",
        ])
        struct Target: Decodable {
            var buildSettings: [String: String]
        }
        let targets = try JSONDecoder().decode([Target].self, from: Data(json.utf8))
        return targets.first?.buildSettings ?? [:]
    }

    /// Zips `app` to `zip`, replacing any zip already there.
    func zipApp(app: URL, zip: URL) async throws {
        try? FileManager.default.removeItem(at: zip)
        try await runCommand(
            ["ditto", "-c", "-k", "--keepParent", app.path, zip.path],
            verbose: verbose,
        )
    }

    // MARK: - Notarizing and publishing

    /// Submits `zip` for notarization, and waits for it to be accepted.
    func notarize(zip: URL, identity: ReleaseIdentity) async throws {
        let submission = try await withProgressDots {
            try await outputOf(command: [
                "xcrun",
                "notarytool",
                "submit",
                zip.path,
                "--keychain-profile",
                identity.notaryProfile,
                "--wait",
                "--output-format",
                "json",
            ])
        }
        struct Submission: Decodable {
            var id: String
            var status: String
        }
        let result = try JSONDecoder().decode(Submission.self, from: Data(submission.utf8))
        guard result.status == "Accepted" else {
            try? await runCommand([
                "xcrun",
                "notarytool",
                "log",
                result.id,
                "--keychain-profile",
                identity.notaryProfile,
            ], verbose: verbose)
            throw ReleaseError("Notarization ended as \(result.status).")
        }
    }

    /// Writes a SHA-256 checksum file for `zip`, and returns it.
    func writeChecksum(zip: URL) async throws -> URL {
        let checksum = try await outputOf(
            command: ["shasum", "-a", "256", zip.lastPathComponent],
            directory: zip.deletingLastPathComponent(),
        )
        let checksumFile = zip.appendingPathExtension("sha256")
        try (checksum + "\n").write(to: checksumFile, atomically: true, encoding: .utf8)
        return checksumFile
    }

    /// Tags the release `tag`, pushes the tag to `remote`, creates a GitHub
    /// release of `files`, and returns the release's URL. Any `notes` go above
    /// those GitHub generates.
    func publish(
        files: [URL],
        notes: String?,
        version: String,
        tag: String,
        repository: URL,
        remote: String,
    ) async throws -> String {
        log("Tagging \(tag)")
        try await runCommand(
            ["git", "tag", "-a", tag, "-m", "\(project.name) \(version)"],
            directory: repository,
            verbose: verbose,
        )
        try await runCommand(["git", "push", remote, tag], directory: repository, verbose: verbose)

        log("Creating a GitHub release")
        // gh prints the new release's URL.
        return try await withProgressDots {
            try await outputOf(
                command: ["gh", "release", "create", tag]
                    + files.map { $0.path }
                    + ["--title", tag, "--generate-notes"]
                    + (notes.map { ["--notes", $0] } ?? []),
                directory: repository,
            )
        }
    }
}
