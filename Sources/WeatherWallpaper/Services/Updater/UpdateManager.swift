import AppKit
import Foundation
import Observation
import OSLog

/// Dependency container for `UpdateManager` so production builds strictly use hardcoded
/// OS/GitHub security checks while unit tests can exercise every fail-closed path offline.
struct UpdateEnvironment: Sendable {
    var currentVersionString: @Sendable () -> String
    var appBundleURL: @Sendable () -> URL
    var expectedBundleIdentifier: String
    var embeddedEd25519PublicKeyBase64: String?
    var architecture: GitHubReleaseSelector.Architecture
    var now: @Sendable () -> Date
    var verifyInstallLocation: @Sendable (URL) throws -> Void
    var inspectRunningSigningIdentity: @Sendable (URL) throws -> AppBundleVerifier.SigningIdentity
    var verifyCandidateCodeSignature: @Sendable (URL, String, AppBundleVerifier.SigningIdentity, Bool) throws -> Void
    var verifyCandidateMetadata: @Sendable (URL, String, SemanticVersion, SemanticVersion) throws -> AppBundleVerifier.BundleMetadata
    var atomicSwap: @Sendable (URL, URL) throws -> Void
    var relaunch: @MainActor @Sendable (URL) async throws -> Void
    var terminate: @MainActor @Sendable () -> Void

    static let live = UpdateEnvironment(
        currentVersionString: {
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        },
        appBundleURL: {
            Bundle.main.bundleURL
        },
        expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
        embeddedEd25519PublicKeyBase64: UpdatePolicy.embeddedEd25519PublicKeyBase64,
        architecture: .current,
        now: { Date() },
        verifyInstallLocation: { bundleURL in
            try AppBundleVerifier.verifyInstallLocationWritable(bundleURL: bundleURL)
        },
        inspectRunningSigningIdentity: { bundleURL in
            try AppBundleVerifier.inspectSigningIdentity(of: bundleURL)
        },
        verifyCandidateCodeSignature: { candidateURL, bundleID, runningIdentity, verifiedByEd25519 in
            try AppBundleVerifier.verifyCandidateCodeSignature(
                at: candidateURL,
                expectedBundleIdentifier: bundleID,
                runningIdentity: runningIdentity,
                verifiedByDetachedEd25519: verifiedByEd25519
            )
        },
        verifyCandidateMetadata: { candidateURL, bundleID, expectedVersion, currentVersion in
            try AppBundleVerifier.verifyCandidateMetadata(
                at: candidateURL,
                expectedBundleIdentifier: bundleID,
                expectedVersion: expectedVersion,
                currentVersion: currentVersion
            )
        },
        atomicSwap: { stagedAppURL, installedAppURL in
            try AppBundleInstaller.atomicallySwapAppBundle(
                stagedAppURL: stagedAppURL,
                replacing: installedAppURL
            )
        },
        relaunch: { appURL in
            try await AppBundleInstaller.relaunchInstalledApp(at: appURL)
        },
        terminate: {
            NSApp.terminate(nil)
        }
    )
}

/// Coordinates manual and daily GitHub Releases update checks and user-consented
/// verification, extraction, atomic replacement, and relaunch.
///
/// Never downloads or installs an update automatically without an explicit user trigger.
@MainActor
@Observable
final class UpdateManager {
    private(set) var phase: UpdatePhase = .idle
    private(set) var lastCheckedDate: Date?

    @ObservationIgnored var onPresentUpdateWindow: (() -> Void)?
    @ObservationIgnored var onPrepareForRelaunch: (() -> Void)?
    @ObservationIgnored var onDidRecordCheckDate: ((Date) -> Void)?
    @ObservationIgnored var onDidSkipVersion: ((String?) -> Void)?

    @ObservationIgnored var automaticChecksEnabled: Bool = true {
        didSet {
            guard started else { return }
            if automaticChecksEnabled {
                startSchedulerIfNeeded()
            } else {
                schedulerTask?.cancel()
                schedulerTask = nil
            }
        }
    }
    @ObservationIgnored var includePrereleases: Bool = false
    @ObservationIgnored var skippedVersion: String?

    @ObservationIgnored private let client: GitHubReleaseClient
    @ObservationIgnored private let environment: UpdateEnvironment
    @ObservationIgnored private let logger = Logger(subsystem: "com.weatherwallpaper.mac", category: "Updater")

    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var schedulerTask: Task<Void, Never>?
    @ObservationIgnored private var promptedVersionsThisSession: Set<String> = []
    @ObservationIgnored private var started = false

