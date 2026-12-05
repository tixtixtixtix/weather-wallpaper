import Darwin
import Foundation
import Security

/// Inspects the running app bundle's install environment and cryptographic signing identity,
/// and strictly verifies candidate `.app` bundles before replacement.
enum AppBundleVerifier {
    struct SigningIdentity: Equatable, @unchecked Sendable {
        let bundleIdentifier: String
        let teamIdentifier: String?
        let isAdHoc: Bool
        let designatedRequirement: SecRequirement?

        var hasVerifiedDeveloperTeam: Bool {
            !isAdHoc && (teamIdentifier?.isEmpty == false) && designatedRequirement != nil
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.bundleIdentifier == rhs.bundleIdentifier &&
                lhs.teamIdentifier == rhs.teamIdentifier &&
                lhs.isAdHoc == rhs.isAdHoc
        }
    }

    struct BundleMetadata: Equatable, Sendable {
        let bundleIdentifier: String
        let shortVersion: SemanticVersion
        let executableName: String
        let minimumSystemVersion: String?
    }

    /// Preflight check: fails closed if the running app is sandboxed, translocated,
    /// not a `.app` bundle, or sits in a read-only/non-writable directory.
    static func verifyInstallLocationWritable(
        bundleURL: URL,
        isSandboxed: Bool = AppBundleVerifier.isCurrentProcessSandboxed()
    ) throws {
        if isSandboxed {
            throw UpdateError.sandboxedApp
        }

        let standardized = bundleURL.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app" else {
            throw UpdateError.unsupportedInstallLocation("not running from an .app bundle")
        }

        // Reject macOS App Translocation paths (quarantined downloads launched from ~/Downloads or DMG).
        if isTranslocated(bundleURL: standardized) {
            throw UpdateError.translocatedApp
        }

        var bundleStat = stat()
        guard lstat(standardized.path, &bundleStat) == 0,
              (bundleStat.st_mode & S_IFMT) == S_IFDIR else {
            throw UpdateError.unsupportedInstallLocation("installed app bundle is missing or a symlink")
        }

        let parentURL = standardized.deletingLastPathComponent()

