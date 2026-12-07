import AppKit
import Foundation
import Observation
import OSLog
import Sparkle

/// Coordinates automatic and user-initiated updates via Sparkle 2 (`SPUStandardUpdaterController`).
///
/// Security guarantees:
/// - Pins the appcast feed URL to the hardcoded multi-channel signed feed on `main` (immune to UserDefaults overrides).
/// - Requires both a cryptographically signed feed (`SURequireSignedFeed = true`) and pre-extraction archive EdDSA verification
///   (`SUVerifyUpdateBeforeExtraction = true`) against `SUPublicEDKey` in `Info.plist`.
/// - Validates that update enclosure and release-notes URLs use HTTPS on GitHub's official domains for this repository.
/// - Never silently auto-installs without user consent (`SUAllowsAutomaticUpdates = false`, `SUAutomaticallyUpdate = false`),
///   never sends hardware/OS telemetry (`SUSendProfileInfo = false`), and relies on ATS (no ATS exceptions) plus pre-extraction
///   Ed25519 verification (`SUVerifyUpdateBeforeExtraction = true`) across GitHub's CDN download redirects.
/// - Supports Sparkle gentle scheduled update reminders so menu-bar (`.accessory`) mode never strands background alerts behind other apps.
@MainActor
@Observable
final class SparkleUpdateController {
    nonisolated static let owner = "tixtixtixtix"
    nonisolated static let repository = "weather-wallpaper"
    nonisolated static let feedURLString = "https://raw.githubusercontent.com/tixtixtixtix/weather-wallpaper/main/appcast.xml"
    nonisolated static let releasesWebURL = URL(string: "https://github.com/tixtixtixtix/weather-wallpaper/releases")!
    nonisolated static let betaChannelName = "beta"

    nonisolated static let allowedDownloadHosts: Set<String> = [
        "github.com"
    ]
    nonisolated static let expectedGitHubDownloadPathPrefix = "/tixtixtixtix/weather-wallpaper/releases/download/"
    nonisolated static let expectedGitHubReleaseNotesPathPrefix = "/tixtixtixtix/weather-wallpaper/releases/"

    private static let logger = Logger(subsystem: "com.weatherwallpaper.mac", category: "Updater")
    private static let sparkleAutoCheckDefaultsKey = "SUEnableAutomaticChecks"

    private(set) var canCheckForUpdates = false
    private(set) var automaticallyChecksForUpdates: Bool
    private(set) var includePrereleases: Bool
    private(set) var lastUpdateCheckDate: Date?
    private(set) var pendingBackgroundUpdateVersion: String?
    private(set) var isUpdaterActive = false

    @ObservationIgnored var onPrepareForRelaunch: (() -> Void)?
    @ObservationIgnored var onDidMigrateLegacyAutomaticChecks: (() -> Void)?
    @ObservationIgnored var onPendingBackgroundUpdateChanged: ((String?) -> Void)?

    @ObservationIgnored private var legacyAutomaticChecksPreference: Bool?
    @ObservationIgnored private var updaterController: SPUStandardUpdaterController?
    @ObservationIgnored private var delegateBridge: SparkleDelegateBridge?
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    @ObservationIgnored private var autoCheckObservation: NSKeyValueObservation?
    @ObservationIgnored private var started = false

    init(
        legacyAutomaticChecksPreference: Bool? = nil,
        includePrereleases: Bool = false
    ) {
        self.legacyAutomaticChecksPreference = legacyAutomaticChecksPreference
        self.automaticallyChecksForUpdates = legacyAutomaticChecksPreference ?? true
        self.includePrereleases = includePrereleases
    }

    /// Starts Sparkle when running inside a configured `.app` bundle.
    /// No-ops cleanly in headless test harnesses or unbundled `swift run` builds.
    func start() {
        guard !started else { return }
        started = true

        guard Self.isRunningInConfiguredAppBundle() else {
            return
        }

        let bridge = SparkleDelegateBridge(
            includePrereleases: includePrereleases,
            onPrepareForRelaunch: { [weak self] in
                self?.onPrepareForRelaunch?()
            },
            onDidFinishCycle: { [weak self] updater in
                self?.lastUpdateCheckDate = updater.lastUpdateCheckDate
            },
            onPendingBackgroundUpdateChanged: { [weak self] version in
                self?.setPendingBackgroundUpdateVersion(version)
            }
        )

        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: bridge,
            userDriverDelegate: bridge
        )
        let updater = controller.updater
        _ = updater.clearFeedURLFromUserDefaults()
        // Explicitly override any UserDefaults `SUSendProfileInfo` value so no hardware/OS telemetry is sent.
        updater.sendsSystemProfile = false

        // One-time migration from the pre-Sparkle preference store without clobbering
        // Sparkle's own `SUEnableAutomaticChecks` UserDefaults or CLI overrides.
        if let legacy = legacyAutomaticChecksPreference {
            if UserDefaults.standard.object(forKey: Self.sparkleAutoCheckDefaultsKey) == nil {
                updater.automaticallyChecksForUpdates = legacy
            }
            legacyAutomaticChecksPreference = nil
            onDidMigrateLegacyAutomaticChecks?()
        }

