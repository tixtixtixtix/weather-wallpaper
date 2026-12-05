#!/usr/bin/env swift
// Zero-dependency Ed25519 release signing tool for Weather Wallpaper (CryptoKit).
//
// Usage:
//   swift Scripts/sign-release.swift keygen [--key-path <path>] [--force]
//   swift Scripts/sign-release.swift pubkey [--key-path <path>]
//   swift Scripts/sign-release.swift sign <archive.zip> [--key-path <path>] [--output <archive.zip.sig>]
//   swift Scripts/sign-release.swift verify <archive.zip> <archive.zip.sig> --public-key <base64>

import CryptoKit
import Darwin
import Foundation

enum CLIError: LocalizedError {
    case usage(String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case let .usage(text), let .message(text):
            text
        }
    }
}

func defaultKeyPath() -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return "\(home)/.config/weather-wallpaper/release-ed25519.key"
}

func expandTilde(_ path: String) -> String {
    (path as NSString).expandingTildeInPath
}

func parseOption(_ flag: String, from args: inout [String]) throws -> String? {
    guard let idx = args.firstIndex(of: flag) else { return nil }
    guard idx + 1 < args.count else {
        throw CLIError.usage("Missing value for \(flag)")
    }
    let value = args[idx + 1]
    args.removeSubrange(idx...(idx + 1))
    return value
}

func parseFlag(_ flag: String, from args: inout [String]) -> Bool {
    guard let idx = args.firstIndex(of: flag) else { return false }
    args.remove(at: idx)
    return true
}

