import CryptoKit
import Darwin
import Foundation

// MARK: - GitHub Releases DTOs

struct GitHubReleaseDTO: Decodable, Sendable {
    let tagName: String
    let name: String?
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let publishedAt: String?
    let assets: [GitHubReleaseAssetDTO]

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

struct GitHubReleaseAssetDTO: Decodable, Sendable {
    let name: String
    let size: Int64
    let browserDownloadURL: String
    let digest: String?

    private enum CodingKeys: String, CodingKey {
        case name
        case size
        case browserDownloadURL = "browser_download_url"
        case digest
    }
}

// MARK: - Release & Asset Selection

enum GitHubReleaseSelector {
    enum Architecture: String, Sendable {
        case arm64
        case x86_64

        static var current: Architecture {
            #if arch(arm64)
            return .arm64
            #else
            return .x86_64
            #endif
        }
    }

    /// Selects the highest strictly newer, eligible release from a decoded GitHub Releases list.
    /// Always ignores draft entries, ignores prereleases unless explicitly enabled (checking BOTH
    /// GitHub's `prerelease` flag and SemVer prerelease identifiers), and never allows downgrades.
    static func selectUpdate(
        from releases: [GitHubReleaseDTO],
        currentVersion: SemanticVersion,
        includePrereleases: Bool,
        architecture: Architecture = .current
    ) throws -> AvailableUpdate? {
        var candidates: [(SemanticVersion, GitHubReleaseDTO)] = []

        for release in releases {
            // Never offer drafts under any circumstance.
            guard !release.draft else { continue }
            guard let version = SemanticVersion(parsing: release.tagName, allowLeadingV: true) else {
                continue
            }
            let isPrerelease = release.prerelease || version.isPrerelease
            if isPrerelease && !includePrereleases {
                continue
            }
            // Strictly newer only — no equal versions, no downgrades.
            guard version > currentVersion else { continue }
            candidates.append((version, release))
        }

        guard let best = candidates.max(by: { $0.0 < $1.0 }) else {
            return nil
        }

        return try buildAvailableUpdate(
            from: best.1,
            version: best.0,
            architecture: architecture
        )
    }