        do {
            try updater.start()
        } catch {
            let nsError = error as NSError
            Self.logger.error("Sparkle updater failed to start (\(nsError.domain, privacy: .public) code \(nsError.code)): \(error.localizedDescription, privacy: .private)")
            isUpdaterActive = false
            canCheckForUpdates = false
            return
        }

        delegateBridge = bridge
        updaterController = controller
        isUpdaterActive = true
        canCheckForUpdates = updater.canCheckForUpdates
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        lastUpdateCheckDate = updater.lastUpdateCheckDate

        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] observed, _ in
            let canCheck = observed.canCheckForUpdates
            Task { @MainActor [weak self] in
                self?.canCheckForUpdates = canCheck
            }
        }

        autoCheckObservation = updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] observed, _ in
            let autoCheck = observed.automaticallyChecksForUpdates
            Task { @MainActor [weak self] in
                self?.automaticallyChecksForUpdates = autoCheck
            }
        }
    }

    func stop() {
        canCheckObservation?.invalidate()
        canCheckObservation = nil
        autoCheckObservation?.invalidate()
        autoCheckObservation = nil
    }

    func checkForUpdates() {
        guard let updaterController, isUpdaterActive else {
            openReleasesPage()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        updaterController.checkForUpdates(nil)
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        automaticallyChecksForUpdates = enabled
        updaterController?.updater.automaticallyChecksForUpdates = enabled
    }

    func setIncludePrereleases(_ enabled: Bool) {
        includePrereleases = enabled
        delegateBridge?.includePrereleases = enabled
        updaterController?.updater.resetUpdateCycleAfterShortDelay()
    }

    func openReleasesPage() {
        NSWorkspace.shared.open(Self.releasesWebURL)
    }

    func setPendingBackgroundUpdateVersion(_ version: String?) {
        let normalized = version?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = (normalized?.isEmpty == false) ? normalized : nil
        guard pendingBackgroundUpdateVersion != resolved else { return }
        pendingBackgroundUpdateVersion = resolved
        onPendingBackgroundUpdateChanged?(resolved)
    }

    /// Allows Sparkle's standard user driver to handle scheduled updates for regular Dock apps
    /// (where Sparkle natively defers non-immediate alerts until the app next becomes active).
    /// In menu-bar (`.accessory`) or `.prohibited` modes, defers to our visible gentle reminders
    /// (menu bar indicator, weather capsule button, and menus) so background alerts never get
    /// stranded behind other apps or steal focus unexpectedly.
    nonisolated static func shouldSparklePresentScheduledUpdateImmediately(
        activationPolicy: NSApplication.ActivationPolicy,
        immediateFocus: Bool
    ) -> Bool {
        _ = immediateFocus
        return activationPolicy == .regular
    }

    /// Computes the gentle-reminder version string for `standardUserDriverWillHandleShowingUpdate`.
    /// Tracks scheduled updates both when deferred by our delegate (`.accessory` mode) and while
    /// Sparkle waits for app activation in `.regular` mode; cleared on user attention or session finish.
    nonisolated static func pendingReminderVersion(
        handleShowingUpdate: Bool,
        userInitiated: Bool,
        displayVersion: String
    ) -> String? {
        _ = handleShowingUpdate
        guard !userInitiated else { return nil }
        let trimmed = displayVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Strict HTTPS + GitHub host/path validation for Sparkle initial appcast enclosure URLs.
    nonisolated static func isAllowedUpdateDownloadURL(_ url: URL) -> Bool {
        guard let validated = validatedHTTPSGitHubURL(url, allowedHosts: allowedDownloadHosts) else {
            return false
        }
        return validated.host == "github.com" &&
            validated.path.lowercased().hasPrefix(expectedGitHubDownloadPathPrefix.lowercased())
    }

    /// Strict HTTPS + GitHub Releases path validation for Sparkle release-notes URLs.
    nonisolated static func isAllowedReleaseNotesURL(_ url: URL) -> Bool {
        guard let validated = validatedHTTPSGitHubURL(url, allowedHosts: ["github.com"]) else {
            return false
        }
        return validated.path.lowercased().hasPrefix(expectedGitHubReleaseNotesPathPrefix.lowercased())
    }

    /// Validates all URL fields on a candidate Sparkle appcast item before proceeding:
    /// - Requires a valid GitHub Releases archive enclosure URL (blocks informational-only items).
    /// - Blocks external WebView `releaseNotesURL` (this app uses signed inline Markdown descriptions).
    /// - Validates any `infoURL` or `fullReleaseNotesURL` strictly against this repository's Releases path.
    nonisolated static func validateAppcastItemURLs(
        fileURL: URL?,
        infoURL: URL?,
        releaseNotesURL: URL?,
        fullReleaseNotesURL: URL?
    ) throws {
        guard let fileURL, isAllowedUpdateDownloadURL(fileURL) else {
            throw NSError(
                domain: "com.weatherwallpaper.mac.updater",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "Blocked untrusted or missing update download URL outside GitHub Releases."
                ]
            )
        }
        if let infoURL, !isAllowedReleaseNotesURL(infoURL) {
            throw NSError(
                domain: "com.weatherwallpaper.mac.updater",
                code: 4,
                userInfo: [
                    NSLocalizedDescriptionKey: "Blocked untrusted update info URL outside GitHub Releases."
                ]
            )
        }
        if releaseNotesURL != nil {
            throw NSError(
                domain: "com.weatherwallpaper.mac.updater",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey: "Blocked remote WebView release notes URL; updates must use inline signed release notes."
                ]
            )
        }
        if let fullNotesURL = fullReleaseNotesURL,
           !isAllowedReleaseNotesURL(fullNotesURL) {
            throw NSError(
                domain: "com.weatherwallpaper.mac.updater",
                code: 3,
                userInfo: [
                    NSLocalizedDescriptionKey: "Blocked untrusted full release notes URL outside GitHub Releases."
                ]
            )
        }
    }

    nonisolated private static func validatedHTTPSGitHubURL(
        _ url: URL,
        allowedHosts: Set<String>
    ) -> (host: String, path: String)? {
        let raw = url.absoluteString
        guard !raw.isEmpty,
              !raw.contains("\\"),
              raw.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        guard url.scheme?.lowercased() == "https",
              components.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              components.user == nil, components.password == nil else {
            return nil
        }

        if let port = url.port ?? components.port, port != 443 {
            return nil
        }

        guard let urlHost = url.host,
              let compHost = components.host,
              !urlHost.isEmpty,
              urlHost.lowercased() == compHost.lowercased(),
              !urlHost.hasSuffix("."),
              !urlHost.contains("..") else {
            return nil
        }

        let host = urlHost.lowercased()
        guard allowedHosts.contains(host) else {
            return nil
        }

        let decodedPath = components.path.removingPercentEncoding ?? components.path
        if decodedPath.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
            return nil
        }

        return (host, components.path)
    }

    private static func isRunningInConfiguredAppBundle() -> Bool {
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else {
            return false
        }
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              !feed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return true
    }
}

