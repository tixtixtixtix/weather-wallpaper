import AppKit
import CryptoKit
import Foundation
import MediaAccessibility
import XCTest
@testable import WeatherWallpaper

final class UpdaterTests: XCTestCase {
    func testSparkleURLValidatorsEnforceHTTPSAndOfficialGitHubDomains() {
        let allowedDownloads = [
            "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/WeatherWallpaper-1.0.3.zip"
        ]
        for raw in allowedDownloads {
            XCTAssertTrue(
                SparkleUpdateController.isAllowedUpdateDownloadURL(URL(string: raw)!),
                "Expected allowed download URL: \(raw)"
            )
        }

        let blockedDownloads = [
            "http://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/WeatherWallpaper-1.0.3.zip",
            "https://objects.githubusercontent.com/github-production-release-asset-123/WeatherWallpaper-1.0.3.zip",
            "https://release-assets.githubusercontent.com/github-production-release-asset-123/WeatherWallpaper-1.0.3.zip",
            "http://objects.githubusercontent.com/file.zip",
            "file:///Applications/Weather%20Wallpaper.app",
            "https://evilgithub.com/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/app.zip",
            "https://github.com.evil.example/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/app.zip",
            "https://raw.githubusercontent.com/tixtixtixtix/weather-wallpaper/main/app.zip",
            "https://github.com./tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/app.zip",
            "https://github.com@evil.example/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/app.zip",
            "https://user:pass@github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/app.zip",
            "https://github.com:8443/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/app.zip",
            "https://github.com/attacker/other-repo/releases/download/v1.0.3/app.zip",
            "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/../../attacker/repo/app.zip"
        ]
        for raw in blockedDownloads {
            if let url = URL(string: raw) {
                XCTAssertFalse(
                    SparkleUpdateController.isAllowedUpdateDownloadURL(url),
                    "Expected blocked download URL: \(raw)"
                )
            }
        }

        XCTAssertTrue(
            SparkleUpdateController.isAllowedReleaseNotesURL(
                URL(string: "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.0.3")!
            )
        )
        let blockedNotes = [
            "http://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.0.3",
            "https://evil.example/tixtixtixtix/weather-wallpaper/releases/tag/v1.0.3",
            "https://github.com/attacker/other-repo/releases/tag/v1.0.3",
            "https://objects.githubusercontent.com/notes.html",
            "file:///tmp/notes.html"
        ]
        for raw in blockedNotes {
            if let url = URL(string: raw) {
                XCTAssertFalse(
                    SparkleUpdateController.isAllowedReleaseNotesURL(url),
                    "Expected blocked release notes URL: \(raw)"
                )
            }
        }

        let validFileURL = URL(string: "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/WeatherWallpaper-1.0.3.zip")!
        let validFullNotesURL = URL(string: "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.0.3")!
        let evilURL = URL(string: "https://evil.example/install.dmg")!

        XCTAssertNoThrow(
            try SparkleUpdateController.validateAppcastItemURLs(
                fileURL: validFileURL,
                infoURL: nil,
                releaseNotesURL: nil,
                fullReleaseNotesURL: validFullNotesURL
            )
        )
        // Block informational-only items lacking an enclosure download URL.
        XCTAssertThrowsError(
            try SparkleUpdateController.validateAppcastItemURLs(
                fileURL: nil,
                infoURL: validFullNotesURL,
                releaseNotesURL: nil,
                fullReleaseNotesURL: nil
            )
        )
        // Block untrusted external infoURL.
        XCTAssertThrowsError(
            try SparkleUpdateController.validateAppcastItemURLs(
                fileURL: validFileURL,
                infoURL: evilURL,
                releaseNotesURL: nil,
                fullReleaseNotesURL: validFullNotesURL
            )
        )
        // Block WebView releaseNotesURL even on github.com (must use signed inline Markdown).
        XCTAssertThrowsError(
            try SparkleUpdateController.validateAppcastItemURLs(
                fileURL: validFileURL,
                infoURL: nil,
                releaseNotesURL: validFullNotesURL,
                fullReleaseNotesURL: validFullNotesURL
            )
        )
    }

