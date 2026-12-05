import AppKit
import Compression
import CryptoKit
import Darwin
import Foundation
import SwiftUI
import XCTest
@testable import WeatherWallpaper

final class UpdaterTests: XCTestCase {

    // MARK: - 1. Strict Semantic Versioning

    func testStrictSemanticVersionParsingAndPrecedence() throws {
        // Valid forms
        XCTAssertEqual(SemanticVersion(parsing: "v1.2.3")?.canonicalString, "1.2.3")
        XCTAssertEqual(SemanticVersion(parsing: "1.2.3", allowLeadingV: false)?.canonicalString, "1.2.3")
        XCTAssertEqual(SemanticVersion(parsing: "v0.0.0")?.canonicalString, "0.0.0")
        XCTAssertEqual(SemanticVersion(parsing: "v1.2.3-beta.1+build.99")?.canonicalString, "1.2.3-beta.1")
        XCTAssertTrue(try XCTUnwrap(SemanticVersion(parsing: "v1.2.3-rc.1")).isPrerelease)
        XCTAssertFalse(try XCTUnwrap(SemanticVersion(parsing: "v1.2.3+build.5")).isPrerelease)

        // Invalid forms must fail closed (return nil)
        let invalid = [
            "", "v", "1", "1.2", "1.2.3.4", "01.2.3", "1.02.3", "1.2.03",
            "-1.2.3", "1.-2.3", "vv1.2.3", "V1.2.3", " 1.2.3", "1.2.3 ",
            "1.2.3-", "1.2.3+", "1.2.3-01", "1.2.3-alpha..1", "1.2.3+a+b",
            "1.2.3_beta", "1.2.3-beta.1/evil", "1.2.3\n"
        ]
        for raw in invalid {
            XCTAssertNil(SemanticVersion(parsing: raw), "Expected invalid SemVer to be rejected: \(raw)")
        }
        XCTAssertNil(SemanticVersion(parsing: "v1.2.3", allowLeadingV: false))

        // SemVer 2.0.0 §11 precedence chain
        let ordered = [
            "1.0.0-alpha",
            "1.0.0-alpha.1",
            "1.0.0-alpha.beta",
            "1.0.0-beta",
            "1.0.0-beta.2",
            "1.0.0-beta.11",
            "1.0.0-rc.1",
            "1.0.0",
            "1.0.1",
            "1.1.0",
            "2.0.0"
        ].compactMap { SemanticVersion(parsing: $0) }
        XCTAssertEqual(ordered.count, 11)
        for index in 0..<(ordered.count - 1) {
            XCTAssertLessThan(ordered[index], ordered[index + 1])
            XCTAssertFalse(ordered[index + 1] < ordered[index])
        }

        // Build metadata ignored in equality and ordering (no same-version reinstall)
        let buildA = try XCTUnwrap(SemanticVersion(parsing: "1.2.3+build.1"))
        let buildB = try XCTUnwrap(SemanticVersion(parsing: "1.2.3+build.2"))
        XCTAssertEqual(buildA, buildB)
        XCTAssertFalse(buildB > buildA)
    }

    // MARK: - 2. Strict Network & URL Validation

    func testURLValidatorEnforcesHTTPSAndExactGitHubAllowlist() {
        // Allowed API & download URLs
        XCTAssertNoThrow(try UpdateURLValidator.validate(UpdatePolicy.latestReleaseEndpoint, for: .api))
        XCTAssertNoThrow(try UpdateURLValidator.validate(UpdatePolicy.releasesListEndpoint, for: .api))
        XCTAssertNoThrow(try UpdateURLValidator.validate(
            URL(string: "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/WeatherWallpaper-1.1.0.zip")!,
            for: .initialAssetDownload
        ))
        XCTAssertNoThrow(try UpdateURLValidator.validate(
            URL(string: "https://objects.githubusercontent.com/github-production-release-asset-123/abc?sig=xyz")!,
            for: .redirectedAssetDownload
        ))
        XCTAssertNoThrow(try UpdateURLValidator.validate(
            URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset-123/abc")!,
            for: .redirectedAssetDownload
        ))

        // Disallowed URLs (scheme downgrade, spoofed hosts, credentials, ports, wrong repo, traversal)
        let forbiddenDownloads = [
            "http://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/app.zip",
            "http://objects.githubusercontent.com/abc",
            "file:///Applications/Weather%20Wallpaper.app",
            "https://evilgithub.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/app.zip",
            "https://github.com.evil.example/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/app.zip",
            "https://raw.githubusercontent.com/tixtixtixtix/weather-wallpaper/main/app.zip",
            "https://evil.objects.githubusercontent.com/abc",
            "https://github.com./tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/app.zip",
            "https://github.com@evil.example/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/app.zip",
            "https://user:pass@github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/app.zip",
            "https://github.com:8443/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/app.zip",
            "https://github.com/attacker/other-repo/releases/download/v1.1.0/app.zip",
            "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/../../attacker/repo/app.zip"
        ]
        for raw in forbiddenDownloads {
            if let url = URL(string: raw) {
                XCTAssertThrowsError(
                    try UpdateURLValidator.validate(url, for: .initialAssetDownload),
                    "Expected URL to be blocked: \(raw)"
                )
            }
        }

        // Wrong API host or path must fail closed
        XCTAssertThrowsError(try UpdateURLValidator.validate(
            URL(string: "https://api.github.com/repos/other/repo/releases/latest")!,
            for: .api
        ))
        XCTAssertThrowsError(try UpdateURLValidator.validate(
            URL(string: "https://github.com/repos/tixtixtixtix/weather-wallpaper/releases/latest")!,
            for: .api
        ))

        // Safe Releases web URL construction never trusts raw arbitrary paths
        XCTAssertEqual(
            UpdateURLValidator.safeReleasesWebURL(forValidatedTag: "v1.2.3").absoluteString,
            "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.2.3"
        )
        XCTAssertEqual(
            UpdateURLValidator.safeReleasesWebURL(forValidatedTag: "../../attacker").absoluteString,
            UpdatePolicy.releasesWebURL.absoluteString
        )
        XCTAssertEqual(
            UpdateURLValidator.safeReleasesWebURL(forValidatedTag: nil).absoluteString,
            UpdatePolicy.releasesWebURL.absoluteString
        )
    }

