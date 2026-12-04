import Foundation

/// The credentials a release signs and notarizes with, kept out of the
/// repository in a JSON file:
///
///     {
///       "signingIdentity": "Developer ID Application: …",
///       "notaryProfile": "…"
///     }
struct ReleaseIdentity: Decodable, Equatable {
    /// A Developer ID Application certificate in the keychain, made in Xcode's
    /// Settings > Accounts > Manage Certificates. List them with `security
    /// find-identity -v -p codesigning`. Only executables need one; apps are
    /// signed automatically on export.
    var signingIdentity: String?

    /// Credentials saved to the keychain under a profile name with `xcrun
    /// notarytool store-credentials <profile> --apple-id <email> --team-id
    /// <team>`, which asks for an app-specific password. Check one with `xcrun
    /// notarytool history --keychain-profile <profile>`.
    var notaryProfile: String

    static func load(file: URL) throws -> ReleaseIdentity {
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw ReleaseError("Missing the release identity file, \(file.path).")
        }
        return try decode(data: Data(contentsOf: file))
    }

    static func decode(data: Data) throws -> ReleaseIdentity {
        try JSONDecoder().decode(ReleaseIdentity.self, from: data)
    }
}