        // Check filesystem mount flags for read-only volumes (e.g. DMG mounts or read-only APFS).
        var fs = statfs()
        guard statfs(parentURL.path, &fs) == 0 else {
            throw UpdateError.readOnlyInstallLocation
        }
        if (fs.f_flags & UInt32(MNT_RDONLY)) != 0 {
            throw UpdateError.readOnlyInstallLocation
        }
        let fsType = withUnsafePointer(to: &fs.f_fstypename) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) {
                String(cString: $0)
            }
        }
        if fsType == "nullfs" {
            // App Translocation uses read-only nullfs mounts.
            throw UpdateError.translocatedApp
        }

        // Standard user privilege check — never escalate to root.
        guard access(parentURL.path, W_OK | X_OK) == 0,
              access(standardized.path, W_OK) == 0 else {
            throw UpdateError.readOnlyInstallLocation
        }
    }

    static func isCurrentProcessSandboxed() -> Bool {
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil {
            return true
        }
        var selfCode: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &selfCode) == errSecSuccess,
              let code = selfCode else {
            return false
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess,
              let sCode = staticCode else {
            return false
        }
        var infoCF: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(sCode, infoFlags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else {
            return false
        }
        return (entitlements["com.apple.security.app-sandbox"] as? Bool) == true
    }

    static func isTranslocated(bundleURL: URL) -> Bool {
        let path = bundleURL.standardizedFileURL.path
        if path.contains("/AppTranslocation/") {
            return true
        }
        if let securityHandle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY | RTLD_NOLOAD) {
            typealias SecTranslocateIsTranslocatedURLFn = @convention(c) (CFURL, UnsafeMutablePointer<DarwinBoolean>, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Bool
            if let sym = dlsym(securityHandle, "SecTranslocateIsTranslocatedURL") {
                let fn = unsafeBitCast(sym, to: SecTranslocateIsTranslocatedURLFn.self)
                var translocated: DarwinBoolean = false
                if fn(bundleURL as CFURL, &translocated, nil), translocated.boolValue {
                    return true
                }
            }
        }
        return false
    }

    /// Reads the running application's signing identity using `Security.framework`.
    static func inspectSigningIdentity(of bundleURL: URL) throws -> SigningIdentity {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(), &staticCode)
        guard createStatus == errSecSuccess, let code = staticCode else {
            throw UpdateError.codeSignatureInvalid("SecStaticCodeCreateWithPath failed (\(createStatus))")
        }

        var infoCF: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        let infoStatus = SecCodeCopySigningInformation(code, infoFlags, &infoCF)
        guard infoStatus == errSecSuccess, let info = infoCF as? [String: Any] else {
            throw UpdateError.codeSignatureInvalid("SecCodeCopySigningInformation failed (\(infoStatus))")
        }

        guard let signingIdentifier = info[kSecCodeInfoIdentifier as String] as? String,
              !signingIdentifier.isEmpty else {
            throw UpdateError.codeSignatureInvalid("bundle has no code signing identifier")
        }

        let teamIdentifier = info[kSecCodeInfoTeamIdentifier as String] as? String
        let rawFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let isAdHoc = (rawFlags & SecCodeSignatureFlags.adhoc.rawValue) != 0

        var requirement: SecRequirement?
        let reqStatus = SecCodeCopyDesignatedRequirement(code, SecCSFlags(), &requirement)
        let resolvedRequirement = reqStatus == errSecSuccess ? requirement : nil

        return SigningIdentity(
            bundleIdentifier: signingIdentifier,
            teamIdentifier: teamIdentifier,
            isAdHoc: isAdHoc,
            designatedRequirement: resolvedRequirement
        )
    }

    /// Reads and strictly validates `Contents/Info.plist` directly from disk (bypassing `Bundle` caches).
    static func verifyCandidateMetadata(
        at appURL: URL,
        expectedBundleIdentifier: String = UpdatePolicy.expectedBundleIdentifier,
        expectedVersion: SemanticVersion,
        currentVersion: SemanticVersion,
        hostOSVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) throws -> BundleMetadata {
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let plistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)

        // Open Info.plist with O_NOFOLLOW to prevent symlink redirection.
        let fd = open(plistURL.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw UpdateError.bundleMetadataMismatch("missing Contents/Info.plist")
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= 1_048_576 else {
            throw UpdateError.bundleMetadataMismatch("Info.plist is invalid or oversized")
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try handle.readToEnd(),
              let rawPlist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let plist = rawPlist as? [String: Any] else {
            throw UpdateError.bundleMetadataMismatch("unable to parse Contents/Info.plist")
        }

        guard let packageType = plist["CFBundlePackageType"] as? String, packageType == "APPL" else {
            throw UpdateError.bundleMetadataMismatch("CFBundlePackageType is not APPL")
        }

        guard let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID == expectedBundleIdentifier else {
            throw UpdateError.bundleMetadataMismatch("CFBundleIdentifier does not match \(expectedBundleIdentifier)")
        }

        guard let executableName = plist["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\"),
              !executableName.contains("\0"),
              executableName != ".",
              executableName != ".." else {
            throw UpdateError.bundleMetadataMismatch("invalid CFBundleExecutable")
        }

        let executableURL = contentsURL
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent(executableName, isDirectory: false)
        var execStat = stat()
        guard lstat(executableURL.path, &execStat) == 0,
              (execStat.st_mode & S_IFMT) == S_IFREG,
              (execStat.st_mode & 0o111) != 0 else {
            throw UpdateError.bundleMetadataMismatch("main executable is missing, non-regular, or not executable")
        }

        guard let shortVersionRaw = plist["CFBundleShortVersionString"] as? String,
              let shortVersion = SemanticVersion(parsing: shortVersionRaw, allowLeadingV: false) else {
            throw UpdateError.bundleMetadataMismatch("CFBundleShortVersionString is not a valid semantic version")
        }

        guard shortVersion == expectedVersion else {
            throw UpdateError.bundleMetadataMismatch(
                "bundle version \(shortVersion.canonicalString) does not match release tag \(expectedVersion.canonicalString)"
            )
        }

        guard shortVersion > currentVersion else {
            throw UpdateError.bundleMetadataMismatch("candidate version is not strictly newer than installed version")
        }

        let minimumOS = plist["LSMinimumSystemVersion"] as? String
        if let minimumOS, !minimumOS.isEmpty, !isHostOSVersion(hostOSVersion, atLeast: minimumOS) {
            throw UpdateError.incompatibleSystemVersion(minimumOS)
        }

        return BundleMetadata(
            bundleIdentifier: bundleID,
            shortVersion: shortVersion,
            executableName: executableName,
            minimumSystemVersion: minimumOS
        )
    }

    /// Cryptographically verifies the candidate `.app`'s macOS code signature.
    ///
    /// - When `runningIdentity.hasVerifiedDeveloperTeam` is true: requires the candidate to be
    ///   strictly valid across all architectures and nested code, NOT ad-hoc, matching both
    ///   `runningIdentity.teamIdentifier` and `runningIdentity.designatedRequirement`.
    /// - When `runningIdentity.hasVerifiedDeveloperTeam` is false (ad-hoc build): requires
    ///   `verifiedByDetachedEd25519 == true` (fail closed otherwise!), AND still verifies strict
    ///   structural code-signature validity and matching bundle identifier.
    static func verifyCandidateCodeSignature(
        at candidateAppURL: URL,
        expectedBundleIdentifier: String = UpdatePolicy.expectedBundleIdentifier,
        runningIdentity: SigningIdentity,
        verifiedByDetachedEd25519: Bool
    ) throws {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(candidateAppURL as CFURL, SecCSFlags(), &staticCode)
        guard createStatus == errSecSuccess, let code = staticCode else {
            throw UpdateError.codeSignatureInvalid("could not create SecStaticCode (\(createStatus))")
        }

        let strictFlags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate
        )

        if runningIdentity.hasVerifiedDeveloperTeam {
            guard let expectedTeam = runningIdentity.teamIdentifier,
                  let requirement = runningIdentity.designatedRequirement else {
                throw UpdateError.missingTrustAnchor
            }

            // Validate full signature, nested code, certificate chain, and running app's designated requirement.
            var validationError: Unmanaged<CFError>?
            let checkStatus = SecStaticCodeCheckValidityWithErrors(code, strictFlags, requirement, &validationError)
            guard checkStatus == errSecSuccess else {
                let reason = (validationError?.takeRetainedValue() as Error?)?.localizedDescription
                    ?? "OSStatus \(checkStatus)"
                throw UpdateError.signingIdentityMismatch(reason)
            }

            let candidateIdentity = try inspectSigningIdentity(of: candidateAppURL)
            guard !candidateIdentity.isAdHoc else {
                throw UpdateError.signingIdentityMismatch("candidate is ad-hoc signed")
            }
            guard candidateIdentity.bundleIdentifier == expectedBundleIdentifier,
                  candidateIdentity.bundleIdentifier == runningIdentity.bundleIdentifier else {
                throw UpdateError.signingIdentityMismatch("signing identifier mismatch")
            }
            guard candidateIdentity.teamIdentifier == expectedTeam else {
                throw UpdateError.signingIdentityMismatch("Team ID mismatch")
            }
        } else {
            // Ad-hoc builds CANNOT rely on OS code signing alone for publisher authenticity.
            guard verifiedByDetachedEd25519 else {
                throw UpdateError.missingTrustAnchor
            }

            // Still verify the extracted bundle's signature isn't corrupted and matches our bundle ID.
            var validationError: Unmanaged<CFError>?
            let checkStatus = SecStaticCodeCheckValidityWithErrors(code, strictFlags, nil, &validationError)
            guard checkStatus == errSecSuccess else {
                let reason = (validationError?.takeRetainedValue() as Error?)?.localizedDescription
                    ?? "OSStatus \(checkStatus)"
                throw UpdateError.codeSignatureInvalid(reason)
            }

            let candidateIdentity = try inspectSigningIdentity(of: candidateAppURL)
            guard candidateIdentity.bundleIdentifier == expectedBundleIdentifier else {
                throw UpdateError.signingIdentityMismatch("signing identifier does not match \(expectedBundleIdentifier)")
            }
        }
    }

    static func isHostOSVersion(_ host: OperatingSystemVersion, atLeast minimum: String) -> Bool {
        let parts = minimum.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return true }
        let reqMajor = parts[0]
        let reqMinor = parts.count > 1 ? parts[1] : 0
        let reqPatch = parts.count > 2 ? parts[2] : 0

        if host.majorVersion != reqMajor { return host.majorVersion > reqMajor }
        if host.minorVersion != reqMinor { return host.minorVersion > reqMinor }
        return host.patchVersion >= reqPatch
    }
}
