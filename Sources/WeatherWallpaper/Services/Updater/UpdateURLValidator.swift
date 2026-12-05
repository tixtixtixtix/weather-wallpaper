import Foundation

/// Strict URL validator enforcing HTTPS, default port, no embedded credentials,
/// parser consistency between `URL` and `URLComponents`, and exact GitHub host allowlists.
enum UpdateURLValidator {
    enum EndpointKind: Equatable, Sendable {
        case api
        case webLatestReleaseCheck
        case initialAssetDownload
        case redirectedAssetDownload
    }

    @discardableResult
    static func validate(_ url: URL, for kind: EndpointKind) throws -> URL {
        let raw = url.absoluteString
        guard !raw.isEmpty,
              !raw.contains("\\"),
              raw.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }) else {
            throw UpdateError.disallowedURL("malformed characters")
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw UpdateError.disallowedURL("unparseable URL")
        }

        // Enforce HTTPS strictly on both URL and URLComponents.
        guard url.scheme?.lowercased() == "https",
              components.scheme?.lowercased() == "https" else {
            throw UpdateError.disallowedURL("non-HTTPS scheme")
        }

        // Forbid embedded credentials (e.g. https://github.com@evil.example/...).
        guard url.user == nil, url.password == nil,
              components.user == nil, components.password == nil else {
            throw UpdateError.disallowedURL("embedded credentials not permitted")
        }

        // Allow only implicit default HTTPS port or explicit 443.
        if let port = url.port ?? components.port, port != 443 {
            throw UpdateError.disallowedURL("non-standard port \(port)")
        }

        // Require exact, matching ASCII host without trailing dots or wildcards.
        guard let urlHost = url.host,
              let compHost = components.host,
              !urlHost.isEmpty,
              urlHost.lowercased() == compHost.lowercased(),
              !urlHost.hasSuffix("."),
              !urlHost.contains("..") else {
            throw UpdateError.disallowedURL("invalid host")
        }

        let normalizedHost = urlHost.lowercased()

        switch kind {
        case .api:
            guard UpdatePolicy.allowedAPIHosts.contains(normalizedHost) else {
                throw UpdateError.disallowedURL("host \(normalizedHost) not allowed for GitHub API")
            }
            let expectedPrefix = "/repos/\(UpdatePolicy.owner.lowercased())/\(UpdatePolicy.repository.lowercased())/releases"
            let path = components.path.lowercased()
            guard path.hasPrefix(expectedPrefix),
                  !hasPathTraversalSegment(in: components.path) else {
                throw UpdateError.disallowedURL("unexpected API path")
            }

        case .webLatestReleaseCheck:
            guard normalizedHost == "github.com" else {
                throw UpdateError.disallowedURL("host \(normalizedHost) not allowed for web release check")
            }
            let expectedPath = "/\(UpdatePolicy.owner.lowercased())/\(UpdatePolicy.repository.lowercased())/releases/latest"
            guard components.path.lowercased() == expectedPath,
                  !hasPathTraversalSegment(in: components.path) else {
                throw UpdateError.disallowedURL("unexpected web latest release path")
            }

        case .initialAssetDownload:
            guard UpdatePolicy.allowedDownloadHosts.contains(normalizedHost) else {
                throw UpdateError.disallowedURL("host \(normalizedHost) not in GitHub download allowlist")
            }
            guard !hasPathTraversalSegment(in: components.path) else {
                throw UpdateError.disallowedURL("path traversal in download URL")
            }
            if normalizedHost == "github.com" {
                let lowerPath = components.path.lowercased()
                let expectedPrefix = UpdatePolicy.expectedGitHubDownloadPathPrefix.lowercased()
                guard lowerPath.hasPrefix(expectedPrefix) else {
                    throw UpdateError.disallowedURL("download path does not belong to \(UpdatePolicy.owner)/\(UpdatePolicy.repository)")
                }
            }

        case .redirectedAssetDownload:
            guard UpdatePolicy.allowedDownloadHosts.contains(normalizedHost) else {
                throw UpdateError.disallowedURL("redirect host \(normalizedHost) not in GitHub download allowlist")
            }
            guard !hasPathTraversalSegment(in: components.path) else {
                throw UpdateError.disallowedURL("path traversal in redirect URL")
            }
            if normalizedHost == "github.com" {
                let lowerPath = components.path.lowercased()
                let expectedPrefix = UpdatePolicy.expectedGitHubDownloadPathPrefix.lowercased()
                guard lowerPath.hasPrefix(expectedPrefix) else {
                    throw UpdateError.disallowedURL("redirect path on github.com does not belong to \(UpdatePolicy.owner)/\(UpdatePolicy.repository)")
                }
            }
        }

        return url
    }

    /// Constructs a guaranteed-safe GitHub Releases web URL from hardcoded repository coordinates.
    /// Never trusts arbitrary `html_url` strings from untrusted responses.
    static func safeReleasesWebURL(forValidatedTag tag: String?) -> URL {
        guard let tag,
              !tag.isEmpty,
              tag.count <= 128,
              SemanticVersion(parsing: tag, allowLeadingV: true) != nil else {
            return UpdatePolicy.releasesWebURL
        }
        let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard !encodedTag.isEmpty,
              !encodedTag.contains("/"),
              let url = URL(string: "https://github.com/\(UpdatePolicy.owner)/\(UpdatePolicy.repository)/releases/tag/\(encodedTag)") else {
            return UpdatePolicy.releasesWebURL
        }
        return url
    }

    /// Strictly extracts and validates a semantic version tag from GitHub's `Location` redirect
    /// header for `/<owner>/<repo>/releases/latest` → `/<owner>/<repo>/releases/tag/<tag>`.
    /// Returns `nil` if the redirect points outside the hardcoded repository or is not valid SemVer.
    static func extractValidatedTag(
        fromLatestReleaseRedirect locationHeader: String
    ) -> (tag: String, version: SemanticVersion)? {
        let trimmed = locationHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let resolved = URL(string: trimmed, relativeTo: UpdatePolicy.latestReleaseWebRedirectURL)?.absoluteURL,
              let components = URLComponents(url: resolved, resolvingAgainstBaseURL: false),
              resolved.scheme?.lowercased() == "https",
              components.scheme?.lowercased() == "https",
              resolved.user == nil, resolved.password == nil,
              components.user == nil, components.password == nil,
              (resolved.port ?? components.port ?? 443) == 443,
              resolved.host?.lowercased() == "github.com",
              components.host?.lowercased() == "github.com",
              !hasPathTraversalSegment(in: components.path) else {
            return nil
        }

        let tagPrefix = "/\(UpdatePolicy.owner)/\(UpdatePolicy.repository)/releases/tag/"
        guard components.path.lowercased().hasPrefix(tagPrefix.lowercased()) else {
            return nil
        }

        let tagStart = components.path.index(components.path.startIndex, offsetBy: tagPrefix.count)
        let rawTag = String(components.path[tagStart...])
        guard !rawTag.isEmpty,
              !rawTag.contains("/"),
              let version = SemanticVersion(parsing: rawTag, allowLeadingV: true),
              !version.isPrerelease else {
            return nil
        }
        return (rawTag, version)
    }

    private static func hasPathTraversalSegment(in path: String) -> Bool {
        let decoded = path.removingPercentEncoding ?? path
        return decoded.split(separator: "/").contains { $0 == ".." || $0 == "." }
    }
}
