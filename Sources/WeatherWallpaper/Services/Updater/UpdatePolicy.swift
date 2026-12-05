import Foundation

/// Immutable security configuration for the in-app GitHub Releases updater.
///
/// Repository coordinates, endpoints, and allowed hosts are compile-time constants
/// and must never be overridden via environment variables, Info.plist, or user preferences.
enum UpdatePolicy {
    static let owner = "tixtixtixtix"
    static let repository = "weather-wallpaper"
    static let expectedBundleIdentifier = "com.weatherwallpaper.mac"
    static let expectedAppDisplayName = "Weather Wallpaper"

    /// Optional Base64-encoded 32-byte raw Curve25519 public key for detached Ed25519
    /// release archive verification.
    ///
    /// - When the running app is signed with a non-ad-hoc Apple signing identity (Developer ID /
    ///   Apple Development with Team ID), OS code signature verification against the running app's
    ///   Team ID, Bundle ID, and Designated Requirement is always required; if this key is also
    ///   configured, the detached Ed25519 signature is verified in addition.
    /// - When the running app is ad-hoc signed (no Team ID), this embedded Ed25519 public key is
    ///   mandatory; if `nil`, the updater fails closed and offers a link to GitHub Releases.
    static let embeddedEd25519PublicKeyBase64: String? = "IMN+FuuCxC/pyFSL31ZlbXU5cwlJfg7MapWKKzRA1Wk="

    static let latestReleaseEndpoint = URL(
        string: "https://api.github.com/repos/tixtixtixtix/weather-wallpaper/releases/latest"
    )!
    static let releasesListEndpoint = URL(
        string: "https://api.github.com/repos/tixtixtixtix/weather-wallpaper/releases?per_page=20"
    )!
    static let latestReleaseWebRedirectURL = URL(
        string: "https://github.com/tixtixtixtix/weather-wallpaper/releases/latest"
    )!
    static let releasesWebURL = URL(
        string: "https://github.com/tixtixtixtix/weather-wallpaper/releases"
    )!

    static let allowedAPIHosts: Set<String> = [
        "api.github.com"
    ]

    static let allowedDownloadHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    ]

    static let expectedGitHubDownloadPathPrefix = "/tixtixtixtix/weather-wallpaper/releases/download/"

    static let dailyCheckInterval: TimeInterval = 24 * 60 * 60
    static let startupCheckDelaySeconds: UInt64 = 8
    static let schedulerPollIntervalSeconds: UInt64 = 60 * 60

    static let maxRedirects = 5
    static let apiRequestTimeout: TimeInterval = 20
    static let downloadRequestTimeout: TimeInterval = 120
    static let maxAPIResponseBytes = 2 * 1024 * 1024            // 2 MiB
    static let maxMetadataAssetBytes = 64 * 1024                // 64 KiB
    static let maxArchiveBytes: Int64 = 256 * 1024 * 1024       // 256 MiB
    static let maxUncompressedBytes: UInt64 = 512 * 1024 * 1024 // 512 MiB
    static let maxArchiveEntries = 4096
    static let maxReleaseNotesCharacters = 32_000
}

struct UpdateAssetDescriptor: Equatable, Sendable {
    let name: String
    let size: Int64
    let downloadURL: URL
    let apiDigest: String?
}

struct AvailableUpdate: Equatable, Sendable {
    let version: SemanticVersion
    let tagName: String
    let title: String
    let releaseNotes: String
    let publishedAt: Date?
    let isPrerelease: Bool
    let releasesPageURL: URL
    let archiveAsset: UpdateAssetDescriptor
    let checksumAsset: UpdateAssetDescriptor?
    let signatureAsset: UpdateAssetDescriptor?
}

struct UpdateFailureInfo: Equatable, Sendable {
    let title: String
    let message: String
    let releasesURL: URL
    let canRetry: Bool
}