    static func buildAvailableUpdate(
        from release: GitHubReleaseDTO,
        version: SemanticVersion,
        architecture: Architecture = .current
    ) throws -> AvailableUpdate {
        let archiveAsset = try selectArchiveAsset(from: release.assets, architecture: architecture)
        let checksumAsset = try selectChecksumAsset(from: release.assets, forArchiveNamed: archiveAsset.name)
        let signatureAsset = try selectSignatureAsset(from: release.assets, forArchiveNamed: archiveAsset.name)

        let title = {
            let trimmed = (release.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Weather Wallpaper \(version.canonicalString)" : ReleaseNotesSanitizer.sanitizeRawText(trimmed)
        }()

        let publishedDate = release.publishedAt.flatMap(parseISO8601Date)

        return AvailableUpdate(
            version: version,
            tagName: release.tagName,
            title: title,
            releaseNotes: ReleaseNotesSanitizer.sanitizeRawText(release.body ?? ""),
            publishedAt: publishedDate,
            isPrerelease: release.prerelease || version.isPrerelease,
            releasesPageURL: UpdateURLValidator.safeReleasesWebURL(forValidatedTag: release.tagName),
            archiveAsset: archiveAsset,
            checksumAsset: checksumAsset,
            signatureAsset: signatureAsset
        )
    }

    private static func selectArchiveAsset(
        from assets: [GitHubReleaseAssetDTO],
        architecture: Architecture
    ) throws -> UpdateAssetDescriptor {
        let zipAssets = assets.filter { asset in
            let lower = asset.name.lowercased()
            guard lower.hasSuffix(".zip") else { return false }
            // Never pick debug symbols or source archives.
            if lower.contains("dsym") || lower.contains("symbols") { return false }
            return true
        }

        var scored: [(score: Int, asset: GitHubReleaseAssetDTO)] = []
        for asset in zipAssets {
            guard isSafeAssetFilename(asset.name) else { continue }
            let lower = asset.name.lowercased()
            let mentionsArm = lower.contains("arm64") || lower.contains("apple-silicon") || lower.contains("applesilicon")
            let mentionsIntel = lower.contains("x86_64") || lower.contains("x64") || lower.contains("intel")
            let mentionsUniversal = lower.contains("universal") || (!mentionsArm && !mentionsIntel)

            // Reject explicitly mismatched architecture archives.
            switch architecture {
            case .arm64:
                if mentionsIntel && !mentionsArm && !mentionsUniversal { continue }
            case .x86_64:
                if mentionsArm && !mentionsIntel && !mentionsUniversal { continue }
            }

            var score = 0
            let condensed = lower.replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: ".", with: "")
            if condensed.contains("weatherwallpaper") { score += 10 }
            if (architecture == .arm64 && mentionsArm) || (architecture == .x86_64 && mentionsIntel) {
                score += 4
            } else if mentionsUniversal {
                score += 3
            }
            scored.append((score, asset))
        }

        guard let topScore = scored.map(\.score).max() else {
            throw UpdateError.noCompatibleAsset
        }
        let topMatches = scored.filter { $0.score == topScore }.map(\.asset)
        guard topMatches.count == 1, let chosen = topMatches.first else {
            throw UpdateError.ambiguousAsset
        }

        guard chosen.size > 0, chosen.size <= UpdatePolicy.maxArchiveBytes else {
            throw UpdateError.responseTooLarge
        }

        guard let rawURL = URL(string: chosen.browserDownloadURL) else {
            throw UpdateError.disallowedURL("invalid asset URL")
        }
        let validatedURL = try UpdateURLValidator.validate(rawURL, for: .initialAssetDownload)

        return UpdateAssetDescriptor(
            name: chosen.name,
            size: chosen.size,
            downloadURL: validatedURL,
            apiDigest: chosen.digest
        )
    }

    private static func selectChecksumAsset(
        from assets: [GitHubReleaseAssetDTO],
        forArchiveNamed archiveName: String
    ) throws -> UpdateAssetDescriptor? {
        let exactNames = [
            "\(archiveName).sha256".lowercased(),
            "\(archiveName).sha256sum".lowercased()
        ]
        let manifestNames: Set<String> = [
            "sha256sums",
            "sha256sums.txt",
            "checksums.txt",
            "checksums.sha256"
        ]

        let candidate = assets.first { exactNames.contains($0.name.lowercased()) }
            ?? assets.first { manifestNames.contains($0.name.lowercased()) }

        guard let asset = candidate else { return nil }
        guard isSafeAssetFilename(asset.name),
              asset.size > 0,
              asset.size <= Int64(UpdatePolicy.maxMetadataAssetBytes) else {
            return nil
        }
        guard let rawURL = URL(string: asset.browserDownloadURL) else {
            throw UpdateError.disallowedURL("invalid checksum asset URL")
        }
        let validatedURL = try UpdateURLValidator.validate(rawURL, for: .initialAssetDownload)
        return UpdateAssetDescriptor(
            name: asset.name,
            size: asset.size,
            downloadURL: validatedURL,
            apiDigest: asset.digest
        )
    }

    private static func selectSignatureAsset(
        from assets: [GitHubReleaseAssetDTO],
        forArchiveNamed archiveName: String
    ) throws -> UpdateAssetDescriptor? {
        let accepted = [
            "\(archiveName).sig".lowercased(),
            "\(archiveName).ed25519".lowercased()
        ]
        guard let asset = assets.first(where: { accepted.contains($0.name.lowercased()) }) else {
            return nil
        }
        guard isSafeAssetFilename(asset.name),
              asset.size > 0,
              asset.size <= Int64(UpdatePolicy.maxMetadataAssetBytes) else {
            throw UpdateError.invalidSignature
        }
        guard let rawURL = URL(string: asset.browserDownloadURL) else {
            throw UpdateError.disallowedURL("invalid signature asset URL")
        }
        let validatedURL = try UpdateURLValidator.validate(rawURL, for: .initialAssetDownload)
        return UpdateAssetDescriptor(
            name: asset.name,
            size: asset.size,
            downloadURL: validatedURL,
            apiDigest: asset.digest
        )
    }