    init(
        client: GitHubReleaseClient = GitHubReleaseClient(),
        environment: UpdateEnvironment = .live,
        automaticChecksEnabled: Bool = true,
        includePrereleases: Bool = false,
        skippedVersion: String? = nil,
        lastCheckedDate: Date? = nil
    ) {
        self.client = client
        self.environment = environment
        self.automaticChecksEnabled = automaticChecksEnabled
        self.includePrereleases = includePrereleases
        self.skippedVersion = skippedVersion
        self.lastCheckedDate = lastCheckedDate
    }

    var currentVersionDisplay: String {
        let raw = environment.currentVersionString()
        if let parsed = SemanticVersion(parsing: raw, allowLeadingV: false) {
            return parsed.canonicalString
        }
        return raw.isEmpty ? "Unknown" : raw
    }

    func start() {
        guard !started else { return }
        started = true
        startSchedulerIfNeeded()
    }

    func stop() {
        started = false
        schedulerTask?.cancel()
        schedulerTask = nil
        activeTask?.cancel()
        activeTask = nil
    }

    /// Triggers an explicit user-initiated check and opens the Software Update UI.
    func checkForUpdatesManually() {
        onPresentUpdateWindow?()
        guard !phase.isBusy else { return }
        startCheck(userInitiated: true)
    }

    /// Runs a quiet daily check if due (never auto-installs, never pops up errors on offline failure).
    func performScheduledCheckIfDue() {
        guard automaticChecksEnabled, !phase.isBusy else { return }
        let now = environment.now()
        if let lastCheckedDate,
           now.timeIntervalSince(lastCheckedDate) < UpdatePolicy.dailyCheckInterval {
            return
        }
        startCheck(userInitiated: false)
    }

    /// Async helper primarily for deterministic testing and explicit awaiting.
    func checkForUpdatesNow(userInitiated: Bool) async {
        guard !phase.isBusy else { return }
        await runCheck(userInitiated: userInitiated)
    }