enum UpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(AvailableUpdate, wasSkipped: Bool)
    case downloading(AvailableUpdate, receivedBytes: Int64, totalBytes: Int64?)
    case verifying(AvailableUpdate)
    case extracting(AvailableUpdate)
    case installing(AvailableUpdate)
    case failed(UpdateFailureInfo)

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .extracting, .installing:
            true
        case .idle, .upToDate, .updateAvailable, .failed:
            false
        }
    }

    var canCancel: Bool {
        switch self {
        case .checking, .downloading, .verifying, .extracting:
            true
        case .idle, .upToDate, .updateAvailable, .installing, .failed:
            false
        }
    }

    var availableUpdate: AvailableUpdate? {
        switch self {
        case let .updateAvailable(update, _),
             let .downloading(update, _, _),
             let .verifying(update),
             let .extracting(update),
             let .installing(update):
            update
        case .idle, .checking, .upToDate, .failed:
            nil
        }
    }
}

enum UpdateError: LocalizedError, Equatable, Sendable {
    case invalidCurrentVersion(String)
    case disallowedURL(String)
    case tooManyRedirects
    case httpStatus(Int)
    case rateLimited(resetAt: Date?, newerVersionTag: String?)
    case networkFailure(String)
    case responseTooLarge
    case invalidReleasePayload(String)
    case noCompatibleAsset
    case ambiguousAsset
    case missingDigest
    case malformedDigest
    case digestMismatch
    case missingSignatureAsset
    case invalidSignature
    case missingTrustAnchor
    case invalidArchive(String)
    case archiveSecurityViolation(String)
    case extractedAppNotFound
    case bundleMetadataMismatch(String)
    case incompatibleSystemVersion(String)
    case codeSignatureInvalid(String)
    case signingIdentityMismatch(String)
    case unsupportedInstallLocation(String)
    case translocatedApp
    case readOnlyInstallLocation
    case sandboxedApp
    case stagingFailure(String)
    case atomicSwapFailed(String)
    case relaunchFailed(String)

    var title: String {
        switch self {
        case .disallowedURL, .tooManyRedirects:
            "Blocked Untrusted Update URL"
        case .missingDigest, .malformedDigest, .digestMismatch:
            "Integrity Verification Failed"
        case .missingSignatureAsset, .invalidSignature, .missingTrustAnchor,
             .codeSignatureInvalid, .signingIdentityMismatch:
            "Authenticity Verification Failed"
        case .archiveSecurityViolation, .invalidArchive, .extractedAppNotFound, .bundleMetadataMismatch:
            "Invalid Update Package"
        case .translocatedApp, .readOnlyInstallLocation, .sandboxedApp, .unsupportedInstallLocation:
            "Automatic Update Unavailable"
        case .incompatibleSystemVersion:
            "macOS Update Required"
        case let .rateLimited(_, newerVersionTag):
            if let newerVersionTag {
                "Update \(newerVersionTag) Available"
            } else {
                "GitHub Rate Limit Reached"
            }
        case .httpStatus, .networkFailure, .responseTooLarge:
            "Couldn’t Contact GitHub"
        case .noCompatibleAsset, .ambiguousAsset, .invalidReleasePayload, .invalidCurrentVersion:
            "Update Package Unavailable"
        case .stagingFailure, .atomicSwapFailed:
            "Installation Failed"
        case .relaunchFailed:
            "Update Installed — Reopen Required"
        }
    }