    func testSecureNetworkTransportFollowsAllowedRedirectAndBlocksUntrustedRedirects() async throws {
        MockUpdateURLProtocol.reset()
        defer { MockUpdateURLProtocol.reset() }

        let transport = SecureUpdateNetworkTransport {
            let config = SecureUpdateNetworkTransport.defaultHardenedConfiguration()
            config.protocolClasses = [MockUpdateURLProtocol.self]
            return config
        }

        let initialURL = URL(string: "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0/WeatherWallpaper-1.1.0.zip")!
        let allowedCDNURL = URL(string: "https://objects.githubusercontent.com/signed/WeatherWallpaper-1.1.0.zip")!
        let payload = Data("verified-archive-bytes".utf8)

        // 1. Allowed redirect github.com -> objects.githubusercontent.com succeeds and writes 0600 file
        MockUpdateURLProtocol.handler = { request in
            if request.url == initialURL {
                let response = HTTPURLResponse(
                    url: initialURL,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": allowedCDNURL.absoluteString]
                )!
                return (response, Data())
            }
            let response = HTTPURLResponse(
                url: allowedCDNURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return (response, payload)
        }

        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let destOK = tempDir.appendingPathComponent("ok.zip")

        let downloaded = try await transport.downloadFile(
            from: initialURL,
            to: destOK,
            maxBytes: 1024 * 1024,
            timeout: 10,
            onProgress: { _, _ in }
        )
        XCTAssertEqual(downloaded.byteCount, Int64(payload.count))
        XCTAssertEqual(downloaded.sha256, Data(SHA256.hash(data: payload)))
        var st = stat()
        XCTAssertEqual(lstat(destOK.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)

        // 2. Disallowed redirect -> https://evil.example.com MUST be blocked before contacting evil host
        let evilURL = URL(string: "https://evil.example.com/malware.zip")!
        var contactedEvilHost = false
        MockUpdateURLProtocol.handler = { request in
            if request.url?.host == "evil.example.com" {
                contactedEvilHost = true
            }
            let response = HTTPURLResponse(
                url: initialURL,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": evilURL.absoluteString]
            )!
            return (response, Data())
        }

        let destBlocked = tempDir.appendingPathComponent("blocked.zip")
        do {
            _ = try await transport.downloadFile(
                from: initialURL,
                to: destBlocked,
                maxBytes: 1024 * 1024,
                timeout: 10,
                onProgress: { _, _ in }
            )
            XCTFail("Expected disallowed redirect to throw")
        } catch let error as UpdateError {
            if case .disallowedURL = error {
                // Expected
            } else {
                XCTFail("Expected disallowedURL, got \(error)")
            }
        }
        XCTAssertFalse(contactedEvilHost, "Forbidden redirect target must never be contacted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destBlocked.path), "Partial file must be deleted on error")

        // 3. Plaintext HTTP downgrade redirect MUST be blocked
        MockUpdateURLProtocol.handler = { _ in
            let response = HTTPURLResponse(
                url: initialURL,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": "http://objects.githubusercontent.com/downgrade.zip"]
            )!
            return (response, Data())
        }
        let destDowngrade = tempDir.appendingPathComponent("downgrade.zip")
        do {
            _ = try await transport.downloadFile(
                from: initialURL,
                to: destDowngrade,
                maxBytes: 1024 * 1024,
                timeout: 10,
                onProgress: { _, _ in }
            )
            XCTFail("Expected HTTP downgrade redirect to throw")
        } catch let error as UpdateError {
            if case .disallowedURL = error { } else { XCTFail("Unexpected error: \(error)") }
        }

        // 4. Excessive redirect loop MUST fail closed with tooManyRedirects
        MockUpdateURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": allowedCDNURL.absoluteString]
            )!
            return (response, Data())
        }
        let destLoop = tempDir.appendingPathComponent("loop.zip")
        do {
            _ = try await transport.downloadFile(
                from: initialURL,
                to: destLoop,
                maxBytes: 1024 * 1024,
                timeout: 10,
                onProgress: { _, _ in }
            )
            XCTFail("Expected redirect loop to fail")
        } catch let error as UpdateError {
            XCTAssertEqual(error, .tooManyRedirects)
        }

        // 5. Oversized payload MUST abort and delete partial file
        let bigChunk = Data(repeating: 0x41, count: 4096)
        MockUpdateURLProtocol.handler = { _ in
            let response = HTTPURLResponse(
                url: allowedCDNURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (response, bigChunk)
        }
        let destBig = tempDir.appendingPathComponent("big.zip")
        do {
            _ = try await transport.downloadFile(
                from: allowedCDNURL,
                to: destBig,
                maxBytes: 1024,
                timeout: 10,
                onProgress: { _, _ in }
            )
            XCTFail("Expected oversized download to fail")
        } catch let error as UpdateError {
            XCTAssertEqual(error, .responseTooLarge)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destBig.path))
    }

    func testETag304AndRateLimitFallbackViaGitHubWebRedirect() async throws {
        MockUpdateURLProtocol.reset()
        defer { MockUpdateURLProtocol.reset() }

        let transport = SecureUpdateNetworkTransport {
            let config = SecureUpdateNetworkTransport.defaultHardenedConfiguration()
            config.protocolClasses = [MockUpdateURLProtocol.self]
            return config
        }

        // Strict tag extraction from /releases/latest Location header
        XCTAssertEqual(
            UpdateURLValidator.extractValidatedTag(
                fromLatestReleaseRedirect: "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.0.0"
            )?.version.canonicalString,
            "1.0.0"
        )
        XCTAssertNil(UpdateURLValidator.extractValidatedTag(
            fromLatestReleaseRedirect: "https://evil.example/tixtixtixtix/weather-wallpaper/releases/tag/v2.0.0"
        ))
        XCTAssertNil(UpdateURLValidator.extractValidatedTag(
            fromLatestReleaseRedirect: "https://github.com/attacker/other-repo/releases/tag/v2.0.0"
        ))
        XCTAssertNil(UpdateURLValidator.extractValidatedTag(
            fromLatestReleaseRedirect: "http://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v2.0.0"
        ))
        XCTAssertNil(UpdateURLValidator.extractValidatedTag(
            fromLatestReleaseRedirect: "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v2.0.0-beta.1"
        ))

        // 1. ETag + 304 Not Modified reuses cached response without consuming rate-limit quota
        let downloadBase = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0"
        let releaseJSON = Data("""
        {
          "tag_name": "v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": [{
            "name": "WeatherWallpaper-1.1.0.zip",
            "size": 1024,
            "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip",
            "digest": "sha256:\(String(repeating: "a", count: 64))"
          }]
        }
        """.utf8)

        var seenIfNoneMatch: String?
        MockUpdateURLProtocol.handler = { request in
            if let inm = request.value(forHTTPHeaderField: "If-None-Match") {
                seenIfNoneMatch = inm
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 304,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["ETag": "\"etag-v110\""]
                )!
                return (response, Data())
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["ETag": "\"etag-v110\""]
            )!
            return (response, releaseJSON)
        }

        let client = GitHubReleaseClient(transport: transport)
        let first = try await client.checkForUpdate(
            currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0),
            includePrereleases: false,
            architecture: .arm64
        )
        XCTAssertEqual(first?.version.canonicalString, "1.1.0")
        XCTAssertNil(seenIfNoneMatch)

