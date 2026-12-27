import Foundation

/// Release notes from a project's `CHANGELOG.md`, which has a `## <version>`
/// heading for each release.
enum Changelog {
    /// Returns the notes for `version`, or nil if there's no changelog.
    static func notes(repository: URL, version: String) throws -> String? {
        let file = repository.appending(path: "CHANGELOG.md")
        guard FileManager.default.fileExists(atPath: file.path) else {
            return nil
        }
        let contents = try String(contentsOf: file, encoding: .utf8)
        guard let notes = parseNotes(contents: contents, version: version) else {
            throw ReleaseError("CHANGELOG.md has no notes under \"## \(version)\".")
        }
        return notes
    }

    /// Returns what's under the heading for `version`, if there's anything.
    /// The heading can have more after the version, such as a date.
    static func parseNotes(contents: String, version: String) -> String? {
        let notes = contents.components(separatedBy: .newlines)
            .drop { headingVersion(line: $0) != version }
            .dropFirst()
            .prefix { !$0.hasPrefix("## ") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.isEmpty ? nil : notes
    }

    private static func headingVersion(line: String) -> String? {
        guard line.hasPrefix("## ") else {
            return nil
        }
        return line.split(separator: " ").dropFirst().first.map { String($0) }
    }
}
