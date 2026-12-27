import ArgumentParser

/// The options every project's release command takes. Include them in a
/// command with `@OptionGroup`.
public struct ReleaseOptions: ParsableArguments {
    @Option(help: ArgumentHelp(
        "the release identity file, relative to the repository root",
        valueName: "path",
    ))
    var identity = "release-identity.json"

    @Option(help: ArgumentHelp(
        "the git remote to release to, if the repository has more than one",
        valueName: "remote",
    ))
    var remote: String?

    @Flag(help: "do everything but tag and publish")
    var dryRun = false

    @Flag(help: "show the output of each step's commands")
    var verbose = false

    public init() {}
}