        let second = try await client.checkForUpdate(
            currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0),
            includePrereleases: false,
            architecture: .arm64
        )
        XCTAssertEqual(second?.version.canonicalString, "1.1.0")
        XCTAssertEqual(seenIfNoneMatch, "\"etag-v110\"")

        // 2. When api.github.com is rate-limited AND github.com/releases/latest points to v1.0.0,
        //    running v1.0.0 reports up-to-date (nil) cleanly instead of failing with rate-limit error!
        let freshClient = GitHubReleaseClient(transport: transport)
        MockUpdateURLProtocol.handler = { request in
            if request.url?.host == "api.github.com" {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 403,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "x-ratelimit-remaining": "0",
                        "x-ratelimit-reset": "1800003600"
                    ]
                )!
                return (response, Data("{\"message\":\"API rate limit exceeded\"}".utf8))
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Location": "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.0.0"
                ]
            )!
            return (response, Data())
        }

        let upToDateResult = try await freshClient.checkForUpdate(
            currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0),
            includePrereleases: false,
            architecture: .arm64
        )
        XCTAssertNil(upToDateResult, "Rate-limited check should still confirm up-to-date via official github.com redirect")

        // 3. When api.github.com is rate-limited AND github.com/releases/latest points to a newer v1.2.0,
        //    fail closed for auto-install while surfacing the newer version tag and reset time.
        MockUpdateURLProtocol.handler = { request in
            if request.url?.host == "api.github.com" {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 403,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "x-ratelimit-remaining": "0",
                        "x-ratelimit-reset": "1800003600"
                    ]
                )!
                return (response, Data())
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Location": "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.2.0"
                ]
            )!
            return (response, Data())
        }

        do {
            _ = try await freshClient.checkForUpdate(
                currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0),
                includePrereleases: false,
                architecture: .arm64
            )
            XCTFail("Expected fail-closed rateLimited error with newerVersionTag")
        } catch let UpdateError.rateLimited(resetAt, newerTag) {
            XCTAssertEqual(resetAt, Date(timeIntervalSince1970: 1_800_003_600))
            XCTAssertEqual(newerTag, "v1.2.0")
        }
    }

    // MARK: - 3. Release Selection

    func testReleaseSelectionIgnoresDraftsPrereleasesDowngradesAndDSYMs() throws {
        let current = SemanticVersion(major: 1, minor: 0, patch: 0)
        let baseURL = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download"

        let draft = GitHubReleaseDTO(
            tagName: "v9.0.0",
            name: "Draft",
            body: nil,
            draft: true,
            prerelease: false,
            publishedAt: nil,
            assets: [GitHubReleaseAssetDTO(name: "WeatherWallpaper-9.0.0.zip", size: 1000, browserDownloadURL: "\(baseURL)/v9.0.0/WeatherWallpaper-9.0.0.zip", digest: nil)]
        )
        let prereleaseFlagged = GitHubReleaseDTO(
            tagName: "v1.2.0-beta.1",
            name: "Beta",
            body: "Beta notes",
            draft: false,
            prerelease: true,
            publishedAt: "2026-12-01T10:00:00Z",
            assets: [GitHubReleaseAssetDTO(name: "WeatherWallpaper-1.2.0-beta.1.zip", size: 1000, browserDownloadURL: "\(baseURL)/v1.2.0-beta.1/WeatherWallpaper-1.2.0-beta.1.zip", digest: nil)]
        )
        // SemVer prerelease tag even when GitHub's prerelease boolean is false must still be treated as prerelease!
        let disguisedPrerelease = GitHubReleaseDTO(
            tagName: "v1.3.0-rc.1",
            name: "RC",
            body: nil,
            draft: false,
            prerelease: false,
            publishedAt: nil,
            assets: [GitHubReleaseAssetDTO(name: "WeatherWallpaper-1.3.0-rc.1.zip", size: 1000, browserDownloadURL: "\(baseURL)/v1.3.0-rc.1/WeatherWallpaper-1.3.0-rc.1.zip", digest: nil)]
        )
        let downgrade = GitHubReleaseDTO(
            tagName: "v0.9.9",
            name: "Old",
            body: nil,
            draft: false,
            prerelease: false,
            publishedAt: nil,
            assets: [GitHubReleaseAssetDTO(name: "WeatherWallpaper-0.9.9.zip", size: 1000, browserDownloadURL: "\(baseURL)/v0.9.9/WeatherWallpaper-0.9.9.zip", digest: nil)]
        )
        let equal = GitHubReleaseDTO(
            tagName: "v1.0.0",
            name: "Same",
            body: nil,
            draft: false,
            prerelease: false,
            publishedAt: nil,
            assets: [GitHubReleaseAssetDTO(name: "WeatherWallpaper-1.0.0.zip", size: 1000, browserDownloadURL: "\(baseURL)/v1.0.0/WeatherWallpaper-1.0.0.zip", digest: nil)]
        )
        let stableNew = GitHubReleaseDTO(
            tagName: "v1.1.0",
            name: "Weather Wallpaper 1.1.0",
            body: "## Changes\n- Faster clouds",
            draft: false,
            prerelease: false,
            publishedAt: "2026-12-02T12:00:00Z",
            assets: [
                GitHubReleaseAssetDTO(name: "WeatherWallpaper-1.1.0.dSYM.zip", size: 9000, browserDownloadURL: "\(baseURL)/v1.1.0/WeatherWallpaper-1.1.0.dSYM.zip", digest: nil),
                GitHubReleaseAssetDTO(name: "WeatherWallpaper-1.1.0-x86_64.zip", size: 5000, browserDownloadURL: "\(baseURL)/v1.1.0/WeatherWallpaper-1.1.0-x86_64.zip", digest: nil),
                GitHubReleaseAssetDTO(name: "WeatherWallpaper-1.1.0-arm64.zip", size: 5000, browserDownloadURL: "\(baseURL)/v1.1.0/WeatherWallpaper-1.1.0-arm64.zip", digest: "sha256:" + String(repeating: "a", count: 64)),
                GitHubReleaseAssetDTO(name: "WeatherWallpaper-1.1.0-arm64.zip.sig", size: 64, browserDownloadURL: "\(baseURL)/v1.1.0/WeatherWallpaper-1.1.0-arm64.zip.sig", digest: nil)
            ]
        )

        // Stable mode: picks v1.1.0 arm64 zip, ignores draft, both prereleases, downgrade, equal, and dSYM
        let selectedStable = try GitHubReleaseSelector.selectUpdate(
            from: [draft, prereleaseFlagged, disguisedPrerelease, downgrade, equal, stableNew],
            currentVersion: current,
            includePrereleases: false,
            architecture: .arm64
        )
        XCTAssertEqual(selectedStable?.version.canonicalString, "1.1.0")
        XCTAssertEqual(selectedStable?.archiveAsset.name, "WeatherWallpaper-1.1.0-arm64.zip")
        XCTAssertEqual(selectedStable?.signatureAsset?.name, "WeatherWallpaper-1.1.0-arm64.zip.sig")

        // Prerelease mode: picks highest non-draft (v1.3.0-rc.1), STILL ignores draft v9.0.0
        let selectedPre = try GitHubReleaseSelector.selectUpdate(
            from: [draft, prereleaseFlagged, disguisedPrerelease, stableNew],
            currentVersion: current,
            includePrereleases: true,
            architecture: .arm64
        )
        XCTAssertEqual(selectedPre?.version.canonicalString, "1.3.0-rc.1")
        XCTAssertTrue(selectedPre?.isPrerelease == true)

        // Only equal/downgrade/draft -> returns nil
        let noneAvailable = try GitHubReleaseSelector.selectUpdate(
            from: [draft, downgrade, equal],
            currentVersion: current,
            includePrereleases: true,
            architecture: .arm64
        )
        XCTAssertNil(noneAvailable)

        // Ambiguous zip assets must fail closed
        let ambiguous = GitHubReleaseDTO(
            tagName: "v1.1.0",
            name: nil,
            body: nil,
            draft: false,
            prerelease: false,
            publishedAt: nil,
            assets: [
                GitHubReleaseAssetDTO(name: "WeatherWallpaper-a.zip", size: 1000, browserDownloadURL: "\(baseURL)/v1.1.0/WeatherWallpaper-a.zip", digest: nil),
                GitHubReleaseAssetDTO(name: "WeatherWallpaper-b.zip", size: 1000, browserDownloadURL: "\(baseURL)/v1.1.0/WeatherWallpaper-b.zip", digest: nil)
            ]
        )
        XCTAssertThrowsError(try GitHubReleaseSelector.selectUpdate(
            from: [ambiguous],
            currentVersion: current,
            includePrereleases: false,
            architecture: .arm64
        )) { error in
            XCTAssertEqual(error as? UpdateError, .ambiguousAsset)
        }
    }

    // MARK: - 4. Cryptographic Integrity (SHA-256) & Authenticity (Ed25519)

    func testDigestChecksumAndEd25519Verification() throws {
        let sampleData = Data("release-archive-payload".utf8)
        let digest = Data(SHA256.hash(data: sampleData))
        let hex = UpdateCrypto.hexString(for: digest)

        // GitHub API digest format
        XCTAssertEqual(try UpdateCrypto.parseAPIDigest("sha256:\(hex)"), digest)
        XCTAssertThrowsError(try UpdateCrypto.parseAPIDigest("md5:\(hex)"))
        XCTAssertThrowsError(try UpdateCrypto.parseAPIDigest("sha256:short"))
        XCTAssertThrowsError(try UpdateCrypto.parseAPIDigest("sha256:" + String(repeating: "z", count: 64)))

        // Checksum files (GNU, BSD, single-asset bare, conflicting duplicates)
        let manifest = Data("""
        # Release checksums
        \(String(repeating: "0", count: 64))  OtherFile.zip
        \(hex)  ./WeatherWallpaper-1.1.0.zip
        """.utf8)
        XCTAssertEqual(
            try UpdateCrypto.parseChecksumFile(manifest, forAssetNamed: "WeatherWallpaper-1.1.0.zip", isSingleAssetFile: false),
            digest
        )
        XCTAssertThrowsError(try UpdateCrypto.parseChecksumFile(manifest, forAssetNamed: "Missing.zip", isSingleAssetFile: false))

        let bsd = Data("SHA256 (WeatherWallpaper-1.1.0.zip) = \(hex)\n".utf8)
        XCTAssertEqual(
            try UpdateCrypto.parseChecksumFile(bsd, forAssetNamed: "WeatherWallpaper-1.1.0.zip", isSingleAssetFile: false),
            digest
        )

        let bare = Data("\(hex)\n".utf8)
        XCTAssertEqual(
            try UpdateCrypto.parseChecksumFile(bare, forAssetNamed: "WeatherWallpaper-1.1.0.zip", isSingleAssetFile: true),
            digest
        )
        XCTAssertThrowsError(
            try UpdateCrypto.parseChecksumFile(bare, forAssetNamed: "WeatherWallpaper-1.1.0.zip", isSingleAssetFile: false),
            "Bare hash without filename must not be accepted from a multi-file manifest"
        )

        let conflicting = Data("""
        \(hex)  WeatherWallpaper-1.1.0.zip
        \(String(repeating: "1", count: 64))  WeatherWallpaper-1.1.0.zip
        """.utf8)
        XCTAssertThrowsError(try UpdateCrypto.parseChecksumFile(conflicting, forAssetNamed: "WeatherWallpaper-1.1.0.zip", isSingleAssetFile: false))

        // Detached Ed25519 signature verification (raw 64-byte AND Base64-encoded 64-byte)
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("archive.zip")
        try sampleData.write(to: fileURL)

        let signingKey = Curve25519.Signing.PrivateKey()
        let publicKeyBase64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
        let rawSignature = try signingKey.signature(for: sampleData)
        let base64Signature = Data((rawSignature.base64EncodedString() + "\n").utf8)

        XCTAssertNoThrow(try UpdateCrypto.verifyDetachedEd25519Signature(
            signatureData: rawSignature,
            forFileAt: fileURL,
            expectedSHA256: digest,
            publicKeyBase64: publicKeyBase64,
            maxArchiveBytes: 1024 * 1024
        ))
        XCTAssertNoThrow(try UpdateCrypto.verifyDetachedEd25519Signature(
            signatureData: base64Signature,
            forFileAt: fileURL,
            expectedSHA256: digest,
            publicKeyBase64: publicKeyBase64,
            maxArchiveBytes: 1024 * 1024
        ))

        // Wrong public key fails closed
        let wrongKeyBase64 = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertThrowsError(try UpdateCrypto.verifyDetachedEd25519Signature(
            signatureData: rawSignature,
            forFileAt: fileURL,
            expectedSHA256: digest,
            publicKeyBase64: wrongKeyBase64,
            maxArchiveBytes: 1024 * 1024
        )) { error in
            XCTAssertEqual(error as? UpdateError, .invalidSignature)
        }

        // Tampered file fails closed
        var tampered = sampleData
        tampered[0] ^= 0xFF
        try tampered.write(to: fileURL)
        XCTAssertThrowsError(try UpdateCrypto.verifyDetachedEd25519Signature(
            signatureData: rawSignature,
            forFileAt: fileURL,
            expectedSHA256: digest,
            publicKeyBase64: publicKeyBase64,
            maxArchiveBytes: 1024 * 1024
        )) { error in
            XCTAssertEqual(error as? UpdateError, .digestMismatch)
        }
    }

    // MARK: - 5. Safe Release Notes Sanitizer

    func testReleaseNotesSanitizerStripsHTMLScriptsControlCharsAndUnsafeLinks() {
        let hostile = """
        ## What's New
        <!-- hidden comment -->
        <script>alert('xss')</script>
        <style>body { display: none; }</style>
        - Improved **clouds** <img src=x onerror=alert(1)>
        - Safe link: [GitHub](https://github.com/tixtixtixtix/weather-wallpaper)
        - Bad links: [JS](javascript:alert(1)) and [Local](file:///etc/passwd) and [HTTP](http://example.com)
        - Trojan bidi: \u{202E}reversed\u{202C} and ctrl\u{0007}bell
        """

        let sanitized = ReleaseNotesSanitizer.sanitizeRawText(hostile)
        XCTAssertFalse(sanitized.contains("<script"))
        XCTAssertFalse(sanitized.contains("alert('xss')"))
        XCTAssertFalse(sanitized.contains("<style"))
        XCTAssertFalse(sanitized.contains("<img"))
        XCTAssertFalse(sanitized.contains("hidden comment"))
        XCTAssertFalse(sanitized.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x07 })

        let blocks = ReleaseNotesSanitizer.parseBlocks(from: hostile)
        XCTAssertEqual(blocks.first, .heading(level: 2, text: "What's New"))

        let safeLine = ReleaseNotesSanitizer.safeInlineAttributedString(
            from: "[GitHub](https://github.com/tixtixtixtix/weather-wallpaper) [JS](javascript:alert(1)) [File](file:///etc/passwd) [HTTP](http://example.com)"
        )
        let links = safeLine.runs.compactMap(\.link)
        XCTAssertEqual(links.map(\.absoluteString), ["https://github.com/tixtixtixtix/weather-wallpaper"])
    }

    // MARK: - 6. Safe ZIP Extraction (Zip Slip, Symlinks, Zip Bombs, Parser Differentials)

    func testSafeZipExtractorUnpacksValidStoredDeflateAndInternalSymlinkAppBundle() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let plistBytes = makeInfoPlistData(version: "1.1.0", bundleID: UpdatePolicy.expectedBundleIdentifier)
        let execBytes = Data("#!/bin/sh\necho ok\n".utf8)
        let largeText = Data(repeating: 0x42, count: 16_384)

        let zipData = try TestZipBuilder.build(entries: [
            .directory("Weather Wallpaper.app/"),
            .directory("Weather Wallpaper.app/Contents/"),
            .directory("Weather Wallpaper.app/Contents/MacOS/"),
            .directory("Weather Wallpaper.app/Contents/Frameworks/Foo.framework/Versions/A/"),
            .file("Weather Wallpaper.app/Contents/Info.plist", data: plistBytes, deflate: true, mode: 0o644),
            // Deliberately include setuid bit to verify extractor strips dangerous bits!
            .file("Weather Wallpaper.app/Contents/MacOS/Weather Wallpaper", data: execBytes, deflate: false, mode: 0o4755),
            .file("Weather Wallpaper.app/Contents/Frameworks/Foo.framework/Versions/A/Foo", data: largeText, deflate: true, mode: 0o644),
            .symlink("Weather Wallpaper.app/Contents/Frameworks/Foo.framework/Versions/Current", target: "A"),
            .symlink("Weather Wallpaper.app/Contents/Frameworks/Foo.framework/Foo", target: "Versions/Current/Foo"),
            // Benign macOS resource metadata tree is safely skipped.
            .directory("__MACOSX/"),
            .file("__MACOSX/._Weather Wallpaper.app", data: Data([0x00, 0x05]), deflate: false, mode: 0o644)
        ])

        let zipURL = tempDir.appendingPathComponent("valid.zip")
        try zipData.write(to: zipURL)
        let extractDir = tempDir.appendingPathComponent("extract", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let extractedApp = try SafeZipExtractor.extractAppBundle(from: zipURL, into: extractDir)
        XCTAssertEqual(extractedApp.lastPathComponent, "Weather Wallpaper.app")
        XCTAssertFalse(FileManager.default.fileExists(atPath: extractDir.appendingPathComponent("__MACOSX").path))

        let extractedExec = extractedApp.appendingPathComponent("Contents/MacOS/Weather Wallpaper")
        XCTAssertEqual(try Data(contentsOf: extractedExec), execBytes)
        var execStat = stat()
        XCTAssertEqual(lstat(extractedExec.path, &execStat), 0)
        // Setuid bit must be stripped while retaining 0755!
        XCTAssertEqual(execStat.st_mode & 0o7777, 0o755)

        let linkedFrameworkFile = extractedApp.appendingPathComponent("Contents/Frameworks/Foo.framework/Foo")
        XCTAssertEqual(try Data(contentsOf: linkedFrameworkFile), largeText)
    }

    func testSafeZipExtractorBlocksZipSlipSymlinksSpecialFilesCollisionsAndBombs() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func assertRejected(_ name: String, entries: [TestZipBuilder.Entry], mutate: ((inout Data) -> Void)? = nil) throws {
            var zipData = try TestZipBuilder.build(entries: entries)
            mutate?(&zipData)
            let zipURL = tempDir.appendingPathComponent("\(name).zip")
            try zipData.write(to: zipURL)
            let extractDir = tempDir.appendingPathComponent("extract-\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

            XCTAssertThrowsError(
                try SafeZipExtractor.extractAppBundle(from: zipURL, into: extractDir, maxUncompressedBytes: 64 * 1024),
                "Malicious archive '\(name)' must be rejected"
            )
        }

        // 1. Zip Slip via ..
        try assertRejected("zipslip-root", entries: [
            .file("../escaped.txt", data: Data("pwn".utf8), deflate: false, mode: 0o644)
        ])
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("escaped.txt").path))

        // 2. Nested Zip Slip
        try assertRejected("zipslip-nested", entries: [
            .file("Weather Wallpaper.app/Contents/../../escaped2.txt", data: Data("pwn".utf8), deflate: false, mode: 0o644)
        ])

        // 3. Absolute path
        try assertRejected("absolute-path", entries: [
            .file("/tmp/pwn.txt", data: Data("pwn".utf8), deflate: false, mode: 0o644)
        ])

        // 4. Absolute symlink target
        try assertRejected("absolute-symlink", entries: [
            .directory("Weather Wallpaper.app/Contents/"),
            .symlink("Weather Wallpaper.app/Contents/evil", target: "/etc/passwd")
        ])

        // 5. Escaping relative symlink
        try assertRejected("escaping-symlink", entries: [
            .directory("Weather Wallpaper.app/Contents/"),
            .symlink("Weather Wallpaper.app/Contents/evil", target: "../../outside")
        ])

        // 6. Symlink directory traversal write attack
        try assertRejected("symlink-dir-write", entries: [
            .directory("Weather Wallpaper.app/Contents/"),
            .symlink("Weather Wallpaper.app/Contents/MacOS", target: "Resources"),
            .file("Weather Wallpaper.app/Contents/MacOS/payload", data: Data("x".utf8), deflate: false, mode: 0o644)
        ])

        // 7. Symlink cycle
        try assertRejected("symlink-cycle", entries: [
            .directory("Weather Wallpaper.app/Contents/"),
            .symlink("Weather Wallpaper.app/Contents/a", target: "b"),
            .symlink("Weather Wallpaper.app/Contents/b", target: "a")
        ])

        // 8. Disallowed special file (FIFO)
        try assertRejected("fifo-entry", entries: [
            .special("Weather Wallpaper.app/Contents/pipe", mode: 0o010644)
        ])

        // 9. Case-insensitive APFS path collision
        try assertRejected("case-collision", entries: [
            .file("Weather Wallpaper.app/Contents/Info.plist", data: Data("a".utf8), deflate: false, mode: 0o644),
            .file("Weather Wallpaper.app/Contents/INFO.PLIST", data: Data("b".utf8), deflate: false, mode: 0o644)
        ])

        // 10. Zip bomb exceeding maxUncompressedBytes
        try assertRejected("zip-bomb", entries: [
            .file("Weather Wallpaper.app/Contents/big.bin", data: Data(repeating: 0, count: 128 * 1024), deflate: true, mode: 0o644)
        ])

        // 11. CRC-32 mismatch (single bit flip in compressed payload)
        try assertRejected("crc-mismatch", entries: [
            .file("Weather Wallpaper.app/Contents/Info.plist", data: Data("hello world".utf8), deflate: false, mode: 0o644)
        ]) { data in
            // Flip a byte inside the stored payload right after the 30-byte local header + filename.
            let payloadIdx = 30 + "Weather Wallpaper.app/Contents/Info.plist".utf8.count
            data[payloadIdx] ^= 0x01
        }

        // 12. Encrypted entry flag set
        try assertRejected("encrypted", entries: [
            .file("Weather Wallpaper.app/Contents/Info.plist", data: Data("secret".utf8), deflate: false, mode: 0o644, flags: 0x0001)
        ])

        // 13. Non-.app top-level file dropped alongside app
        try assertRejected("stray-top-level", entries: [
            .file("Weather Wallpaper.app/Contents/Info.plist", data: Data("ok".utf8), deflate: false, mode: 0o644),
            .file("README.txt", data: Data("stray".utf8), deflate: false, mode: 0o644)
        ])

        // 14. Local-vs-Central filename mismatch (parser differential defense)
        try assertRejected("local-central-mismatch", entries: [
            .file("Weather Wallpaper.app/Contents/Info.plist", data: Data("ok".utf8), deflate: false, mode: 0o644)
        ]) { data in
            // Mutate last character of filename in Local File Header (offset 30) while leaving Central Directory intact.
            let localNameEnd = 30 + "Weather Wallpaper.app/Contents/Info.plist".utf8.count - 1
            data[localNameEnd] = UInt8(ascii: "X")
        }

        // 15. Forged-small-header Zip Bomb (deflate stream expands beyond declared header uncompressed size)
        try assertRejected("forged-header-bomb", entries: [
            .file("Weather Wallpaper.app/Contents/payload.bin", data: Data(repeating: 0x41, count: 4096), deflate: true, mode: 0o644)
        ]) { data in
            // Overwrite Central Directory's uncompressedSize (offset cdStart + 24) to claim only 16 bytes.
            if let cdRange = data.range(of: Data([0x50, 0x4B, 0x01, 0x02])) {
                let uOffset = cdRange.lowerBound + 24
                data[uOffset] = 16
                data[uOffset + 1] = 0
                data[uOffset + 2] = 0
                data[uOffset + 3] = 0
            }
        }
    }

    func testRealMacOSCodeSignatureVerificationAndTamperDetection() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let signedApp = tempDir.appendingPathComponent("Weather Wallpaper.app", isDirectory: true)
        try createMockAppBundle(at: signedApp, version: "1.1.0", marker: "signed-v1.1.0")

        func runCodesign(app: URL, identifier: String) throws {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            proc.arguments = ["--force", "--sign", "-", "--identifier", identifier, app.path]
            try proc.run()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0)
        }

        try runCodesign(app: signedApp, identifier: UpdatePolicy.expectedBundleIdentifier)

        let identity = try AppBundleVerifier.inspectSigningIdentity(of: signedApp)
        XCTAssertEqual(identity.bundleIdentifier, UpdatePolicy.expectedBundleIdentifier)
        XCTAssertTrue(identity.isAdHoc)
        XCTAssertNil(identity.teamIdentifier)
        XCTAssertFalse(identity.hasVerifiedDeveloperTeam)

        // Ad-hoc build WITHOUT Ed25519 verification MUST fail closed!
        XCTAssertThrowsError(try AppBundleVerifier.verifyCandidateCodeSignature(
            at: signedApp,
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            runningIdentity: identity,
            verifiedByDetachedEd25519: false
        )) { error in
            XCTAssertEqual(error as? UpdateError, .missingTrustAnchor)
        }

        // Ad-hoc build WITH verified Ed25519 signature passes structural code-signature check.
        XCTAssertNoThrow(try AppBundleVerifier.verifyCandidateCodeSignature(
            at: signedApp,
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            runningIdentity: identity,
            verifiedByDetachedEd25519: true
        ))

        // Tampering with a single sealed resource byte after signing MUST fail closed!
        let markerURL = signedApp.appendingPathComponent("Contents/Resources/marker.txt")
        try Data("tampered!".utf8).write(to: markerURL)
        XCTAssertThrowsError(try AppBundleVerifier.verifyCandidateCodeSignature(
            at: signedApp,
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            runningIdentity: identity,
            verifiedByDetachedEd25519: true
        )) { error in
            if case .codeSignatureInvalid = error as? UpdateError { } else { XCTFail("Expected codeSignatureInvalid, got \(error)") }
        }

        // Wrong signing identifier MUST fail closed even when Ed25519 passed!
        let spoofedApp = tempDir.appendingPathComponent("Spoofed.app", isDirectory: true)
        try createMockAppBundle(at: spoofedApp, version: "1.1.0", marker: "spoof")
        try runCodesign(app: spoofedApp, identifier: "com.attacker.spoof")
        XCTAssertThrowsError(try AppBundleVerifier.verifyCandidateCodeSignature(
            at: spoofedApp,
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            runningIdentity: identity,
            verifiedByDetachedEd25519: true
        )) { error in
            if case .signingIdentityMismatch = error as? UpdateError { } else { XCTFail("Expected signingIdentityMismatch, got \(error)") }
        }
    }

    func testStagingWorkspaceEnforcesOwnerOnly0700SameVolumeAndCleansUpOnDeinit() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetApp = tempDir.appendingPathComponent("Weather Wallpaper.app", isDirectory: true)
        try createMockAppBundle(at: targetApp, version: "1.0.0", marker: "v1")

        var targetStat = stat()
        XCTAssertEqual(stat(tempDir.path, &targetStat), 0)

        var capturedRoot: URL?
        do {
            let staging = try AppBundleInstaller.StagingWorkspace(forTargetApp: targetApp)
            capturedRoot = staging.rootURL

            var rootStat = stat()
            XCTAssertEqual(lstat(staging.rootURL.path, &rootStat), 0)
            XCTAssertEqual(rootStat.st_mode & S_IFMT, S_IFDIR)
            XCTAssertEqual(rootStat.st_mode & 0o777, 0o700)
            XCTAssertEqual(rootStat.st_uid, getuid())
            XCTAssertEqual(rootStat.st_dev, targetStat.st_dev)

            var extractStat = stat()
            XCTAssertEqual(lstat(staging.extractionURL.path, &extractStat), 0)
            XCTAssertEqual(extractStat.st_mode & 0o777, 0o700)
            XCTAssertEqual(extractStat.st_dev, targetStat.st_dev)
        }

        let rootURL = try XCTUnwrap(capturedRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rootURL.path), "Staging directory must be deleted on deinit")
    }

    func testSafeZipExtractorHandlesRealMacOSDittoArchive() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceApp = tempDir.appendingPathComponent("Weather Wallpaper.app", isDirectory: true)
        try createMockAppBundle(at: sourceApp, version: "1.1.0", marker: "ditto-v1.1.0")

        let archiveURL = tempDir.appendingPathComponent("WeatherWallpaper-1.1.0.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--keepParent", "--norsrc", sourceApp.path, archiveURL.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let extracted = try SafeZipExtractor.extractAppBundle(from: archiveURL, into: extractDir)
        XCTAssertEqual(extracted.lastPathComponent, "Weather Wallpaper.app")

        let metadata = try AppBundleVerifier.verifyCandidateMetadata(
            at: extracted,
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            expectedVersion: SemanticVersion(major: 1, minor: 1, patch: 0),
            currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0)
        )
        XCTAssertEqual(metadata.shortVersion.canonicalString, "1.1.0")
    }

    // MARK: - 7. Install Location & Metadata Fail-Closed Checks

    func testInstallLocationAndCandidateMetadataFailClosed() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Sandboxed process rejected immediately
        let fakeApp = tempDir.appendingPathComponent("Weather Wallpaper.app", isDirectory: true)
        try createMockAppBundle(at: fakeApp, version: "1.0.0", marker: "v1")
        XCTAssertThrowsError(try AppBundleVerifier.verifyInstallLocationWritable(bundleURL: fakeApp, isSandboxed: true)) { error in
            XCTAssertEqual(error as? UpdateError, .sandboxedApp)
        }

        // App Translocation path rejected
        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/abc/T/AppTranslocation/1234/d/Weather Wallpaper.app")
        XCTAssertTrue(AppBundleVerifier.isTranslocated(bundleURL: translocated))
        XCTAssertThrowsError(try AppBundleVerifier.verifyInstallLocationWritable(bundleURL: translocated, isSandboxed: false)) { error in
            XCTAssertEqual(error as? UpdateError, .translocatedApp)
        }

        // Non-.app path rejected
        XCTAssertThrowsError(try AppBundleVerifier.verifyInstallLocationWritable(
            bundleURL: tempDir.appendingPathComponent("WeatherWallpaper"),
            isSandboxed: false
        ))

        // Read-only parent directory rejected (fails closed without modifying anything)
        let roDir = tempDir.appendingPathComponent("readonly", isDirectory: true)
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        let roApp = roDir.appendingPathComponent("Weather Wallpaper.app", isDirectory: true)
        try createMockAppBundle(at: roApp, version: "1.0.0", marker: "ro")
        chmod(roDir.path, 0o555)
        defer { chmod(roDir.path, 0o755) }
        if geteuid() != 0 {
            XCTAssertThrowsError(try AppBundleVerifier.verifyInstallLocationWritable(bundleURL: roApp, isSandboxed: false)) { error in
                XCTAssertEqual(error as? UpdateError, .readOnlyInstallLocation)
            }
        }

        // Candidate Info.plist version mismatch rejected
        let badVersionApp = tempDir.appendingPathComponent("BadVersion.app", isDirectory: true)
        try createMockAppBundle(at: badVersionApp, version: "1.0.5", marker: "bad")
        XCTAssertThrowsError(try AppBundleVerifier.verifyCandidateMetadata(
            at: badVersionApp,
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            expectedVersion: SemanticVersion(major: 1, minor: 1, patch: 0),
            currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0)
        )) { error in
            if case .bundleMetadataMismatch = error as? UpdateError { } else { XCTFail("Unexpected error: \(error)") }
        }

        // Candidate bundle ID mismatch rejected
        let badIDApp = tempDir.appendingPathComponent("BadID.app", isDirectory: true)
        try createMockAppBundle(at: badIDApp, version: "1.1.0", bundleID: "com.attacker.spoof", marker: "bad")
        XCTAssertThrowsError(try AppBundleVerifier.verifyCandidateMetadata(
            at: badIDApp,
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            expectedVersion: SemanticVersion(major: 1, minor: 1, patch: 0),
            currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0)
        ))

        // Incompatible macOS minimum version rejected
        let futureOSApp = tempDir.appendingPathComponent("FutureOS.app", isDirectory: true)
        try createMockAppBundle(at: futureOSApp, version: "1.1.0", minimumOS: "99.0", marker: "future")
        XCTAssertThrowsError(try AppBundleVerifier.verifyCandidateMetadata(
            at: futureOSApp,
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            expectedVersion: SemanticVersion(major: 1, minor: 1, patch: 0),
            currentVersion: SemanticVersion(major: 1, minor: 0, patch: 0)
        )) { error in
            XCTAssertEqual(error as? UpdateError, .incompatibleSystemVersion("99.0"))
        }
    }

    // MARK: - 8. End-to-End UpdateManager Install, Atomic Swap & Fail-Closed Recovery

    @MainActor
    func testEndToEndUpdateManagerVerifiedInstallAtomicSwapAndCleanTempCleanup() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Installed v1.0.0 app bundle
        let installedApp = tempDir.appendingPathComponent("Weather Wallpaper.app", isDirectory: true)
        try createMockAppBundle(at: installedApp, version: "1.0.0", marker: "installed-v1.0.0")

        // Build v1.1.0 archive + SHA-256 + Ed25519 signature
        let zipData = try makeAppZipData(version: "1.1.0", marker: "updated-v1.1.0")
        let sha256Hex = UpdateCrypto.hexString(for: Data(SHA256.hash(data: zipData)))
        let signingKey = Curve25519.Signing.PrivateKey()
        let publicKeyB64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
        let signatureBytes = try signingKey.signature(for: zipData)

        let downloadBase = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0"
        let releaseJSON = Data("""
        {
          "tag_name": "v1.1.0",
          "name": "Weather Wallpaper 1.1.0",
          "body": "## Highlights\\n- Crisp clouds",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-05T10:00:00Z",
          "assets": [
            {
              "name": "WeatherWallpaper-1.1.0.zip",
              "size": \(zipData.count),
              "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip",
              "digest": "sha256:\(sha256Hex)"
            },
            {
              "name": "WeatherWallpaper-1.1.0.zip.sig",
              "size": \(signatureBytes.count),
              "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip.sig"
            }
          ]
        }
        """.utf8)

        let transport = StubUpdateTransport(responses: [
            UpdatePolicy.latestReleaseEndpoint.absoluteString: releaseJSON,
            "\(downloadBase)/WeatherWallpaper-1.1.0.zip": zipData,
            "\(downloadBase)/WeatherWallpaper-1.1.0.zip.sig": signatureBytes
        ])

        var preparedForRelaunch = false
        var relaunchedURL: URL?
        var terminated = false

        let env = UpdateEnvironment(
            currentVersionString: { "1.0.0" },
            appBundleURL: { installedApp },
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            embeddedEd25519PublicKeyBase64: publicKeyB64,
            architecture: .arm64,
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            verifyInstallLocation: { url in
                try AppBundleVerifier.verifyInstallLocationWritable(bundleURL: url, isSandboxed: false)
            },
            inspectRunningSigningIdentity: { _ in
                AppBundleVerifier.SigningIdentity(
                    bundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
                    teamIdentifier: nil,
                    isAdHoc: true,
                    designatedRequirement: nil
                )
            },
            verifyCandidateCodeSignature: { _, _, _, verifiedByEd25519 in
                guard verifiedByEd25519 else { throw UpdateError.missingTrustAnchor }
            },
            verifyCandidateMetadata: { url, bundleID, expected, current in
                try AppBundleVerifier.verifyCandidateMetadata(
                    at: url,
                    expectedBundleIdentifier: bundleID,
                    expectedVersion: expected,
                    currentVersion: current
                )
            },
            atomicSwap: { staged, installed in
                try AppBundleInstaller.atomicallySwapAppBundle(stagedAppURL: staged, replacing: installed)
            },
            relaunch: { url in relaunchedURL = url },
            terminate: { terminated = true }
        )

        let manager = UpdateManager(client: GitHubReleaseClient(transport: transport), environment: env)
        manager.onPrepareForRelaunch = { preparedForRelaunch = true }

        // Step 1: Check for updates — must NOT download or modify installed app!
        await manager.checkForUpdatesNow(userInitiated: true)
        guard case let .updateAvailable(update, wasSkipped) = manager.phase else {
            return XCTFail("Expected .updateAvailable, got \(manager.phase)")
        }
        XCTAssertEqual(update.version.canonicalString, "1.1.0")
        XCTAssertFalse(wasSkipped)
        XCTAssertEqual(
            try String(contentsOf: installedApp.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
            "installed-v1.0.0",
            "Checking for updates must never modify the installed app"
        )

        // Step 2: Explicit user-consented Install & Relaunch
        await manager.installAndRelaunchNow()

        XCTAssertTrue(preparedForRelaunch)
        XCTAssertEqual(relaunchedURL?.standardizedFileURL, installedApp.standardizedFileURL)
        XCTAssertTrue(terminated)

        // Installed app on disk is now atomically replaced with v1.1.0!
        XCTAssertEqual(
            try String(contentsOf: installedApp.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
            "updated-v1.1.0"
        )
        // No leftover staging directories in parent folder!
        let remainingItems = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertEqual(remainingItems, ["Weather Wallpaper.app"])
    }

    @MainActor
    func testUpdateManagerFailsClosedOnMissingDigestTamperedHashMissingTrustAnchorAndLeavesAppIntact() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let installedApp = tempDir.appendingPathComponent("Weather Wallpaper.app", isDirectory: true)
        try createMockAppBundle(at: installedApp, version: "1.0.0", marker: "original-v1.0.0")

        let zipData = try makeAppZipData(version: "1.1.0", marker: "new-v1.1.0")
        let signingKey = Curve25519.Signing.PrivateKey()
        let publicKeyB64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
        let signatureBytes = try signingKey.signature(for: zipData)
        let downloadBase = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0"

        func makeEnv(embeddedKey: String?) -> UpdateEnvironment {
            UpdateEnvironment(
                currentVersionString: { "1.0.0" },
                appBundleURL: { installedApp },
                expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
                embeddedEd25519PublicKeyBase64: embeddedKey,
                architecture: .arm64,
                now: { Date() },
                verifyInstallLocation: { url in
                    try AppBundleVerifier.verifyInstallLocationWritable(bundleURL: url, isSandboxed: false)
                },
                inspectRunningSigningIdentity: { _ in
                    AppBundleVerifier.SigningIdentity(
                        bundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
                        teamIdentifier: nil,
                        isAdHoc: true,
                        designatedRequirement: nil
                    )
                },
                verifyCandidateCodeSignature: { _, _, _, verifiedByEd25519 in
                    guard verifiedByEd25519 else { throw UpdateError.missingTrustAnchor }
                },
                verifyCandidateMetadata: { url, bundleID, expected, current in
                    try AppBundleVerifier.verifyCandidateMetadata(
                        at: url,
                        expectedBundleIdentifier: bundleID,
                        expectedVersion: expected,
                        currentVersion: current
                    )
                },
                atomicSwap: { staged, installed in
                    try AppBundleInstaller.atomicallySwapAppBundle(stagedAppURL: staged, replacing: installed)
                },
                relaunch: { _ in XCTFail("Must never relaunch on failed verification") },
                terminate: { XCTFail("Must never terminate on failed verification") }
            )
        }

        // Case A: Ad-hoc build with NO embedded Ed25519 key -> fails closed with missingTrustAnchor
        let goodSHA = UpdateCrypto.hexString(for: Data(SHA256.hash(data: zipData)))
        let releaseWithDigest = Data("""
        {
          "tag_name": "v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": [{
            "name": "WeatherWallpaper-1.1.0.zip",
            "size": \(zipData.count),
            "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip",
            "digest": "sha256:\(goodSHA)"
          }]
        }
        """.utf8)
        let managerNoTrust = UpdateManager(
            client: GitHubReleaseClient(transport: StubUpdateTransport(responses: [
                UpdatePolicy.latestReleaseEndpoint.absoluteString: releaseWithDigest
            ])),
            environment: makeEnv(embeddedKey: nil)
        )
        await managerNoTrust.checkForUpdatesNow(userInitiated: true)
        await managerNoTrust.installAndRelaunchNow()
        guard case let .failed(noTrustInfo) = managerNoTrust.phase else {
            return XCTFail("Expected failure for missing trust anchor")
        }
        XCTAssertEqual(noTrustInfo.title, UpdateError.missingTrustAnchor.title)
        XCTAssertEqual(noTrustInfo.releasesURL.absoluteString, "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/v1.1.0")

        // Case B: Missing SHA-256 digest -> fails closed before download
        let releaseNoDigest = Data("""
        {
          "tag_name": "v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "WeatherWallpaper-1.1.0.zip",
              "size": \(zipData.count),
              "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip"
            },
            {
              "name": "WeatherWallpaper-1.1.0.zip.sig",
              "size": \(signatureBytes.count),
              "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip.sig"
            }
          ]
        }
        """.utf8)
        let managerNoDigest = UpdateManager(
            client: GitHubReleaseClient(transport: StubUpdateTransport(responses: [
                UpdatePolicy.latestReleaseEndpoint.absoluteString: releaseNoDigest
            ])),
            environment: makeEnv(embeddedKey: publicKeyB64)
        )
        await managerNoDigest.checkForUpdatesNow(userInitiated: true)
        await managerNoDigest.installAndRelaunchNow()
        guard case let .failed(noDigestInfo) = managerNoDigest.phase else {
            return XCTFail("Expected failure for missing digest")
        }
        XCTAssertEqual(noDigestInfo.title, UpdateError.missingDigest.title)

        // Case C: Wrong SHA-256 hash (tampered archive) -> fails closed & cleans up staging dir
        let badSHA = String(repeating: "f", count: 64)
        let releaseBadDigest = Data("""
        {
          "tag_name": "v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "WeatherWallpaper-1.1.0.zip",
              "size": \(zipData.count),
              "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip",
              "digest": "sha256:\(badSHA)"
            },
            {
              "name": "WeatherWallpaper-1.1.0.zip.sig",
              "size": \(signatureBytes.count),
              "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip.sig"
            }
          ]
        }
        """.utf8)
        let managerBadHash = UpdateManager(
            client: GitHubReleaseClient(transport: StubUpdateTransport(responses: [
                UpdatePolicy.latestReleaseEndpoint.absoluteString: releaseBadDigest,
                "\(downloadBase)/WeatherWallpaper-1.1.0.zip": zipData,
                "\(downloadBase)/WeatherWallpaper-1.1.0.zip.sig": signatureBytes
            ])),
            environment: makeEnv(embeddedKey: publicKeyB64)
        )
        await managerBadHash.checkForUpdatesNow(userInitiated: true)
        await managerBadHash.installAndRelaunchNow()
        guard case let .failed(badHashInfo) = managerBadHash.phase else {
            return XCTFail("Expected failure for tampered digest")
        }
        XCTAssertEqual(badHashInfo.title, UpdateError.digestMismatch.title)

        // Installed v1.0.0 must remain 100% intact and zero temporary staging folders left behind!
        XCTAssertEqual(
            try String(contentsOf: installedApp.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
            "original-v1.0.0"
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path), ["Weather Wallpaper.app"])
    }

    @MainActor
    func testSkipThisVersionDailyIntervalAndUIHosting() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let downloadBase = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.1.0"
        let releaseJSON = Data("""
        {
          "tag_name": "v1.1.0",
          "name": "v1.1.0",
          "body": "Bug fixes",
          "draft": false,
          "prerelease": false,
          "assets": [{
            "name": "WeatherWallpaper-1.1.0.zip",
            "size": 1024,
            "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.1.0.zip",
            "digest": "sha256:\(String(repeating: "a", count: 64))"
          }]
        }
        """.utf8)

        let transport = StubUpdateTransport(responses: [
            UpdatePolicy.latestReleaseEndpoint.absoluteString: releaseJSON
        ])
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        var env = UpdateEnvironment.live
        env.currentVersionString = { "1.0.0" }
        env.now = { fixedNow }

        var presentCount = 0
        var persistedSkip: String?
        let manager = UpdateManager(
            client: GitHubReleaseClient(transport: transport),
            environment: env,
            automaticChecksEnabled: true
        )
        manager.onPresentUpdateWindow = { presentCount += 1 }
        manager.onDidSkipVersion = { persistedSkip = $0 }

        // Background check presents update window once.
        await manager.checkForUpdatesNow(userInitiated: false)
        XCTAssertEqual(presentCount, 1)
        XCTAssertEqual(manager.lastCheckedDate, fixedNow)

        // Skipping version persists canonical version string and resets phase.
        manager.skipCurrentUpdate()
        XCTAssertEqual(persistedSkip, "1.1.0")
        XCTAssertEqual(manager.phase, .idle)

        // Subsequent background check suppresses skipped version quietly.
        await manager.checkForUpdatesNow(userInitiated: false)
        XCTAssertEqual(presentCount, 1)
        XCTAssertEqual(manager.phase, .idle)

        // Manual check still surfaces skipped version so user can choose to install it.
        await manager.checkForUpdatesNow(userInitiated: true)
        guard case let .updateAvailable(update, wasSkipped) = manager.phase else {
            return XCTFail("Expected manual check to show skipped update")
        }
        XCTAssertEqual(update.version.canonicalString, "1.1.0")
        XCTAssertTrue(wasSkipped)

        // Preferences round-trip remains backward compatible with older files.
        var prefs = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(Preferences()))
        XCTAssertTrue(prefs.resolvedAutomaticUpdateChecks)
        XCTAssertFalse(prefs.resolvedIncludePrereleaseUpdates)
        XCTAssertNil(prefs.skippedUpdateVersion)
        prefs.automaticUpdateChecks = false
        prefs.includePrereleaseUpdates = true
        prefs.skippedUpdateVersion = "1.1.0"
        prefs.lastUpdateCheckDate = fixedNow
        let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertFalse(restored.resolvedAutomaticUpdateChecks)
        XCTAssertTrue(restored.resolvedIncludePrereleaseUpdates)
        XCTAssertEqual(restored.skippedUpdateVersion, "1.1.0")
        XCTAssertEqual(restored.lastUpdateCheckDate, fixedNow)

        // SoftwareUpdateView hosts cleanly in NSHostingView without starting network work.
        let model = AppModel()
        let host = NSHostingView(rootView: SoftwareUpdateView(model: model, updater: manager))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThanOrEqual(host.fittingSize.width, 480)
        XCTAssertFalse(model.isFetching)
    }

    @MainActor
    func testChecksumFileFallbackAndDailyScheduleInterval() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let installedApp = tempDir.appendingPathComponent("Weather Wallpaper.app", isDirectory: true)
        try createMockAppBundle(at: installedApp, version: "1.0.0", marker: "v1.0.0")

        let zipData = try makeAppZipData(version: "1.2.0", marker: "v1.2.0-checksum-fallback")
        let shaHex = UpdateCrypto.hexString(for: Data(SHA256.hash(data: zipData)))
        let checksumsData = Data("\(shaHex)  WeatherWallpaper-1.2.0.zip\n".utf8)
        let signingKey = Curve25519.Signing.PrivateKey()
        let publicKeyB64 = signingKey.publicKey.rawRepresentation.base64EncodedString()
        let sigBytes = try signingKey.signature(for: zipData)

        let downloadBase = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/v1.2.0"
        // Release omits asset.digest and supplies SHA256SUMS.txt instead.
        let releaseJSON = Data("""
        {
          "tag_name": "v1.2.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "WeatherWallpaper-1.2.0.zip",
              "size": \(zipData.count),
              "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.2.0.zip"
            },
            {
              "name": "SHA256SUMS.txt",
              "size": \(checksumsData.count),
              "browser_download_url": "\(downloadBase)/SHA256SUMS.txt"
            },
            {
              "name": "WeatherWallpaper-1.2.0.zip.sig",
              "size": \(sigBytes.count),
              "browser_download_url": "\(downloadBase)/WeatherWallpaper-1.2.0.zip.sig"
            }
          ]
        }
        """.utf8)

        let transport = StubUpdateTransport(responses: [
            UpdatePolicy.latestReleaseEndpoint.absoluteString: releaseJSON,
            "\(downloadBase)/WeatherWallpaper-1.2.0.zip": zipData,
            "\(downloadBase)/SHA256SUMS.txt": checksumsData,
            "\(downloadBase)/WeatherWallpaper-1.2.0.zip.sig": sigBytes
        ])

        final class TestClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ initial: Date) { value = initial }
            func get() -> Date { lock.lock(); defer { lock.unlock() }; return value }
            func advance(by interval: TimeInterval) { lock.lock(); value = value.addingTimeInterval(interval); lock.unlock() }
        }
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        var relaunched = false
        let env = UpdateEnvironment(
            currentVersionString: { "1.0.0" },
            appBundleURL: { installedApp },
            expectedBundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
            embeddedEd25519PublicKeyBase64: publicKeyB64,
            architecture: .arm64,
            now: { clock.get() },
            verifyInstallLocation: { try AppBundleVerifier.verifyInstallLocationWritable(bundleURL: $0, isSandboxed: false) },
            inspectRunningSigningIdentity: { _ in
                AppBundleVerifier.SigningIdentity(
                    bundleIdentifier: UpdatePolicy.expectedBundleIdentifier,
                    teamIdentifier: nil,
                    isAdHoc: true,
                    designatedRequirement: nil
                )
            },
            verifyCandidateCodeSignature: { _, _, _, verifiedByEd25519 in
                guard verifiedByEd25519 else { throw UpdateError.missingTrustAnchor }
            },
            verifyCandidateMetadata: { try AppBundleVerifier.verifyCandidateMetadata(at: $0, expectedBundleIdentifier: $1, expectedVersion: $2, currentVersion: $3) },
            atomicSwap: { try AppBundleInstaller.atomicallySwapAppBundle(stagedAppURL: $0, replacing: $1) },
            relaunch: { _ in relaunched = true },
            terminate: {}
        )

        // Daily interval check: recent check (<24h) does NOT trigger network call.
        let manager = UpdateManager(
            client: GitHubReleaseClient(transport: transport),
            environment: env,
            automaticChecksEnabled: true,
            lastCheckedDate: clock.get().addingTimeInterval(-3600)
        )
        manager.performScheduledCheckIfDue()
        XCTAssertEqual(manager.phase, .idle)

        // Advance >24h and verify full check + SHA256SUMS.txt fallback install succeeds.
        clock.advance(by: UpdatePolicy.dailyCheckInterval + 60)
        await manager.checkForUpdatesNow(userInitiated: false)
        await manager.installAndRelaunchNow()
        XCTAssertTrue(relaunched)
        XCTAssertEqual(
            try String(contentsOf: installedApp.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
            "v1.2.0-checksum-fallback"
        )
    }

    func testEmbeddedEd25519ReleasePublicKeyIsValid32ByteCurve25519Key() throws {
        let raw = try XCTUnwrap(UpdatePolicy.embeddedEd25519PublicKeyBase64)
        let bytes = try XCTUnwrap(Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(bytes.count, 32)
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: bytes)
    }

    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeatherWallpaperUpdaterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeInfoPlistData(
        version: String,
        bundleID: String = UpdatePolicy.expectedBundleIdentifier,
        executable: String = "Weather Wallpaper",
        minimumOS: String = "14.0"
    ) -> Data {
        let dict: [String: Any] = [
            "CFBundlePackageType": "APPL",
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "2",
            "CFBundleExecutable": executable,
            "LSMinimumSystemVersion": minimumOS
        ]
        return try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    private func createMockAppBundle(
        at appURL: URL,
        version: String,
        bundleID: String = UpdatePolicy.expectedBundleIdentifier,
        minimumOS: String = "14.0",
        marker: String
    ) throws {
        let fm = FileManager.default
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try makeInfoPlistData(version: version, bundleID: bundleID, minimumOS: minimumOS)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let execURL = macOS.appendingPathComponent("Weather Wallpaper")
        try Data("#!/bin/sh\necho \(version)\n".utf8).write(to: execURL)
        chmod(execURL.path, 0o755)
        try Data(marker.utf8).write(to: resources.appendingPathComponent("marker.txt"))
    }

    private func makeAppZipData(version: String, marker: String) throws -> Data {
        let plist = makeInfoPlistData(version: version)
        return try TestZipBuilder.build(entries: [
            .directory("Weather Wallpaper.app/"),
            .directory("Weather Wallpaper.app/Contents/"),
            .directory("Weather Wallpaper.app/Contents/MacOS/"),
            .directory("Weather Wallpaper.app/Contents/Resources/"),
            .file("Weather Wallpaper.app/Contents/Info.plist", data: plist, deflate: true, mode: 0o644),
            .file("Weather Wallpaper.app/Contents/MacOS/Weather Wallpaper", data: Data("#!/bin/sh\necho \(version)\n".utf8), deflate: true, mode: 0o755),
            .file("Weather Wallpaper.app/Contents/Resources/marker.txt", data: Data(marker.utf8), deflate: false, mode: 0o644)
        ])
    }
}

