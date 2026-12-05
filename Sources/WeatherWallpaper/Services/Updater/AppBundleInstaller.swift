import AppKit
import CoreServices
import Darwin
import Foundation

/// Owns secure owner-only (`0700`) same-volume staging, atomic swap replacement, and clean relaunch.
///
/// Security guarantees:
/// - Staging directories are created on the exact same filesystem volume (`st_dev`) as the installed app
///   with strict owner-only (`0700`) permissions, preventing cross-volume copies and TOCTOU tampering.
/// - All temporary files are deleted on every failure path (fail closed).
/// - Atomic swap uses `renamex_np(..., RENAME_SWAP)` (with `FileManager.replaceItemAt` fallback),
///   leaving the existing app untouched if replacement fails.
/// - Clean relaunch uses native AppKit (`NSWorkspace.shared.openApplication`) — zero shell commands.
enum AppBundleInstaller {
    /// RAII-style handle for a `0700` owner-only staging directory on the target app's filesystem volume.
    final class StagingWorkspace {
        let rootURL: URL
        let archiveURL: URL
        let extractionURL: URL
        private var cleanedUp = false

        init(forTargetApp targetAppURL: URL) throws {
            let parentURL = targetAppURL.deletingLastPathComponent().standardizedFileURL
            var parentStat = stat()
            guard stat(parentURL.path, &parentStat) == 0 else {
                throw UpdateError.readOnlyInstallLocation
            }
            let targetDevice = parentStat.st_dev

            let createdRoot = try Self.createSameVolumeStagingDirectory(
                forTargetApp: targetAppURL,
                parentURL: parentURL,
                expectedDevice: targetDevice
            )

            // Verify ownership, real directory, same volume, and strict 0700 permissions.
            do {
                try Self.enforceSecureDirectoryProperties(at: createdRoot, expectedDevice: targetDevice)
                let extractDir = createdRoot.appendingPathComponent("extracted", isDirectory: true)
                guard mkdir(extractDir.path, 0o700) == 0 else {
                    throw UpdateError.stagingFailure("unable to create extraction directory")
                }
                try Self.enforceSecureDirectoryProperties(at: extractDir, expectedDevice: targetDevice)

                self.rootURL = createdRoot
                self.archiveURL = createdRoot.appendingPathComponent("update.zip", isDirectory: false)
                self.extractionURL = extractDir
            } catch {
                try? FileManager.default.removeItem(at: createdRoot)
                throw error
            }
        }

        deinit {
            cleanup()
        }

        func cleanup() {
            guard !cleanedUp else { return }
            cleanedUp = true
            try? FileManager.default.removeItem(at: rootURL)
        }

        private static func createSameVolumeStagingDirectory(
            forTargetApp targetAppURL: URL,
            parentURL: URL,
            expectedDevice: dev_t
        ) throws -> URL {
            // Prefer Apple's itemReplacementDirectory (creates an owner-only 0700 temp folder on the same volume).
            if let candidate = try? FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: targetAppURL,
                create: true
            ) {
                var st = stat()
                if lstat(candidate.path, &st) == 0,
                   (st.st_mode & S_IFMT) == S_IFDIR,
                   st.st_dev == expectedDevice {
                    return candidate
                }
                try? FileManager.default.removeItem(at: candidate)
            }

            // Fallback: atomically create a hidden 0700 directory directly inside the target's parent directory.
            let template = parentURL.appendingPathComponent(".WeatherWallpaper-Update-XXXXXX").path
            var buffer = Array(template.utf8CString)
            let createdPath: String? = buffer.withUnsafeMutableBufferPointer { ptr -> String? in
                guard let base = ptr.baseAddress, let result = mkdtemp(base) else { return nil }
                return String(cString: result)
            }
            guard let createdPath else {
                throw UpdateError.stagingFailure("mkdtemp failed on target volume (errno \(errno))")
            }
            return URL(fileURLWithPath: createdPath, isDirectory: true)
        }