func loadPrivateKey(from path: String) throws -> Curve25519.Signing.PrivateKey {
    let resolved = expandTilde(path)
    let fd = open(resolved, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else {
        throw CLIError.message("Could not open private key at \(resolved): \(String(cString: strerror(errno)))")
    }
    defer { close(fd) }

    var st = stat()
    guard fstat(fd, &st) == 0 else {
        throw CLIError.message("Could not stat private key at \(resolved)")
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else {
        throw CLIError.message("Private key path is not a regular file: \(resolved)")
    }
    guard (st.st_mode & 0o077) == 0 else {
        throw CLIError.message("Private key at \(resolved) has overly broad permissions; run `chmod 600 \"\(resolved)\"` first.")
    }

    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    guard let raw = try handle.readToEnd(),
          let text = String(data: raw, encoding: .utf8) else {
        throw CLIError.message("Private key file could not be read as UTF-8.")
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let keyBytes = Data(base64Encoded: trimmed), keyBytes.count == 32 else {
        throw CLIError.message("Private key must be Base64-encoded 32-byte raw Curve25519 key material.")
    }
    return try Curve25519.Signing.PrivateKey(rawRepresentation: keyBytes)
}

func writePrivateKey(_ key: Curve25519.Signing.PrivateKey, to path: String, force: Bool) throws {
    let resolved = expandTilde(path)
    let url = URL(fileURLWithPath: resolved)
    let dirURL = url.deletingLastPathComponent()

    try FileManager.default.createDirectory(
        at: dirURL,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
    )
    _ = chmod(dirURL.path, 0o700)

    if force {
        _ = unlink(resolved)
    }

    let fd = open(resolved, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
        if errno == EEXIST {
            throw CLIError.message("Private key already exists at \(resolved). Pass --force to overwrite (warning: breaks updates for existing installs!).")
        }
        throw CLIError.message("Could not create private key file at \(resolved): \(String(cString: strerror(errno)))")
    }
    defer { close(fd) }

    let encoded = Data((key.rawRepresentation.base64EncodedString() + "\n").utf8)
    let written = encoded.withUnsafeBytes { ptr -> ssize_t in
        guard let base = ptr.baseAddress else { return -1 }
        return write(fd, base, ptr.count)
    }
    guard written == encoded.count else {
        _ = unlink(resolved)
        throw CLIError.message("Failed writing private key to \(resolved).")
    }
}

func decodeSignature(_ data: Data) throws -> Data {
    if data.count == 64 {
        return data
    }
    if let text = String(data: data, encoding: .utf8) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let decoded = Data(base64Encoded: trimmed), decoded.count == 64 {
            return decoded
        }
    }
    throw CLIError.message("Signature must be 64 raw bytes or Base64-encoded 64 bytes.")
}

func sha256Hex(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func run() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first else {
        throw CLIError.usage("""
        Usage:
          swift Scripts/sign-release.swift keygen [--key-path <path>] [--force]
          swift Scripts/sign-release.swift pubkey [--key-path <path>]
          swift Scripts/sign-release.swift sign <archive.zip> [--key-path <path>] [--output <archive.zip.sig>]
          swift Scripts/sign-release.swift verify <archive.zip> <archive.zip.sig> --public-key <base64>
        """)
    }
    args.removeFirst()

    switch command {
    case "keygen":
        let keyPath = try parseOption("--key-path", from: &args) ?? defaultKeyPath()
        let force = parseFlag("--force", from: &args)
        guard args.isEmpty else {
            throw CLIError.usage("Unexpected arguments: \(args.joined(separator: " "))")
        }
        let key = Curve25519.Signing.PrivateKey()
        try writePrivateKey(key, to: keyPath, force: force)
        let pubB64 = key.publicKey.rawRepresentation.base64EncodedString()
        print("Private key saved (0600): \(expandTilde(keyPath))")
        print("Public key (Base64):      \(pubB64)")

    case "pubkey":
        let keyPath = try parseOption("--key-path", from: &args) ?? defaultKeyPath()
        guard args.isEmpty else {
            throw CLIError.usage("Unexpected arguments: \(args.joined(separator: " "))")
        }
        let key = try loadPrivateKey(from: keyPath)
        print(key.publicKey.rawRepresentation.base64EncodedString())

    case "sign":
        let keyPath = try parseOption("--key-path", from: &args) ?? defaultKeyPath()
        let explicitOutput = try parseOption("--output", from: &args)
        guard args.count == 1 else {
            throw CLIError.usage("Usage: sign <archive.zip> [--key-path <path>] [--output <archive.zip.sig>]")
        }
        let archivePath = expandTilde(args[0])
        let outputPath = expandTilde(explicitOutput ?? "\(archivePath).sig")

        let key = try loadPrivateKey(from: keyPath)
        let archiveBytes = try Data(contentsOf: URL(fileURLWithPath: archivePath), options: .mappedIfSafe)
        let signature = try key.signature(for: archiveBytes)
        guard key.publicKey.isValidSignature(signature, for: archiveBytes) else {
            throw CLIError.message("Internal error: generated signature failed self-verification.")
        }

        let sigText = signature.base64EncodedString() + "\n"
        try Data(sigText.utf8).write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        print("Signed:     \(archivePath)")
        print("Signature:  \(outputPath)")
        print("SHA-256:    \(sha256Hex(of: archiveBytes))")
        print("Public Key: \(key.publicKey.rawRepresentation.base64EncodedString())")

    case "verify":
        guard let pubB64 = try parseOption("--public-key", from: &args) else {
            throw CLIError.usage("Usage: verify <archive.zip> <archive.zip.sig> --public-key <base64>")
        }
        guard args.count == 2 else {
            throw CLIError.usage("Usage: verify <archive.zip> <archive.zip.sig> --public-key <base64>")
        }
        let archivePath = expandTilde(args[0])
        let sigPath = expandTilde(args[1])

        guard let keyBytes = Data(base64Encoded: pubB64.trimmingCharacters(in: .whitespacesAndNewlines)),
              keyBytes.count == 32 else {
            throw CLIError.message("Public key must be Base64-encoded 32 bytes.")
        }
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)
        let archiveBytes = try Data(contentsOf: URL(fileURLWithPath: archivePath), options: .mappedIfSafe)
        let sigRaw = try decodeSignature(Data(contentsOf: URL(fileURLWithPath: sigPath)))

        guard publicKey.isValidSignature(sigRaw, for: archiveBytes) else {
            throw CLIError.message("Signature verification FAILED for \(archivePath)")
        }
        print("OK: valid Ed25519 signature for \(archivePath) (SHA-256: \(sha256Hex(of: archiveBytes)))")

    default:
        throw CLIError.usage("Unknown subcommand: \(command)")
    }
}

do {
    try run()
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