// MARK: - Test Doubles & Craftable ZIP Builder

private final class StubUpdateTransport: UpdateNetworkTransport, @unchecked Sendable {
    let responses: [String: Data]

    init(responses: [String: Data]) {
        self.responses = responses
    }

    func fetchData(
        from url: URL,
        endpointKind: UpdateURLValidator.EndpointKind,
        acceptHeader: String,
        maxBytes: Int64,
        timeout: TimeInterval
    ) async throws -> Data {
        _ = try UpdateURLValidator.validate(url, for: endpointKind)
        guard let data = responses[url.absoluteString] else {
            throw UpdateError.httpStatus(404)
        }
        guard Int64(data.count) <= maxBytes else {
            throw UpdateError.responseTooLarge
        }
        return data
    }

    func downloadFile(
        from url: URL,
        to destinationURL: URL,
        maxBytes: Int64,
        timeout: TimeInterval,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> DownloadedArchiveResult {
        _ = try UpdateURLValidator.validate(url, for: .initialAssetDownload)
        guard let data = responses[url.absoluteString] else {
            throw UpdateError.httpStatus(404)
        }
        guard Int64(data.count) <= maxBytes else {
            throw UpdateError.responseTooLarge
        }
        let fd = open(destinationURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw UpdateError.stagingFailure("failed creating test download file") }
        defer { close(fd) }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = write(fd, base, raw.count)
        }
        onProgress(Int64(data.count), Int64(data.count))
        return DownloadedArchiveResult(
            fileURL: destinationURL,
            byteCount: Int64(data.count),
            sha256: Data(SHA256.hash(data: data))
        )
    }
}