    private static func isSafeAssetFilename(_ name: String) -> Bool {
        !name.isEmpty &&
            name.count <= 255 &&
            !name.contains("/") &&
            !name.contains("\\") &&
            !name.contains("\0") &&
            name != "." &&
            name != ".."
    }

    private static func parseISO8601Date(_ string: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) {
            return date
        }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(string)
    }
}

// MARK: - Hardened Network Transport

struct DownloadedArchiveResult: Sendable {
    let fileURL: URL
    let byteCount: Int64
    let sha256: Data
}

enum APIFetchResult: Sendable {
    case modified(Data, etag: String?)
    case notModified
}

protocol UpdateNetworkTransport: Sendable {
    func fetchAPIResponse(
        from url: URL,
        ifNoneMatch: String?,
        maxBytes: Int64,
        timeout: TimeInterval
    ) async throws -> APIFetchResult

    func probeRedirectLocation(
        from url: URL,
        endpointKind: UpdateURLValidator.EndpointKind,
        timeout: TimeInterval
    ) async throws -> String?

    func fetchData(
        from url: URL,
        endpointKind: UpdateURLValidator.EndpointKind,
        acceptHeader: String,
        maxBytes: Int64,
        timeout: TimeInterval
    ) async throws -> Data

    func downloadFile(
        from url: URL,
        to destinationURL: URL,
        maxBytes: Int64,
        timeout: TimeInterval,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> DownloadedArchiveResult
}

extension UpdateNetworkTransport {
    func fetchAPIResponse(
        from url: URL,
        ifNoneMatch: String?,
        maxBytes: Int64,
        timeout: TimeInterval
    ) async throws -> APIFetchResult {
        let data = try await fetchData(
            from: url,
            endpointKind: .api,
            acceptHeader: "application/vnd.github+json",
            maxBytes: maxBytes,
            timeout: timeout
        )
        return .modified(data, etag: nil)
    }

    func probeRedirectLocation(
        from url: URL,
        endpointKind: UpdateURLValidator.EndpointKind,
        timeout: TimeInterval
    ) async throws -> String? {
        nil
    }
}

/// Ephemeral `URLSession` transport that enforces:
/// - Full TLS certificate and hostname validation (TLS 1.2+, default system trust evaluation, never bypassed)
/// - Zero persistent HTTP cache or cookie storage
/// - Strict allowlist validation of the initial URL, EVERY HTTP redirect target, and final response URL
/// - Hard redirect count limit and hard response/file byte-count caps
/// - Direct streaming of archive downloads into an `O_CREAT | O_EXCL | O_NOFOLLOW` `0600` file
final class SecureUpdateNetworkTransport: UpdateNetworkTransport, @unchecked Sendable {
    private let configurationFactory: @Sendable () -> URLSessionConfiguration
    private let userAgent: String

    init(
        userAgent: String = "WeatherWallpaper-Updater/1.0",
        configurationFactory: @escaping @Sendable () -> URLSessionConfiguration = { SecureUpdateNetworkTransport.defaultHardenedConfiguration() }
    ) {
        self.userAgent = userAgent
        self.configurationFactory = configurationFactory
    }

    static func defaultHardenedConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.waitsForConnectivity = false
        return config
    }