        private static func enforceSecureDirectoryProperties(at url: URL, expectedDevice: dev_t) throws {
            guard chmod(url.path, 0o700) == 0 else {
                throw UpdateError.stagingFailure("chmod 0700 failed")
            }
            var st = stat()
            guard lstat(url.path, &st) == 0 else {
                throw UpdateError.stagingFailure("lstat failed on staging directory")
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw UpdateError.stagingFailure("staging directory is not a real directory")
            }
            guard st.st_uid == getuid() else {
                throw UpdateError.stagingFailure("staging directory owner mismatch")
            }
            guard (st.st_mode & 0o777) == 0o700 else {
                throw UpdateError.stagingFailure("staging directory permissions are not 0700")
            }
            guard st.st_dev == expectedDevice else {
                throw UpdateError.stagingFailure("staging directory is not on the same volume as the installed app")
            }
        }
    }

    /// Atomically replaces `installedAppURL` with the verified `stagedAppURL` on the same volume.
    /// If the swap fails, `installedAppURL` remains completely intact.
    static func atomicallySwapAppBundle(
        stagedAppURL: URL,
        replacing installedAppURL: URL
    ) throws {
        // Re-verify both endpoints are real directories on the exact same filesystem volume.
        var stagedStat = stat()
        var installedStat = stat()
        guard lstat(stagedAppURL.path, &stagedStat) == 0,
              (stagedStat.st_mode & S_IFMT) == S_IFDIR else {
            throw UpdateError.atomicSwapFailed("staged app bundle missing")
        }
        guard lstat(installedAppURL.path, &installedStat) == 0,
              (installedStat.st_mode & S_IFMT) == S_IFDIR else {
            throw UpdateError.atomicSwapFailed("installed app bundle missing")
        }
        guard stagedStat.st_dev == installedStat.st_dev else {
            throw UpdateError.atomicSwapFailed("staged app is not on the same filesystem volume")
        }

        // Defensively clear quarantine xattr on the verified staged app (native syscall, no shell).
        removeQuarantineAttributeIfPresent(at: stagedAppURL)

        // Primary: single-syscall atomic exchange via Darwin renamex_np(..., RENAME_SWAP).
        // On success, installedAppURL now points to the NEW verified app, and stagedAppURL points
        // to the OLD app inside our 0700 staging directory (cleaned up afterward).
        let swapResult = stagedAppURL.path.withCString { stagedCStr in
            installedAppURL.path.withCString { installedCStr in
                renamex_np(stagedCStr, installedCStr, UInt32(RENAME_SWAP))
            }
        }

        if swapResult == 0 {
            return
        }

        let swapErrno = errno
        // Fallback for non-APFS/HFS+ filesystems that return ENOTSUP / EINVAL for RENAME_SWAP.
        if swapErrno == ENOTSUP || swapErrno == EINVAL {
            do {
                _ = try FileManager.default.replaceItemAt(
                    installedAppURL,
                    withItemAt: stagedAppURL,
                    backupItemName: nil,
                    options: []
                )
                return
            } catch {
                throw UpdateError.atomicSwapFailed(error.localizedDescription)
            }
        }

        throw UpdateError.atomicSwapFailed("atomic swap failed (errno \(swapErrno))")
    }

    /// Launches a fresh instance of the newly swapped `.app` bundle via native AppKit LaunchServices APIs
    /// (zero shells, zero remote arguments) and returns once launch succeeds.
    @MainActor
    static func relaunchInstalledApp(at appURL: URL) async throws {
        // Refresh LaunchServices metadata for the newly swapped bundle.
        LSRegisterURL(appURL as CFURL, true)

        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        config.addsToRecentItems = false

        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        } catch {
            throw UpdateError.relaunchFailed(error.localizedDescription)
        }
    }

    private static func removeQuarantineAttributeIfPresent(at rootURL: URL) {
        let attrName = "com.apple.quarantine"
        _ = removexattr(rootURL.path, attrName, XATTR_NOFOLLOW)
        if let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) {
            for case let itemURL as URL in enumerator {
                _ = removexattr(itemURL.path, attrName, XATTR_NOFOLLOW)
            }
        }
    }
}