    /// Explicitly initiated by the user clicking "Install & Relaunch".
    func installAndRelaunch() {
        guard case let .updateAvailable(update, _) = phase else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runInstall(update: update)
            self.activeTask = nil
        }
    }

    /// Async helper for deterministic testing of the full install pipeline.
    func installAndRelaunchNow() async {
        guard case let .updateAvailable(update, _) = phase else { return }
        await runInstall(update: update)
    }

    func skipCurrentUpdate() {
        guard let update = phase.availableUpdate else { return }
        let versionKey = update.version.canonicalString
        skippedVersion = versionKey
        onDidSkipVersion?(versionKey)
        phase = .idle
    }

    func clearSkippedVersion() {
        skippedVersion = nil
        onDidSkipVersion?(nil)
    }

    func cancelActiveOperation() {
        guard phase.canCancel else { return }
        let previousUpdate = phase.availableUpdate
        activeTask?.cancel()
        activeTask = nil
        if let previousUpdate {
            let wasSkipped = skippedVersion == previousUpdate.version.canonicalString
            phase = .updateAvailable(previousUpdate, wasSkipped: wasSkipped)
        } else {
            phase = .idle
        }
    }

    func openReleasesPageInBrowser(url: URL? = nil) {
        let candidate = url ?? phase.availableUpdate?.releasesPageURL ?? UpdatePolicy.releasesWebURL
        // Guarantee we only ever hand a strict GitHub Releases HTTPS URL to NSWorkspace.
        let safeURL: URL
        if candidate.scheme?.lowercased() == "https",
           candidate.host?.lowercased() == "github.com",
           candidate.user == nil,
           candidate.password == nil,
           candidate.path.lowercased().hasPrefix("/\(UpdatePolicy.owner.lowercased())/\(UpdatePolicy.repository.lowercased())/releases") {
            safeURL = candidate
        } else {
            safeURL = UpdatePolicy.releasesWebURL
        }
        NSWorkspace.shared.open(safeURL)
    }

    // MARK: - Scheduling

    private func startSchedulerIfNeeded() {
        schedulerTask?.cancel()
        guard automaticChecksEnabled else { return }
        schedulerTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(UpdatePolicy.startupCheckDelaySeconds), tolerance: .seconds(2))
            } catch {
                return
            }
            while !Task.isCancelled {
                guard let self else { return }
                self.performScheduledCheckIfDue()
                do {
                    try await Task.sleep(for: .seconds(UpdatePolicy.schedulerPollIntervalSeconds), tolerance: .seconds(600))
                } catch {
                    return
                }
            }
        }
    }

    // MARK: - Check Flow

    private func startCheck(userInitiated: Bool) {
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runCheck(userInitiated: userInitiated)
            self.activeTask = nil
        }
    }

    private func runCheck(userInitiated: Bool) async {
        let previousPhase = phase
        if userInitiated {
            phase = .checking
        }

        let rawVersion = environment.currentVersionString()
        guard let currentVersion = SemanticVersion(parsing: rawVersion, allowLeadingV: false) else {
            if userInitiated {
                setFailed(UpdateError.invalidCurrentVersion(rawVersion), releasesURL: UpdatePolicy.releasesWebURL)
            }
            return
        }

        do {
            let update = try await client.checkForUpdate(
                currentVersion: currentVersion,
                includePrereleases: includePrereleases,
                architecture: environment.architecture
            )
            try Task.checkCancellation()

            let checkedAt = environment.now()
            lastCheckedDate = checkedAt
            onDidRecordCheckDate?(checkedAt)

            guard let update else {
                if userInitiated {
                    phase = .upToDate(checkedAt: checkedAt)
                } else if case .idle = previousPhase {
                    phase = .upToDate(checkedAt: checkedAt)
                }
                return
            }

            let isSkipped = skippedVersion == update.version.canonicalString
            if !userInitiated && isSkipped {
                // Respect "Skip This Version" quietly on automatic daily checks.
                return
            }

            phase = .updateAvailable(update, wasSkipped: isSkipped)

            if !userInitiated {
                let versionKey = update.version.canonicalString
                if promptedVersionsThisSession.insert(versionKey).inserted {
                    onPresentUpdateWindow?()
                }
            }
        } catch is CancellationError {
            if case .checking = phase {
                phase = .idle
            }
        } catch let updateError as UpdateError {
            logger.error("Update check failed: \(updateError.localizedDescription, privacy: .public)")
            if userInitiated {
                let fallbackURL: URL
                if case let .rateLimited(_, newerTag) = updateError {
                    fallbackURL = UpdateURLValidator.safeReleasesWebURL(forValidatedTag: newerTag)
                } else {
                    fallbackURL = UpdatePolicy.releasesWebURL
                }
                setFailed(updateError, releasesURL: fallbackURL)
            }
        } catch {
            logger.error("Update check failed: \(error.localizedDescription, privacy: .public)")
            if userInitiated {
                setFailed(UpdateError.networkFailure(error.localizedDescription), releasesURL: UpdatePolicy.releasesWebURL)
            }
        }
    }

    // MARK: - Fail-Closed Install Flow

    private func runInstall(update: AvailableUpdate) async {
        let releasesURL = update.releasesPageURL

        do {
            // 1. Validate current version and strictly forbid downgrades or equal-version reinstalls.
            let rawCurrent = environment.currentVersionString()
            guard let currentVersion = SemanticVersion(parsing: rawCurrent, allowLeadingV: false) else {
                throw UpdateError.invalidCurrentVersion(rawCurrent)
            }
            guard update.version > currentVersion else {
                throw UpdateError.bundleMetadataMismatch("release is not newer than currently running version")
            }

            // 2. Fail closed BEFORE downloading if running in a sandbox, App Translocation, or read-only folder.
            let installedAppURL = environment.appBundleURL().standardizedFileURL
            try environment.verifyInstallLocation(installedAppURL)

            // 3. Inspect running signing identity and confirm a cryptographic trust anchor exists BEFORE downloading.
            let runningIdentity = try environment.inspectRunningSigningIdentity(installedAppURL)
            let embeddedEd25519Key = environment.embeddedEd25519PublicKeyBase64?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let hasEmbeddedKey = embeddedEd25519Key?.isEmpty == false

            if !runningIdentity.hasVerifiedDeveloperTeam && !hasEmbeddedKey {
                throw UpdateError.missingTrustAnchor
            }
            if hasEmbeddedKey && update.signatureAsset == nil {
                throw UpdateError.missingSignatureAsset
            }
            if (update.archiveAsset.apiDigest?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) &&
                update.checksumAsset == nil {
                throw UpdateError.missingDigest
            }

            try Task.checkCancellation()

            // 4. Create owner-only (0700) staging directory on the SAME filesystem volume.
            //    `defer` guarantees all temporary files are deleted on every failure or cancellation path.
            let staging = try AppBundleInstaller.StagingWorkspace(forTargetApp: installedAppURL)
            defer { staging.cleanup() }

            // 5. Fetch expected SHA-256 digest (fail closed if missing or malformed).
            phase = .downloading(update, receivedBytes: 0, totalBytes: update.archiveAsset.size)
            let expectedSHA256 = try await client.fetchExpectedSHA256(for: update)
            try Task.checkCancellation()

            // 6. Stream archive directly into owner-only (0600) file inside the 0700 staging directory.
            let downloaded = try await client.downloadArchive(for: update, to: staging.archiveURL) { [weak self] received, total in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.phase else { return }
                    self.phase = .downloading(update, receivedBytes: received, totalBytes: total ?? update.archiveAsset.size)
                }
            }
            try Task.checkCancellation()

            // 7. Fetch detached Ed25519 signature if an embedded public key is configured.
            let signatureData: Data?
            if hasEmbeddedKey {
                signatureData = try await client.fetchDetachedSignature(for: update)
                try Task.checkCancellation()
            } else {
                signatureData = nil
            }

            // 8. Cryptographic integrity & authenticity verification on the staged archive BEFORE extraction.
            phase = .verifying(update)
            let archiveURL = staging.archiveURL
            let expectedAssetSize = update.archiveAsset.size
            let streamedSHA256 = downloaded.sha256

            let verifiedByEd25519: Bool = try await Task.detached(priority: .userInitiated) {
                if expectedAssetSize > 0 && downloaded.byteCount != expectedAssetSize {
                    throw UpdateError.digestMismatch
                }

                // Re-hash directly from the O_NOFOLLOW disk file descriptor to catch any corruption/tampering.
                let diskHash = try UpdateCrypto.sha256OfRegularFile(
                    at: archiveURL,
                    maxBytes: UpdatePolicy.maxArchiveBytes
                )
                guard UpdateCrypto.constantTimeEqual(diskHash.digest, streamedSHA256),
                      UpdateCrypto.constantTimeEqual(diskHash.digest, expectedSHA256) else {
                    throw UpdateError.digestMismatch
                }

                if let keyBase64 = embeddedEd25519Key, !keyBase64.isEmpty {
                    guard let sigBytes = signatureData else {
                        throw UpdateError.missingSignatureAsset
                    }
                    try UpdateCrypto.verifyDetachedEd25519Signature(
                        signatureData: sigBytes,
                        forFileAt: archiveURL,
                        expectedSHA256: expectedSHA256,
                        publicKeyBase64: keyBase64,
                        maxArchiveBytes: UpdatePolicy.maxArchiveBytes
                    )
                    return true
                }
                return false
            }.value
            try Task.checkCancellation()

            // 9. Safe in-process ZIP extraction inside the 0700 staging directory (Zip Slip + symlink + bomb safe).
            phase = .extracting(update)
            let extractionURL = staging.extractionURL
            let extractedAppURL: URL = try await Task.detached(priority: .userInitiated) {
                let appURL = try SafeZipExtractor.extractAppBundle(
                    from: archiveURL,
                    into: extractionURL
                )
                try? FileManager.default.removeItem(at: archiveURL)
                return appURL
            }.value
            try Task.checkCancellation()

            // 10. Verify extracted app bundle metadata (Info.plist version & bundle ID) AND OS code signature.
            phase = .verifying(update)
            let expectedBundleID = environment.expectedBundleIdentifier
            let verifyMetadata = environment.verifyCandidateMetadata
            let verifyCodeSig = environment.verifyCandidateCodeSignature

            try await Task.detached(priority: .userInitiated) {
                _ = try verifyMetadata(extractedAppURL, expectedBundleID, update.version, currentVersion)
                try verifyCodeSig(extractedAppURL, expectedBundleID, runningIdentity, verifiedByEd25519)
            }.value
            try Task.checkCancellation()

            // 11. Atomic same-volume swap (point of no cancellation; existing app stays intact on failure).
            phase = .installing(update)
            try environment.verifyInstallLocation(installedAppURL)
            try environment.atomicSwap(extractedAppURL, installedAppURL)

            // 12. Clean up temporary staging directory (which now holds the old swapped bundle).
            staging.cleanup()

            // 13. Gracefully tear down wallpaper surfaces & menu bar item, then relaunch new bundle cleanly.
            onPrepareForRelaunch?()
            try await environment.relaunch(installedAppURL)
            environment.terminate()
        } catch is CancellationError {
            let wasSkipped = skippedVersion == update.version.canonicalString
            phase = .updateAvailable(update, wasSkipped: wasSkipped)
        } catch let updateError as UpdateError {
            logger.error("Update installation aborted: \(updateError.localizedDescription, privacy: .public)")
            setFailed(updateError, releasesURL: releasesURL)
        } catch {
            logger.error("Update installation aborted: \(error.localizedDescription, privacy: .public)")
            setFailed(UpdateError.stagingFailure(error.localizedDescription), releasesURL: releasesURL)
        }
    }

    private func setFailed(_ error: UpdateError, releasesURL: URL) {
        phase = .failed(UpdateFailureInfo(
            title: error.title,
            message: error.localizedDescription,
            releasesURL: releasesURL,
            canRetry: error.canRetry
        ))
    }
}