    func fetchAPIResponse(
        from url: URL,
        ifNoneMatch: String?,
        maxBytes: Int64,
        timeout: TimeInterval
    ) async throws -> APIFetchResult {
        let validatedURL = try UpdateURLValidator.validate(url, for: .api)

        var request = URLRequest(url: validatedURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }

        let delegate = TransferDelegate(
            redirectKind: .api,
            maxBytes: maxBytes,
            acceptHeader: "application/vnd.github+json",
            userAgent: userAgent,
            destination: .memory,
            allowNotModified: ifNoneMatch != nil,
            onProgress: nil
        )
        let config = configurationFactory()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)

        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task) { result in
                    switch result {
                    case let .success(.memory(data, etag)):
                        continuation.resume(returning: .modified(data, etag: etag))
                    case .success(.notModified):
                        continuation.resume(returning: .notModified)
                    case .success(.file), .success(.redirectLocation):
                        continuation.resume(throwing: UpdateError.networkFailure("unexpected API result"))
                    case let .failure(error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
    }

    func probeRedirectLocation(
        from url: URL,
        endpointKind: UpdateURLValidator.EndpointKind,
        timeout: TimeInterval
    ) async throws -> String? {
        let validatedURL = try UpdateURLValidator.validate(url, for: endpointKind)

        var request = URLRequest(url: validatedURL)
        request.httpMethod = "HEAD"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let delegate = TransferDelegate(
            redirectKind: endpointKind,
            maxBytes: 0,
            acceptHeader: "*/*",
            userAgent: userAgent,
            destination: .redirectProbe,
            allowNotModified: false,
            onProgress: nil
        )
        let config = configurationFactory()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)

        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task) { result in
                    switch result {
                    case let .success(.redirectLocation(location)):
                        continuation.resume(returning: location)
                    case .success:
                        continuation.resume(returning: nil)
                    case let .failure(error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
    }

    func fetchData(
        from url: URL,
        endpointKind: UpdateURLValidator.EndpointKind,
        acceptHeader: String,
        maxBytes: Int64,
        timeout: TimeInterval
    ) async throws -> Data {
        let validatedURL = try UpdateURLValidator.validate(url, for: endpointKind)
        let redirectKind: UpdateURLValidator.EndpointKind = endpointKind == .api ? .api : .redirectedAssetDownload

        var request = URLRequest(url: validatedURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(acceptHeader, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if endpointKind == .api {
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }

        let delegate = TransferDelegate(
            redirectKind: redirectKind,
            maxBytes: maxBytes,
            acceptHeader: acceptHeader,
            userAgent: userAgent,
            destination: .memory,
            allowNotModified: false,
            onProgress: nil
        )
        let config = configurationFactory()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)

        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task) { result in
                    switch result {
                    case let .success(.memory(data, _)):
                        continuation.resume(returning: data)
                    case .success(.file), .success(.notModified), .success(.redirectLocation):
                        continuation.resume(throwing: UpdateError.networkFailure("unexpected download result"))
                    case let .failure(error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
    }

    func downloadFile(
        from url: URL,
        to destinationURL: URL,
        maxBytes: Int64,
        timeout: TimeInterval,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> DownloadedArchiveResult {
        let validatedURL = try UpdateURLValidator.validate(url, for: .initialAssetDownload)

        // Atomically create the owner-only (0600) target file refusing symlinks before starting network I/O.
        let fd = open(destinationURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw UpdateError.stagingFailure("unable to create secure download file (errno \(errno))")
        }

        var request = URLRequest(url: validatedURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let delegate = TransferDelegate(
            redirectKind: .redirectedAssetDownload,
            maxBytes: maxBytes,
            acceptHeader: "application/octet-stream",
            userAgent: userAgent,
            destination: .file(url: destinationURL, fd: fd),
            allowNotModified: false,
            onProgress: onProgress
        )
        let config = configurationFactory()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)

        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task) { result in
                    switch result {
                    case let .success(.file(downloaded)):
                        continuation.resume(returning: downloaded)
                    case .success(.memory), .success(.notModified), .success(.redirectLocation):
                        continuation.resume(throwing: UpdateError.networkFailure("unexpected memory result"))
                    case let .failure(error):
                        try? FileManager.default.removeItem(at: destinationURL)
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
    }
}

private enum TransferDestination {
    case memory
    case redirectProbe
    case file(url: URL, fd: Int32)
}

private enum TransferOutput: Sendable {
    case memory(Data, etag: String?)
    case notModified
    case redirectLocation(String?)
    case file(DownloadedArchiveResult)
}

private final class TransferDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let redirectKind: UpdateURLValidator.EndpointKind
    private let maxBytes: Int64
    private let acceptHeader: String
    private let userAgent: String
    private let allowNotModified: Bool
    private let onProgress: (@Sendable (Int64, Int64?) -> Void)?

    private var destination: TransferDestination
    private var fileClosed = false
    private var buffer = Data()
    private var hasher = SHA256()
    private var receivedBytes: Int64 = 0
    private var expectedBytes: Int64?
    private var lastProgressUptime: TimeInterval = 0
    private var responseETag: String?
    private var receivedNotModified = false
    private var probedRedirectLocation: String?
    private var redirectCount = 0
    private var failure: Error?
    private var completion: ((Result<TransferOutput, Error>) -> Void)?
    private var isCompleted = false

    init(
        redirectKind: UpdateURLValidator.EndpointKind,
        maxBytes: Int64,
        acceptHeader: String,
        userAgent: String,
        destination: TransferDestination,
        allowNotModified: Bool,
        onProgress: (@Sendable (Int64, Int64?) -> Void)?
    ) {
        self.redirectKind = redirectKind
        self.maxBytes = maxBytes
        self.acceptHeader = acceptHeader
        self.userAgent = userAgent
        self.destination = destination
        self.allowNotModified = allowNotModified
        self.onProgress = onProgress
        super.init()
    }

    deinit {
        closeFileIfNeeded()
    }

    func start(task: URLSessionDataTask, completion: @escaping (Result<TransferOutput, Error>) -> Void) {
        lock.lock()
        self.completion = completion
        lock.unlock()
        task.resume()
    }

    func cancel(task: URLSessionDataTask) {
        lock.lock()
        if failure == nil {
            failure = CancellationError()
        }
        lock.unlock()
        task.cancel()
    }

    // Explicitly defer TLS authentication challenges to OS default strict certificate & hostname validation.
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        let isRedirectProbe: Bool
        if case .redirectProbe = destination {
            isRedirectProbe = true
            probedRedirectLocation = response.value(forHTTPHeaderField: "Location")
                ?? request.url?.absoluteString
        } else {
            isRedirectProbe = false
            redirectCount += 1
        }
        let count = redirectCount
        lock.unlock()

        if isRedirectProbe {
            // Do not follow the redirect — we already captured the Location header.
            completionHandler(nil)
            task.cancel()
            return
        }

        guard count <= UpdatePolicy.maxRedirects else {
            recordFailure(UpdateError.tooManyRedirects)
            task.cancel()
            completionHandler(nil)
            return
        }

        guard let targetURL = request.url else {
            recordFailure(UpdateError.disallowedURL("missing redirect URL"))
            task.cancel()
            completionHandler(nil)
            return
        }

        do {
            let validated = try UpdateURLValidator.validate(targetURL, for: redirectKind)
            var sanitized = URLRequest(url: validated)
            sanitized.httpMethod = "GET"
            sanitized.timeoutInterval = request.timeoutInterval
            sanitized.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            sanitized.setValue(acceptHeader, forHTTPHeaderField: "Accept")
            sanitized.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if redirectKind == .api {
                sanitized.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            }
            completionHandler(sanitized)
        } catch {
            recordFailure(error)
            task.cancel()
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            recordFailure(UpdateError.networkFailure("non-HTTP response"))
            completionHandler(.cancel)
            return
        }

        guard let finalURL = http.url else {
            recordFailure(UpdateError.disallowedURL("missing response URL"))
            completionHandler(.cancel)
            return
        }
        do {
            _ = try UpdateURLValidator.validate(finalURL, for: redirectKind)
        } catch {
            recordFailure(error)
            completionHandler(.cancel)
            return
        }

        if case .redirectProbe = destination {
            lock.lock()
            if probedRedirectLocation == nil {
                probedRedirectLocation = http.value(forHTTPHeaderField: "Location")
            }
            lock.unlock()
            completionHandler(.allow)
            return
        }

        if allowNotModified && http.statusCode == 304 {
            lock.lock()
            receivedNotModified = true
            lock.unlock()
            completionHandler(.allow)
            return
        }

        if http.statusCode == 429 ||
            (http.statusCode == 403 && http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0") {
            let resetAt = parseRateLimitResetDate(from: http)
            recordFailure(UpdateError.rateLimited(resetAt: resetAt, newerVersionTag: nil))
            completionHandler(.cancel)
            return
        }

        guard (200..<300).contains(http.statusCode) else {
            recordFailure(UpdateError.httpStatus(http.statusCode))
            completionHandler(.cancel)
            return
        }

        let contentLength = http.expectedContentLength
        if contentLength > maxBytes {
            recordFailure(UpdateError.responseTooLarge)
            completionHandler(.cancel)
            return
        }

        lock.lock()
        expectedBytes = contentLength > 0 ? contentLength : nil
        responseETag = http.value(forHTTPHeaderField: "ETag")
        lock.unlock()

        completionHandler(.allow)
    }

    private func parseRateLimitResetDate(from response: HTTPURLResponse) -> Date? {
        if let resetHeader = response.value(forHTTPHeaderField: "x-ratelimit-reset"),
           let epoch = TimeInterval(resetHeader.trimmingCharacters(in: .whitespaces)),
           epoch > 0 {
            return Date(timeIntervalSince1970: epoch)
        }
        if let retryAfter = response.value(forHTTPHeaderField: "retry-after"),
           let seconds = TimeInterval(retryAfter.trimmingCharacters(in: .whitespaces)),
           seconds > 0 {
            return Date().addingTimeInterval(seconds)
        }
        return nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var progressSnapshot: (Int64, Int64?)?
        var shouldCancel = false

        lock.lock()
        if failure != nil {
            lock.unlock()
            dataTask.cancel()
            return
        }

        let newTotal = receivedBytes + Int64(data.count)
        if newTotal > maxBytes {
            failure = UpdateError.responseTooLarge
            shouldCancel = true
        } else {
            receivedBytes = newTotal
            switch destination {
            case .memory:
                buffer.append(data)
            case .redirectProbe:
                break
            case let .file(_, fd):
                if !writeAll(data, to: fd) {
                    failure = UpdateError.stagingFailure("failed writing downloaded update to disk")
                    shouldCancel = true
                } else {
                    hasher.update(data: data)
                    let now = ProcessInfo.processInfo.systemUptime
                    let isFinal = expectedBytes.map { receivedBytes >= $0 } ?? false
                    if isFinal || now - lastProgressUptime >= 0.1 {
                        lastProgressUptime = now
                        progressSnapshot = (receivedBytes, expectedBytes)
                    }
                }
            }
        }
        lock.unlock()

        if shouldCancel {
            dataTask.cancel()
        } else if let progressSnapshot {
            onProgress?(progressSnapshot.0, progressSnapshot.1)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !isCompleted else {
            lock.unlock()
            return
        }
        isCompleted = true
        let recordedFailure = failure
        let destinationSnapshot = destination
        let finalBytes = receivedBytes
        let finalData = buffer
        let finalETag = responseETag
        let wasNotModified = receivedNotModified
        let probedLocation = probedRedirectLocation
        let finalDigest = Data(hasher.finalize())
        let callback = completion
        completion = nil
        lock.unlock()

        // Flush and close file descriptor before reporting completion.
        let syncError = flushAndCloseFileIfNeeded(destination: destinationSnapshot)

        if let recordedFailure {
            callback?(.failure(recordedFailure))
            return
        }

        if case .redirectProbe = destinationSnapshot, let probedLocation {
            callback?(.success(.redirectLocation(probedLocation)))
            return
        }

        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                callback?(.failure(CancellationError()))
            } else {
                callback?(.failure(UpdateError.networkFailure(error.localizedDescription)))
            }
            return
        }

        if let syncError {
            callback?(.failure(syncError))
            return
        }

        switch destinationSnapshot {
        case .memory:
            if wasNotModified {
                callback?(.success(.notModified))
            } else {
                callback?(.success(.memory(finalData, etag: finalETag)))
            }
        case .redirectProbe:
            callback?(.success(.redirectLocation(probedLocation)))
        case let .file(url, _):
            callback?(.success(.file(DownloadedArchiveResult(
                fileURL: url,
                byteCount: finalBytes,
                sha256: finalDigest
            ))))
        }
    }

    private func recordFailure(_ error: Error) {
        lock.lock()
        if failure == nil {
            failure = error
        }
        lock.unlock()
    }

    private func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return true }
            var written = 0
            while written < rawBuffer.count {
                let result = write(fd, base.advanced(by: written), rawBuffer.count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if result == 0 { return false }
                written += result
            }
            return true
        }
    }

    private func flushAndCloseFileIfNeeded(destination: TransferDestination) -> Error? {
        lock.lock()
        guard !fileClosed else {
            lock.unlock()
            return nil
        }
        fileClosed = true
        lock.unlock()

        if case let .file(_, fd) = destination {
            let syncStatus = fsync(fd)
            let closeStatus = close(fd)
            if syncStatus != 0 || closeStatus != 0 {
                return UpdateError.stagingFailure("failed flushing downloaded file to disk")
            }
        }
        return nil
    }

    private func closeFileIfNeeded() {
        lock.lock()
        guard !fileClosed else {
            lock.unlock()
            return
        }
        fileClosed = true
        let dest = destination
        lock.unlock()

        if case let .file(_, fd) = dest {
            close(fd)
        }
    }
}

// MARK: - High-Level GitHub Release Client

final class GitHubReleaseClient: @unchecked Sendable {
    private struct CachedAPICheck {
        let endpoint: URL
        let etag: String
        let releases: [GitHubReleaseDTO]
    }

    private let transport: any UpdateNetworkTransport
    private let cacheLock = NSLock()
    private var cachedCheck: CachedAPICheck?

    init(transport: any UpdateNetworkTransport = SecureUpdateNetworkTransport()) {
        self.transport = transport
    }

    func checkForUpdate(
        currentVersion: SemanticVersion,
        includePrereleases: Bool,
        architecture: GitHubReleaseSelector.Architecture = .current
    ) async throws -> AvailableUpdate? {
        let endpoint = includePrereleases
            ? UpdatePolicy.releasesListEndpoint
            : UpdatePolicy.latestReleaseEndpoint

        let cachedETag = currentCachedETag(for: endpoint)

        do {
            let apiResult = try await transport.fetchAPIResponse(
                from: endpoint,
                ifNoneMatch: cachedETag,
                maxBytes: Int64(UpdatePolicy.maxAPIResponseBytes),
                timeout: UpdatePolicy.apiRequestTimeout
            )

            let releases: [GitHubReleaseDTO]
            switch apiResult {
            case .notModified:
                guard let cached = currentCachedReleases(for: endpoint) else {
                    throw UpdateError.invalidReleasePayload("unexpected 304 without cached release data")
                }
                releases = cached

            case let .modified(data, etag):
                do {
                    if includePrereleases {
                        releases = try JSONDecoder().decode([GitHubReleaseDTO].self, from: data)
                    } else {
                        let single = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
                        releases = [single]
                    }
                } catch {
                    throw UpdateError.invalidReleasePayload("could not decode GitHub Releases JSON")
                }
                if let etag, !etag.isEmpty {
                    storeCachedCheck(CachedAPICheck(endpoint: endpoint, etag: etag, releases: releases))
                }
            }

            return try GitHubReleaseSelector.selectUpdate(
                from: releases,
                currentVersion: currentVersion,
                includePrereleases: includePrereleases,
                architecture: architecture
            )
        } catch let UpdateError.rateLimited(resetAt, _) {
            // When unauthenticated api.github.com quota (60 req/hr per IP) is exhausted,
            // inspect the HTTPS redirect Location of github.com/<owner>/<repo>/releases/latest
            // (which does not consume API quota and downloads zero HTML).
            if let location = try? await transport.probeRedirectLocation(
                from: UpdatePolicy.latestReleaseWebRedirectURL,
                endpointKind: .webLatestReleaseCheck,
                timeout: UpdatePolicy.apiRequestTimeout
            ),
               let (tag, version) = UpdateURLValidator.extractValidatedTag(fromLatestReleaseRedirect: location) {
                if !includePrereleases && version <= currentVersion {
                    // Verified up to date without needing API quota.
                    return nil
                }
                if version > currentVersion {
                    // Newer version exists; fail closed for auto-install until API metadata/digest is reachable.
                    throw UpdateError.rateLimited(resetAt: resetAt, newerVersionTag: tag)
                }
            }
            throw UpdateError.rateLimited(resetAt: resetAt, newerVersionTag: nil)
        }
    }

    private func currentCachedETag(for endpoint: URL) -> String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard cachedCheck?.endpoint == endpoint else { return nil }
        return cachedCheck?.etag
    }

    private func currentCachedReleases(for endpoint: URL) -> [GitHubReleaseDTO]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard cachedCheck?.endpoint == endpoint else { return nil }
        return cachedCheck?.releases
    }

    private func storeCachedCheck(_ check: CachedAPICheck) {
        cacheLock.lock()
        cachedCheck = check
        cacheLock.unlock()
    }

    func fetchExpectedSHA256(for update: AvailableUpdate) async throws -> Data {
        if let rawDigest = update.archiveAsset.apiDigest,
           !rawDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try UpdateCrypto.parseAPIDigest(rawDigest)
        }

        guard let checksumAsset = update.checksumAsset else {
            throw UpdateError.missingDigest
        }

        let data = try await transport.fetchData(
            from: checksumAsset.downloadURL,
            endpointKind: .initialAssetDownload,
            acceptHeader: "application/octet-stream",
            maxBytes: Int64(UpdatePolicy.maxMetadataAssetBytes),
            timeout: UpdatePolicy.apiRequestTimeout
        )

        let lowerName = checksumAsset.name.lowercased()
        let isSingle = lowerName == "\(update.archiveAsset.name).sha256".lowercased() ||
            lowerName == "\(update.archiveAsset.name).sha256sum".lowercased()

        return try UpdateCrypto.parseChecksumFile(
            data,
            forAssetNamed: update.archiveAsset.name,
            isSingleAssetFile: isSingle
        )
    }

    func fetchDetachedSignature(for update: AvailableUpdate) async throws -> Data {
        guard let sigAsset = update.signatureAsset else {
            throw UpdateError.missingSignatureAsset
        }

        return try await transport.fetchData(
            from: sigAsset.downloadURL,
            endpointKind: .initialAssetDownload,
            acceptHeader: "application/octet-stream",
            maxBytes: Int64(UpdatePolicy.maxMetadataAssetBytes),
            timeout: UpdatePolicy.apiRequestTimeout
        )
    }

    func downloadArchive(
        for update: AvailableUpdate,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> DownloadedArchiveResult {
        try await transport.downloadFile(
            from: update.archiveAsset.downloadURL,
            to: destinationURL,
            maxBytes: UpdatePolicy.maxArchiveBytes,
            timeout: UpdatePolicy.downloadRequestTimeout,
            onProgress: onProgress
        )
    }
}