    var errorDescription: String? {
        switch self {
        case let .invalidCurrentVersion(raw):
            "The running app version (\(raw)) is not a valid semantic version, so updates cannot be safely compared."
        case let .disallowedURL(detail):
            "Update aborted because a network request attempted to use a non-GitHub or insecure URL (\(detail))."
        case .tooManyRedirects:
            "Update aborted after exceeding the maximum number of HTTPS redirects."
        case let .httpStatus(code):
            "GitHub returned HTTP status \(code). Please try again later or open the Releases page."
        case let .rateLimited(resetAt, newerVersionTag):
            Self.rateLimitedDescription(resetAt: resetAt, newerVersionTag: newerVersionTag)
        case let .networkFailure(detail):
            "Unable to reach GitHub Releases: \(detail)"
        case .responseTooLarge:
            "Update aborted because the download exceeded the maximum permitted file size."
        case let .invalidReleasePayload(detail):
            "GitHub returned an invalid release response (\(detail))."
        case .noCompatibleAsset:
            "No compatible macOS .zip update archive was found on this release."
        case .ambiguousAsset:
            "Multiple matching .zip archives were found on this release; refusing to guess which one to install."
        case .missingDigest:
            "Update aborted: no SHA-256 digest was provided for this release asset."
        case .malformedDigest:
            "Update aborted: the release SHA-256 digest is malformed."
        case .digestMismatch:
            "Update aborted: the downloaded file’s SHA-256 hash did not match the release digest."
        case .missingSignatureAsset:
            "Update aborted: the required detached Ed25519 signature file (.sig) is missing from this release."
        case .invalidSignature:
            "Update aborted: the detached Ed25519 cryptographic signature failed verification."
        case .missingTrustAnchor:
            "Automatic installation is disabled for this ad-hoc build because no signing team or embedded Ed25519 release key is configured. Download the new version manually from GitHub Releases."
        case let .invalidArchive(detail):
            "Update aborted: the downloaded archive is corrupted or unsupported (\(detail))."
        case let .archiveSecurityViolation(detail):
            "Update aborted: the downloaded archive failed safety checks (\(detail))."
        case .extractedAppNotFound:
            "Update aborted: the downloaded archive did not contain a single valid app bundle."
        case let .bundleMetadataMismatch(detail):
            "Update aborted: extracted app metadata did not match this release (\(detail))."
        case let .incompatibleSystemVersion(required):
            "This update requires macOS \(required) or newer."
        case let .codeSignatureInvalid(detail):
            "Update aborted: the downloaded app’s macOS code signature is invalid (\(detail))."
        case let .signingIdentityMismatch(detail):
            "Update aborted: the downloaded app is not signed by the same developer identity as the installed app (\(detail))."
        case let .unsupportedInstallLocation(detail):
            "Automatic installation is unavailable from the current location (\(detail)). Move Weather Wallpaper to /Applications or download manually from GitHub Releases."
        case .translocatedApp:
            "Weather Wallpaper is running from a temporary App Translocation path. Move it into /Applications and reopen it, or download the update from GitHub Releases."
        case .readOnlyInstallLocation:
            "Weather Wallpaper is in a read-only or non-writable folder. Automatic installation was aborted without modifying your app."
        case .sandboxedApp:
            "This build runs inside App Sandbox and cannot replace itself automatically. Download the update from GitHub Releases."
        case let .stagingFailure(detail):
            "Could not create a secure temporary staging folder on the app volume (\(detail))."
        case let .atomicSwapFailed(detail):
            "Replacing the installed app failed; your existing version remains intact (\(detail))."
        case let .relaunchFailed(detail):
            "The update was installed safely, but relaunching automatically failed (\(detail)). Please quit and reopen Weather Wallpaper."
        }
    }

    var canRetry: Bool {
        switch self {
        case .httpStatus, .rateLimited, .networkFailure:
            true
        default:
            false
        }
    }

    private static func rateLimitedDescription(resetAt: Date?, newerVersionTag: String?) -> String {
        let resetSuffix = resetAt.map { " (resets at \($0.formatted(date: .omitted, time: .shortened)))" } ?? ""
        if let newerVersionTag {
            return "Version \(newerVersionTag) is available on GitHub, but automatic update metadata is temporarily rate-limited for your network\(resetSuffix). Open the release page in your browser or try again after reset."
        }
        return "GitHub’s unauthenticated API rate limit for your network is temporarily exhausted\(resetSuffix). Try again later or open the Releases page in your browser."
    }
}