private final class MockUpdateURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var _handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); defer { lock.unlock() }; _handler = newValue }
    }

    static func reset() {
        handler = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            if (300..<400).contains(response.statusCode),
               let loc = response.value(forHTTPHeaderField: "Location"),
               let redirectURL = URL(string: loc) {
                let redirectRequest = URLRequest(url: redirectURL)
                client?.urlProtocol(self, wasRedirectedTo: redirectRequest, redirectResponse: response)
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// Deterministic PKZIP writer for constructing both valid and adversarial ZIP test fixtures.
private enum TestZipBuilder {
    struct Entry {
        let name: String
        let payload: Data
        let deflate: Bool
        let unixMode: UInt32
        let flags: UInt16

        static func directory(_ name: String) -> Entry {
            Entry(name: name, payload: Data(), deflate: false, unixMode: 0o040755, flags: 0)
        }

        static func file(_ name: String, data: Data, deflate: Bool, mode: UInt32, flags: UInt16 = 0) -> Entry {
            Entry(name: name, payload: data, deflate: deflate, unixMode: 0o100000 | mode, flags: flags)
        }

        static func symlink(_ name: String, target: String) -> Entry {
            Entry(name: name, payload: Data(target.utf8), deflate: false, unixMode: 0o120777, flags: 0)
        }

        static func special(_ name: String, mode: UInt32) -> Entry {
            Entry(name: name, payload: Data(), deflate: false, unixMode: mode, flags: 0)
        }
    }

    static func build(entries: [Entry]) throws -> Data {
        var output = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let crc = crc32(entry.payload)
            let method: UInt16 = entry.deflate ? 8 : 0
            let compressed: Data
            if entry.deflate {
                compressed = try deflateRaw(entry.payload)
            } else {
                compressed = entry.payload
            }

            let localOffset = UInt32(output.count)

            // Local File Header
            appendUInt32LE(&output, 0x0403_4b50)
            appendUInt16LE(&output, 20)
            appendUInt16LE(&output, entry.flags)
            appendUInt16LE(&output, method)
            appendUInt16LE(&output, 0)
            appendUInt16LE(&output, 0)
            appendUInt32LE(&output, crc)
            appendUInt32LE(&output, UInt32(compressed.count))
            appendUInt32LE(&output, UInt32(entry.payload.count))
            appendUInt16LE(&output, UInt16(nameBytes.count))
            appendUInt16LE(&output, 0)
            output.append(nameBytes)
            output.append(compressed)

            // Central Directory File Header
            appendUInt32LE(&centralDirectory, 0x0201_4b50)
            appendUInt16LE(&centralDirectory, (3 << 8) | 20) // Unix creator OS
            appendUInt16LE(&centralDirectory, 20)
            appendUInt16LE(&centralDirectory, entry.flags)
            appendUInt16LE(&centralDirectory, method)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt32LE(&centralDirectory, crc)
            appendUInt32LE(&centralDirectory, UInt32(compressed.count))
            appendUInt32LE(&centralDirectory, UInt32(entry.payload.count))
            appendUInt16LE(&centralDirectory, UInt16(nameBytes.count))
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt32LE(&centralDirectory, entry.unixMode << 16)
            appendUInt32LE(&centralDirectory, localOffset)
            centralDirectory.append(nameBytes)
        }

        let cdOffset = UInt32(output.count)
        let cdSize = UInt32(centralDirectory.count)
        output.append(centralDirectory)

        // End of Central Directory Record
        appendUInt32LE(&output, 0x0605_4b50)
        appendUInt16LE(&output, 0)
        appendUInt16LE(&output, 0)
        appendUInt16LE(&output, UInt16(entries.count))
        appendUInt16LE(&output, UInt16(entries.count))
        appendUInt32LE(&output, cdSize)
        appendUInt32LE(&output, cdOffset)
        appendUInt16LE(&output, 0)

        return output
    }

    private static func deflateRaw(_ input: Data) throws -> Data {
        if input.isEmpty {
            return Data([0x03, 0x00])
        }
        let capacity = max(64, input.count + 64)
        var dst = [UInt8](repeating: 0, count: capacity)
        let written = input.withUnsafeBytes { srcRaw -> Int in
            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dst.withUnsafeMutableBytes { dstRaw in
                guard let dstBase = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dstBase, capacity, srcBase, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw UpdateError.invalidArchive("test deflate failed") }
        return Data(dst[0..<written])
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data {
            c ^= UInt32(b)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
        }
        return c ^ 0xFFFF_FFFF
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