@MainActor
private final class SparkleDelegateBridge: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    var includePrereleases: Bool
    private let onPrepareForRelaunch: @MainActor () -> Void
    private let onDidFinishCycle: @MainActor (SPUUpdater) -> Void
    private let onPendingBackgroundUpdateChanged: @MainActor (String?) -> Void

    init(
        includePrereleases: Bool,
        onPrepareForRelaunch: @escaping @MainActor () -> Void,
        onDidFinishCycle: @escaping @MainActor (SPUUpdater) -> Void,
        onPendingBackgroundUpdateChanged: @escaping @MainActor (String?) -> Void
    ) {
        self.includePrereleases = includePrereleases
        self.onPrepareForRelaunch = onPrepareForRelaunch
        self.onDidFinishCycle = onDidFinishCycle
        self.onPendingBackgroundUpdateChanged = onPendingBackgroundUpdateChanged
        super.init()
    }

    // MARK: - SPUUpdaterDelegate

    func feedURLString(for updater: SPUUpdater) -> String? {
        SparkleUpdateController.feedURLString
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        includePrereleases ? [SparkleUpdateController.betaChannelName] : []
    }

    func updater(
        _ updater: SPUUpdater,
        shouldProceedWithUpdate updateItem: SUAppcastItem,
        updateCheck: SPUUpdateCheck
    ) throws {
        try SparkleUpdateController.validateAppcastItemURLs(
            fileURL: updateItem.fileURL,
            infoURL: updateItem.infoURL,
            releaseNotesURL: updateItem.releaseNotesURL,
            fullReleaseNotesURL: updateItem.fullReleaseNotesURL
        )
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        onPrepareForRelaunch()
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        onDidFinishCycle(updater)
    }

    // MARK: - SPUStandardUserDriverDelegate

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                SparkleUpdateController.shouldSparklePresentScheduledUpdateImmediately(
                    activationPolicy: NSApp.activationPolicy(),
                    immediateFocus: immediateFocus
                )
            }
        }
        return false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let pendingVersion = SparkleUpdateController.pendingReminderVersion(
            handleShowingUpdate: handleShowingUpdate,
            userInitiated: state.userInitiated,
            displayVersion: update.displayVersionString
        )
        runOnMain { [weak self] in
            self?.onPendingBackgroundUpdateChanged(pendingVersion)
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        runOnMain { [weak self] in
            self?.onPendingBackgroundUpdateChanged(nil)
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        runOnMain { [weak self] in
            self?.onPendingBackgroundUpdateChanged(nil)
        }
    }

    nonisolated func standardUserDriverWillShowModalAlert() {
        runOnMain {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    nonisolated private func runOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated(work)
            }
        }
    }
}