    func testInfoPlistAndEntitlementsContainHardenedSparkleConfiguration() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // WeatherWallpaperTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let plistURL = repoRoot.appendingPathComponent("Configuration/Info.plist")
        let plistData = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        )

        XCTAssertEqual(plist["SUFeedURL"] as? String, SparkleUpdateController.feedURLString)
        XCTAssertEqual(plist["SUVerifyUpdateBeforeExtraction"] as? Bool, true)
        XCTAssertEqual(plist["SURequireSignedFeed"] as? Bool, true)
        XCTAssertEqual(plist["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(plist["SUScheduledCheckInterval"] as? Int, 86_400)
        XCTAssertEqual(plist["SUAllowsAutomaticUpdates"] as? Bool, false)
        XCTAssertEqual(plist["SUAutomaticallyUpdate"] as? Bool, false)
        XCTAssertEqual(plist["SUSendProfileInfo"] as? Bool, false)
        XCTAssertNil(plist["NSAppTransportSecurity"], "Must not weaken macOS App Transport Security")
        XCTAssertNil(plist["CFBundleURLTypes"], "App must not expose unauthenticated custom URL schemes")

        let rawKey = try XCTUnwrap(plist["SUPublicEDKey"] as? String)
        let keyBytes = try XCTUnwrap(Data(base64Encoded: rawKey))
        XCTAssertEqual(keyBytes.count, 32, "Sparkle SUPublicEDKey must decode to a 32-byte raw Ed25519 public key")
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)

        let entitlementsURL = repoRoot.appendingPathComponent("Configuration/WeatherWallpaper.entitlements")
        let entitlementsData = try Data(contentsOf: entitlementsURL)
        let entitlements = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: entitlementsData, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(entitlements["com.apple.security.app-sandbox"] as? Bool, false)
        XCTAssertEqual(entitlements["com.apple.security.cs.disable-library-validation"] as? Bool, true)

        let pbxprojURL = repoRoot.appendingPathComponent("WeatherWallpaper.xcodeproj/project.pbxproj")
        let pbxproj = try String(contentsOf: pbxprojURL, encoding: .utf8)
        XCTAssertTrue(
            pbxproj.contains("CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO;"),
            "Release target must disable Xcode base entitlement injection (prevents get-task-allow=true)"
        )
    }

    @MainActor
    func testAppModelDeallocationWithoutStopSafelyUnregistersCFNotificationObserver() {
        weak var weakModel: AppModel?
        autoreleasepool {
            let model = AppModel()
            weakModel = model
            model.start()
            // Intentionally omit `model.stop()` to verify deinit unregisters CFNotificationCenter safely.
        }
        XCTAssertNil(weakModel, "AppModel must not have retain cycles after start()")

        // Posting the observed local CFNotification after deallocation must not crash (no dangling pointer / UAF).
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetLocalCenter(),
            CFNotificationName(kMADimFlashingLightsChangedNotification),
            nil,
            nil,
            true
        )
    }

    func testGentleScheduledUpdatePresentationPolicyDefersInMenuBarAccessoryMode() {
        // Regular Dock mode delegates to Sparkle's native focus deferral (immediate or on next activation).
        XCTAssertTrue(
            SparkleUpdateController.shouldSparklePresentScheduledUpdateImmediately(
                activationPolicy: .regular,
                immediateFocus: true
            )
        )
        XCTAssertTrue(
            SparkleUpdateController.shouldSparklePresentScheduledUpdateImmediately(
                activationPolicy: .regular,
                immediateFocus: false
            )
        )
        // Menu-bar (.accessory) and headless (.prohibited) modes defer to our visible gentle reminders.
        XCTAssertFalse(
            SparkleUpdateController.shouldSparklePresentScheduledUpdateImmediately(
                activationPolicy: .accessory,
                immediateFocus: true
            )
        )
        XCTAssertFalse(
            SparkleUpdateController.shouldSparklePresentScheduledUpdateImmediately(
                activationPolicy: .accessory,
                immediateFocus: false
            )
        )
        XCTAssertFalse(
            SparkleUpdateController.shouldSparklePresentScheduledUpdateImmediately(
                activationPolicy: .prohibited,
                immediateFocus: true
            )
        )

        // Pending reminder version tracks scheduled updates (both deferred and awaiting activation)
        // and ignores user-initiated checks or empty versions.
        XCTAssertNil(
            SparkleUpdateController.pendingReminderVersion(
                handleShowingUpdate: true,
                userInitiated: true,
                displayVersion: "1.0.6"
            )
        )
        XCTAssertEqual(
            SparkleUpdateController.pendingReminderVersion(
                handleShowingUpdate: false,
                userInitiated: false,
                displayVersion: " 1.0.6 "
            ),
            "1.0.6"
        )
        XCTAssertEqual(
            SparkleUpdateController.pendingReminderVersion(
                handleShowingUpdate: true,
                userInitiated: false,
                displayVersion: "1.0.6"
            ),
            "1.0.6"
        )
        XCTAssertNil(
            SparkleUpdateController.pendingReminderVersion(
                handleShowingUpdate: false,
                userInitiated: false,
                displayVersion: "   "
            )
        )
    }

    @MainActor
    func testPendingBackgroundUpdateVersionNotifiesMenuBarAndDeduplicates() {
        let model = AppModel()
        var menuBarNotifications = 0
        model.onMenuBarStateChanged = {
            menuBarNotifications += 1
        }

        model.updater.setPendingBackgroundUpdateVersion("1.0.6")
        XCTAssertEqual(model.pendingBackgroundUpdateVersion, "1.0.6")
        XCTAssertEqual(menuBarNotifications, 1)

        // Duplicate value must not fire redundant menu bar syncs.
        model.updater.setPendingBackgroundUpdateVersion(" 1.0.6 ")
        XCTAssertEqual(menuBarNotifications, 1)

        // Clearing resets the badge and notifies the menu bar.
        model.updater.setPendingBackgroundUpdateVersion(nil)
        XCTAssertNil(model.pendingBackgroundUpdateVersion)
        XCTAssertEqual(menuBarNotifications, 2)
    }

    @MainActor
    func testSparkleUpdateControllerRemainsInertInTestHarnessAndDecodesLegacyPreferences() throws {
        let controller = SparkleUpdateController(
            legacyAutomaticChecksPreference: false,
            includePrereleases: false
        )
        controller.start()
        XCTAssertFalse(controller.isUpdaterActive, "Headless xctest harness has no SUFeedURL .app bundle")
        XCTAssertFalse(controller.canCheckForUpdates)
        XCTAssertFalse(controller.automaticallyChecksForUpdates)
        XCTAssertNil(controller.pendingBackgroundUpdateVersion)

        controller.setAutomaticallyChecksForUpdates(true)
        XCTAssertTrue(controller.automaticallyChecksForUpdates)
        controller.setIncludePrereleases(true)
        XCTAssertTrue(controller.includePrereleases)
        controller.stop()

        // Preferences remain backward-compatible with pre-Sparkle saved blobs containing legacy keys.
        let legacyJSON = Data("""
        {
          "wallpaperEnabled": false,
          "wallpaperSource": "live",
          "appliedKind": "partlyCloudy",
          "appliedTime": "day",
          "efficientRendering": false,
          "animationsEnabled": true,
          "automaticUpdateChecks": false,
          "includePrereleaseUpdates": true,
          "skippedUpdateVersion": "1.0.1",
          "lastUpdateCheckDate": 1700000000
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(Preferences.self, from: legacyJSON)
        XCTAssertEqual(decoded.automaticUpdateChecks, false)
        XCTAssertTrue(decoded.resolvedIncludePrereleaseUpdates)
    }

    func testSignReleaseScriptGeneratesAndMergesMultiChannelSignedSparkleAppcast() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = repoRoot.appendingPathComponent("Scripts/sign-release.swift")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SparkleAppcastTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyURL = tempDir.appendingPathComponent("test-ed25519.key")
        let key = Curve25519.Signing.PrivateKey()
        let pubKeyBase64 = key.publicKey.rawRepresentation.base64EncodedString()
        try Data((key.rawRepresentation.base64EncodedString() + "\n").utf8).write(to: keyURL)
        chmod(keyURL.path, 0o600)

        let stablePayload = Data("mock-weather-wallpaper-stable-1.0.3".utf8)
        let stableArchiveURL = tempDir.appendingPathComponent("WeatherWallpaper-1.0.3.zip")
        try stablePayload.write(to: stableArchiveURL)

        let betaPayload = Data("mock-weather-wallpaper-beta-1.0.4-beta.1".utf8)
        let betaArchiveURL = tempDir.appendingPathComponent("WeatherWallpaper-1.0.4-beta.1.zip")
        try betaPayload.write(to: betaArchiveURL)

        let appcastURL = tempDir.appendingPathComponent("appcast.xml")

        func runScript(_ arguments: [String]) throws {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
            proc.arguments = [scriptURL.path] + arguments
            var env = ProcessInfo.processInfo.environment
            env["CLANG_MODULE_CACHE_PATH"] = "/tmp/clang-module-cache"
            proc.environment = env
            let pipe = Pipe()
            proc.standardError = pipe
            try proc.run()
            proc.waitUntilExit()
            let stderrText = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(proc.terminationStatus, 0, "sign-release.swift failed: \(stderrText)")
        }

        // 1. Write initial signed stable release item with inline Markdown release notes.
        try runScript([
            "appcast", stableArchiveURL.path,
            "--short-version", "1.0.3",
            "--build", "4",
            "--min-os", "14.0",
            "--notes", "- Signed Sparkle 2 updates\n- Faster cloud rendering",
            "--key-path", keyURL.path,
            "--verify-public-key", pubKeyBase64,
            "--output", appcastURL.path
        ])

        // 2. Merge a beta prerelease item into the same signed appcast.
        try runScript([
            "appcast", betaArchiveURL.path,
            "--short-version", "1.0.4-beta.1",
            "--build", "5",
            "--min-os", "14.0",
            "--channel", "beta",
            "--notes", "- Beta sky preview",
            "--merge", appcastURL.path,
            "--key-path", keyURL.path,
            "--verify-public-key", pubKeyBase64,
            "--output", appcastURL.path
        ])

        // 3. Re-merge the same beta build number and confirm it deduplicates rather than duplicating.
        try runScript([
            "appcast", betaArchiveURL.path,
            "--short-version", "1.0.4-beta.1",
            "--build", "5",
            "--min-os", "14.0",
            "--channel", "beta",
            "--notes", "- Beta sky preview (revised)",
            "--merge", appcastURL.path,
            "--key-path", keyURL.path,
            "--verify-public-key", pubKeyBase64,
            "--output", appcastURL.path
        ])

        // 4. Verify feed signature via CLI subcommand.
        try runScript([
            "verify-appcast", appcastURL.path,
            "--public-key", pubKeyBase64
        ])

        let signedData = try Data(contentsOf: appcastURL)
        let xml = try XCTUnwrap(String(data: signedData, encoding: .utf8))

        // Verify both stable and beta items coexist cleanly, with fullReleaseNotesLink (not WebView releaseNotesLink).
        XCTAssertTrue(xml.contains("<sparkle:version>4</sparkle:version>"))
        XCTAssertTrue(xml.contains("<sparkle:shortVersionString>1.0.3</sparkle:shortVersionString>"))
        XCTAssertTrue(xml.contains("<sparkle:version>5</sparkle:version>"))
        XCTAssertTrue(xml.contains("<sparkle:shortVersionString>1.0.4-beta.1</sparkle:shortVersionString>"))
        XCTAssertTrue(xml.contains("<sparkle:channel>beta</sparkle:channel>"))
        XCTAssertTrue(xml.contains("<description sparkle:format=\"markdown\">- Beta sky preview (revised)</description>"))
        XCTAssertTrue(xml.contains("<sparkle:fullReleaseNotesLink>https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.0.4-beta.1</sparkle:fullReleaseNotesLink>"))
        XCTAssertFalse(xml.contains("<sparkle:releaseNotesLink>"), "Do not point Sparkle's embedded WebView at full GitHub web pages")
        XCTAssertEqual(xml.components(separatedBy: "<item>").count - 1, 2, "Should contain exactly 2 items (deduplicated build 5 + preserved build 4)")

        // Independently verify Sparkle 2.10 `SPUExtractAppcastContent` feed signature format.
        let prefix = Data("<!-- sparkle-signatures:\n".utf8)
        let prefixRange = try XCTUnwrap(signedData.range(of: prefix, options: .backwards))
        let contentData = signedData.subdata(in: 0..<prefixRange.lowerBound)
        let sigBlock = try XCTUnwrap(String(data: signedData.subdata(in: prefixRange.upperBound..<signedData.endIndex), encoding: .utf8))
        let feedSigMatch = try XCTUnwrap(sigBlock.range(of: #"edSignature:\s*([^\s]+)"#, options: .regularExpression))
        let feedSigBase64 = sigBlock[feedSigMatch].replacingOccurrences(of: "edSignature:", with: "").trimmingCharacters(in: .whitespaces)
        let feedSigBytes = try XCTUnwrap(Data(base64Encoded: feedSigBase64))
        XCTAssertEqual(feedSigBytes.count, 64)
        XCTAssertTrue(key.publicKey.isValidSignature(feedSigBytes, for: contentData))
        XCTAssertTrue(sigBlock.contains("length: \(contentData.count)"))

        // Verify enclosure URLs and archive EdDSA signatures match both payloads.
        let expectedBetaURL = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.0.4-beta.1/WeatherWallpaper-1.0.4-beta.1.zip"
        let expectedStableURL = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.0.3/WeatherWallpaper-1.0.3.zip"
        XCTAssertTrue(xml.contains("url=\"\(expectedBetaURL)\""))
        XCTAssertTrue(xml.contains("url=\"\(expectedStableURL)\""))
        XCTAssertTrue(SparkleUpdateController.isAllowedUpdateDownloadURL(URL(string: expectedBetaURL)!))
        XCTAssertTrue(SparkleUpdateController.isAllowedUpdateDownloadURL(URL(string: expectedStableURL)!))

        let sigRegex = try NSRegularExpression(pattern: "sparkle:edSignature=\"([^\"]+)\"")
        let matches = sigRegex.matches(in: xml, range: NSRange(xml.startIndex..<xml.endIndex, in: xml))
        XCTAssertEqual(matches.count, 2)
        let betaSig = try XCTUnwrap(Data(base64Encoded: String(xml[Range(matches[0].range(at: 1), in: xml)!])))
        let stableSig = try XCTUnwrap(Data(base64Encoded: String(xml[Range(matches[1].range(at: 1), in: xml)!])))
        XCTAssertTrue(key.publicKey.isValidSignature(betaSig, for: betaPayload))
        XCTAssertTrue(key.publicKey.isValidSignature(stableSig, for: stablePayload))

        // 5. Tampering with the merged appcast MUST fail closed and refuse to blind re-sign.
        let tamperedXML = xml.replacingOccurrences(of: "Faster cloud rendering", with: "Injected phishing link")
        let tamperedAppcastURL = tempDir.appendingPathComponent("tampered-appcast.xml")
        try Data(tamperedXML.utf8).write(to: tamperedAppcastURL)

        let tamperProc = Process()
        tamperProc.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        tamperProc.arguments = [
            scriptURL.path, "appcast", betaArchiveURL.path,
            "--short-version", "1.0.5",
            "--build", "6",
            "--merge", tamperedAppcastURL.path,
            "--key-path", keyURL.path,
            "--verify-public-key", pubKeyBase64,
            "--output", tempDir.appendingPathComponent("out-tampered.xml").path
        ]
        var tamperEnv = ProcessInfo.processInfo.environment
        tamperEnv["CLANG_MODULE_CACHE_PATH"] = "/tmp/clang-module-cache"
        tamperProc.environment = tamperEnv
        tamperProc.standardError = Pipe()
        try tamperProc.run()
        tamperProc.waitUntilExit()
        XCTAssertNotEqual(tamperProc.terminationStatus, 0, "sign-release.swift must refuse to merge a tampered appcast")

        // 6. Even a validly signed merged appcast containing <link>, <sparkle:releaseNotesLink>,
        //    or an off-repo enclosure URL MUST be rejected on merge.
        func writeValidlySignedAppcast(itemXML: String, to destination: URL) throws {
            let unsigned = """
            <?xml version="1.0" encoding="utf-8"?>
            <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
              <channel>
                <title>Weather Wallpaper Updates</title>
            \(itemXML)
              </channel>
            </rss>

            """
            let unsignedData = Data(unsigned.utf8)
            let sig = try key.signature(for: unsignedData).base64EncodedString()
            let signed = unsigned + "<!-- sparkle-signatures:\nedSignature: \(sig)\nlength: \(unsignedData.count)\n-->\n"
            try Data(signed.utf8).write(to: destination)
        }

        let validSigB64 = try key.signature(for: stablePayload).base64EncodedString()
        let disallowedSignedFeeds: [(String, String)] = [
            ("info-link", """
                <item>
                  <title>Version 1.0.3</title>
                  <sparkle:version>4</sparkle:version>
                  <link>https://evil.example/phish.dmg</link>
                  <enclosure url="\(expectedStableURL)" length="\(stablePayload.count)" type="application/octet-stream" sparkle:edSignature="\(validSigB64)" />
                </item>
            """),
            ("webview-notes", """
                <item>
                  <title>Version 1.0.3</title>
                  <sparkle:version>4</sparkle:version>
                  <sparkle:releaseNotesLink>https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.0.3</sparkle:releaseNotesLink>
                  <enclosure url="\(expectedStableURL)" length="\(stablePayload.count)" type="application/octet-stream" sparkle:edSignature="\(validSigB64)" />
                </item>
            """),
            ("off-repo-enclosure", """
                <item>
                  <title>Version 1.0.3</title>
                  <sparkle:version>4</sparkle:version>
                  <enclosure url="https://objects.githubusercontent.com/attacker/evil.zip" length="\(stablePayload.count)" type="application/octet-stream" sparkle:edSignature="\(validSigB64)" />
                </item>
            """)
        ]

        for (label, itemXML) in disallowedSignedFeeds {
            let badFeedURL = tempDir.appendingPathComponent("bad-\(label).xml")
            try writeValidlySignedAppcast(itemXML: itemXML, to: badFeedURL)

            let mergeProc = Process()
            mergeProc.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
            mergeProc.arguments = [
                scriptURL.path, "appcast", betaArchiveURL.path,
                "--short-version", "1.0.6",
                "--build", "7",
                "--merge", badFeedURL.path,
                "--key-path", keyURL.path,
                "--verify-public-key", pubKeyBase64,
                "--output", tempDir.appendingPathComponent("out-\(label).xml").path
            ]
            var mergeEnv = ProcessInfo.processInfo.environment
            mergeEnv["CLANG_MODULE_CACHE_PATH"] = "/tmp/clang-module-cache"
            mergeProc.environment = mergeEnv
            mergeProc.standardError = Pipe()
            try mergeProc.run()
            mergeProc.waitUntilExit()
            XCTAssertNotEqual(mergeProc.terminationStatus, 0, "sign-release.swift must refuse to merge disallowed item: \(label)")
        }
    }
}
