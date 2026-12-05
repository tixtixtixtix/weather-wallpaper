import CryptoKit
import Darwin
import Foundation

/// Cryptographic integrity (SHA-256) and authenticity (Ed25519) primitives built strictly on Apple CryptoKit.
enum UpdateCrypto {
    /// Parses a GitHub API asset digest string (`"sha256:<64-hex>"`) into 32 raw bytes.
    static func parseAPIDigest(_ raw: String) throws -> Data {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("sha256:") else {
            throw UpdateError.malformedDigest
        }
        let hex = String(trimmed.dropFirst("sha256:".count))
        guard let bytes = decodeHexSHA256(hex) else {
            throw UpdateError.malformedDigest
        }
        return bytes
    }

    /// Parses a checksum file (`<archive>.sha256`, `SHA256SUMS.txt`, etc.) for a specific asset filename.
    /// Fails closed on missing, malformed, or conflicting entries.
    static func parseChecksumFile(
        _ data: Data,
        forAssetNamed assetName: String,
        isSingleAssetFile: Bool
    ) throws -> Data {
        guard let text = String(data: data, encoding: .utf8) else {
            throw UpdateError.malformedDigest
        }
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        guard !lines.isEmpty else {
            throw UpdateError.missingDigest
        }

        // Allow bare 64-hex digest ONLY when the file is explicitly named for this single asset.
        if isSingleAssetFile, lines.count == 1, let bare = decodeHexSHA256(lines[0]) {
            return bare
        }

        var matches: [Data] = []
        for line in lines {
            if let (name, digest) = parseChecksumLine(line), name == assetName {
                matches.append(digest)
            }
        }

        guard let first = matches.first else {
            throw UpdateError.missingDigest
        }
        // Fail closed if conflicting hashes exist for the same filename.
        for digest in matches.dropFirst() where !constantTimeEqual(first, digest) {
            throw UpdateError.malformedDigest
        }
        return first
    }

    static func decodeHexSHA256(_ hex: String) -> Data? {
        guard hex.utf8.count == 64 else { return nil }
        var bytes = Data()
        bytes.reserveCapacity(32)
        var iterator = hex.utf8.makeIterator()
        while let hiChar = iterator.next(), let loChar = iterator.next() {
            guard let hi = hexNibble(hiChar), let lo = hexNibble(loChar) else { return nil }
            bytes.append((hi << 4) | lo)
        }
        return bytes.count == 32 ? bytes : nil
    }

    static func hexString(for digest: Data) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison for cryptographic digests.
    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    /// Computes SHA-256 by streaming from an `O_NOFOLLOW` regular file descriptor.
    static func sha256OfRegularFile(at url: URL, maxBytes: Int64) throws -> (digest: Data, byteCount: Int64) {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw UpdateError.stagingFailure("unable to open downloaded archive for hashing")
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw UpdateError.stagingFailure("unable to stat downloaded archive")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw UpdateError.archiveSecurityViolation("downloaded archive is not a regular file")
        }
        guard st.st_size > 0, st.st_size <= maxBytes else {
            throw UpdateError.responseTooLarge
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var total: Int64 = 0

        while true {
            let n = buffer.withUnsafeMutableBytes { ptr -> ssize_t in
                guard let base = ptr.baseAddress else { return -1 }
                return read(fd, base, ptr.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw UpdateError.stagingFailure("failed reading archive during SHA-256 verification")
            }
            if n == 0 { break }
            total += Int64(n)
            guard total <= maxBytes else {
                throw UpdateError.responseTooLarge
            }
            hasher.update(data: buffer[0..<n])
        }

        return (Data(hasher.finalize()), total)
    }

    /// Verifies a detached Ed25519 signature (raw 64 bytes or Base64-encoded 64 bytes) against the
    /// exact archive file bytes and simultaneously confirms the archive SHA-256 digest matches.
    static func verifyDetachedEd25519Signature(
        signatureData: Data,
        forFileAt fileURL: URL,
        expectedSHA256: Data,
        publicKeyBase64: String,
        maxArchiveBytes: Int64
    ) throws {
        guard let keyBytes = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              keyBytes.count == 32,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes) else {
            throw UpdateError.invalidSignature
        }

        let rawSignature = try decodeEd25519Signature(signatureData)

        // Open with O_NOFOLLOW, verify regular file & bounded size, then read bytes once so
        // SHA-256 and Ed25519 run over the exact same in-memory byte sequence (zero TOCTOU).
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw UpdateError.stagingFailure("unable to open archive for signature verification")
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= maxArchiveBytes else {
            throw UpdateError.invalidSignature
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let archiveBytes = try handle.readToEnd(),
              Int64(archiveBytes.count) == st.st_size else {
            throw UpdateError.stagingFailure("failed reading archive for signature verification")
        }

        let computedDigest = Data(SHA256.hash(data: archiveBytes))
        guard constantTimeEqual(computedDigest, expectedSHA256) else {
            throw UpdateError.digestMismatch
        }

        guard publicKey.isValidSignature(rawSignature, for: archiveBytes) else {
            throw UpdateError.invalidSignature
        }
    }

    static func decodeEd25519Signature(_ data: Data) throws -> Data {
        if data.count == 64 {
            return data
        }
        if let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let decoded = Data(base64Encoded: trimmed), decoded.count == 64 {
                return decoded
            }
        }
        throw UpdateError.invalidSignature
    }

    private static func parseChecksumLine(_ line: String) -> (filename: String, digest: Data)? {
        // BSD format: SHA256 (filename.zip) = <64-hex>
        if line.hasPrefix("SHA256 ("), let closeParen = line.range(of: ") = ") {
            let rawName = String(line[line.index(line.startIndex, offsetBy: "SHA256 (".count)..<closeParen.lowerBound])
            let hex = String(line[closeParen.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard let digest = decodeHexSHA256(hex),
                  let cleanName = normalizeChecksumFilename(rawName) else { return nil }
            return (cleanName, digest)
        }

        // GNU / shasum format: <64-hex> [ *]<filename>
        guard line.utf8.count > 65 else { return nil }
        let splitIndex = line.index(line.startIndex, offsetBy: 64)
        let hexPart = String(line[..<splitIndex])
        guard let digest = decodeHexSHA256(hexPart) else { return nil }
        let remainder = line[splitIndex...]
        guard remainder.first == " " || remainder.first == "\t" else { return nil }
        var rawName = remainder.drop { $0 == " " || $0 == "\t" }
        if rawName.first == "*" {
            rawName = rawName.dropFirst()
        }
        guard let cleanName = normalizeChecksumFilename(String(rawName)) else { return nil }
        return (cleanName, digest)
    }

    private static func normalizeChecksumFilename(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("./") {
            name = String(name.dropFirst(2))
        }
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), !name.contains("\0") else {
            return nil
        }
        return name
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }
}
