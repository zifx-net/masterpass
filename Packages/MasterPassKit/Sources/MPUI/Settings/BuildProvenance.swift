import Foundation

/// Build provenance metadata embedded at compile time so users can verify this binary
/// against the exact Git commit, Tag, and GitHub Release Mach-O SHA-256.
public struct BuildProvenance: Sendable, Equatable {
    /// Updated automatically by `scripts/bump-version.sh` and `scripts/build-and-hash.sh`.
    public static let injectedCommitHash = "25ddabea54ad"
    /// Updated automatically by `scripts/bump-version.sh` and `scripts/build-and-hash.sh`.
    public static let injectedGitTag = "v1.0.2"
    /// Public source-available repository URL (replace `OWNER` before the first public release).
    public static let repositoryURLString = "https://github.com/zifx-net/masterpass"

    public let version: String
    public let build: String
    public let commitHash: String
    public let gitTag: String
    public let repositoryURLString: String

    public init(version: String, build: String, commitHash: String = BuildProvenance.injectedCommitHash,
                gitTag: String = BuildProvenance.injectedGitTag,
                repositoryURLString: String = BuildProvenance.repositoryURLString) {
        self.version = version
        self.build = build
        self.commitHash = commitHash
        self.gitTag = gitTag
        self.repositoryURLString = repositoryURLString
    }

    /// Reads `CFBundleShortVersionString` and `CFBundleVersion` from `bundle` alongside injected git info.
    public static func current(bundle: Bundle = .main) -> BuildProvenance {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return BuildProvenance(version: version, build: build)
    }

    /// Display tag (`vX.Y.Z`), falling back to `"v\(version)"` when built outside a tagged commit.
    public var displayTag: String { gitTag.isEmpty ? "v\(version)" : gitTag }

    public var repositoryURL: URL? { URL(string: repositoryURLString) }

    /// Direct GitHub Release / Tag URL for this build.
    public var tagURL: URL? { URL(string: "\(repositoryURLString)/releases/tag/\(displayTag)") }

    /// Direct commit URL on GitHub (`nil` for local uninjected `"dev"` builds).
    public var commitURL: URL? {
        guard commitHash != "dev", !commitHash.isEmpty else { return nil }
        return URL(string: "\(repositoryURLString)/commit/\(commitHash)")
    }
}
