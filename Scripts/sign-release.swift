#!/usr/bin/env swift
// Zero-dependency Ed25519 release signing & Sparkle 2 signed appcast tool (CryptoKit).
//
// Usage:
//   swift Scripts/sign-release.swift keygen [--key-path <path>] [--force]
//   swift Scripts/sign-release.swift pubkey [--key-path <path>]
//   swift Scripts/sign-release.swift sign <archive.zip> [--key-path <path>] [--output <archive.zip.sig>]
//   swift Scripts/sign-release.swift verify <archive.zip> <archive.zip.sig> --public-key <base64>
//   swift Scripts/sign-release.swift appcast <archive.zip> --short-version <X.Y.Z> --build <N> [--min-os <14.0>] [--channel <beta>] [--tag <vX.Y.Z>] [--notes <markdown>] [--notes-file <path>] [--merge <existing-appcast.xml>] [--key-path <path>] [--verify-public-key <base64>] --output <appcast.xml>
//   swift Scripts/sign-release.swift verify-appcast <appcast.xml> --public-key <base64>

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

let sparkleFeedSigningPrefix = Data("<!-- sparkle-signatures:\n".utf8)
let sparkleFeedSigningSuffix = Data("-->".utf8)
let maxRetainedAppcastItems = 10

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

func decodePublicKey(_ base64: String) throws -> Curve25519.Signing.PublicKey {
    guard let keyBytes = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)),
          keyBytes.count == 32 else {
        throw CLIError.message("Public key must be Base64-encoded 32 bytes.")
    }
    return try Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)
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

func xmlEscaped(_ string: String) -> String {
    string
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "'", with: "&apos;")
}

func rfc2822Date(_ date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
    return formatter.string(from: date)
}

/// Extracts unsigned appcast content + Sparkle 2.10 `sparkle-signatures` metadata,
/// mirroring `SPUExtractAppcastContent` in Sparkle's `SPUExtractSignedFeed.m`.
func extractSignedAppcast(_ data: Data) -> (content: Data, edSignature: String?, length: UInt64?) {
    guard let prefixRange = data.range(of: sparkleFeedSigningPrefix, options: .backwards) else {
        return (data, nil, nil)
    }
    let content = data.subdata(in: 0..<prefixRange.lowerBound)
    guard let suffixRange = data.range(of: sparkleFeedSigningSuffix, options: [], in: prefixRange.upperBound..<data.endIndex) else {
        return (data, nil, nil)
    }
    let blockData = data.subdata(in: prefixRange.upperBound..<suffixRange.lowerBound)
    guard let blockString = String(data: blockData, encoding: .utf8) else {
        return (data, nil, nil)
    }
    var edSig: String?
    var contentLength: UInt64?
    for rawLine in blockString.split(whereSeparator: \.isNewline) {
        let line = String(rawLine)
        if line.hasPrefix("edSignature:") {
            edSig = line.dropFirst("edSignature:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if line.hasPrefix("length:") {
            let value = line.dropFirst("length:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            contentLength = UInt64(value)
        }
    }
    return (content, edSig, contentLength)
}

/// Signs unsigned appcast XML bytes using Sparkle 2.10's `sparkle-signatures` trailing comment format.
func signAppcastContent(_ contentData: Data, with key: Curve25519.Signing.PrivateKey) throws -> Data {
    let signature = try key.signature(for: contentData)
    let base64Signature = signature.base64EncodedString()
    let signingBlock = "<!-- sparkle-signatures:\nedSignature: \(base64Signature)\nlength: \(contentData.count)\n-->\n"
    var signed = contentData
    signed.append(Data(signingBlock.utf8))
    return signed
}

func verifySignedAppcast(_ data: Data, publicKey: Curve25519.Signing.PublicKey) throws {
    let extracted = extractSignedAppcast(data)
    guard let edSig = extracted.edSignature, let expectedLength = extracted.length else {
        throw CLIError.message("Appcast is missing a Sparkle `sparkle-signatures` block.")
    }
    guard UInt64(extracted.content.count) == expectedLength else {
        throw CLIError.message("Signed appcast length mismatch: header declares \(expectedLength) bytes, content is \(extracted.content.count) bytes.")
    }
    guard let sigBytes = Data(base64Encoded: edSig), sigBytes.count == 64 else {
        throw CLIError.message("Signed appcast `edSignature` is not a valid 64-byte Base64 Ed25519 signature.")
    }
    guard publicKey.isValidSignature(sigBytes, for: extracted.content) else {
        throw CLIError.message("Appcast Ed25519 feed signature verification FAILED.")
    }
}

func isAllowedGitHubReleaseURL(_ raw: String, requiredPathPrefix: String) -> Bool {
    guard !raw.isEmpty,
          !raw.contains("\\"),
          raw.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }),
          let url = URL(string: raw),
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          url.scheme?.lowercased() == "https",
          components.scheme?.lowercased() == "https",
          url.user == nil, url.password == nil,
          components.user == nil, components.password == nil,
          (url.port ?? components.port ?? 443) == 443,
          url.host?.lowercased() == "github.com",
          components.host?.lowercased() == "github.com" else {
        return false
    }
    let decodedPath = components.path.removingPercentEncoding ?? components.path
    if decodedPath.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
        return false
    }
    return components.path.lowercased().hasPrefix(requiredPathPrefix.lowercased())
}

func validateMergedAppcastItem(_ element: XMLElement) throws {
    let children = element.children?.compactMap { $0 as? XMLElement } ?? []
    let expectedDownloadPrefix = "/tixtixtixtix/weather-wallpaper/releases/download/"
    let expectedReleasesPrefix = "/tixtixtixtix/weather-wallpaper/releases/"

    for child in children {
        let name = child.name ?? ""
        let local = child.localName ?? ""
        if name == "link" || local == "link" {
            throw CLIError.message("Refusing to merge appcast item containing a <link> (infoURL) element.")
        }
        if name == "sparkle:releaseNotesLink" || local == "releaseNotesLink" {
            throw CLIError.message("Refusing to merge appcast item containing a <sparkle:releaseNotesLink> element.")
        }
        if name == "sparkle:fullReleaseNotesLink" || local == "fullReleaseNotesLink" {
            let linkText = (child.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard isAllowedGitHubReleaseURL(linkText, requiredPathPrefix: expectedReleasesPrefix) else {
                throw CLIError.message("Refusing to merge appcast item with disallowed fullReleaseNotesLink: \(linkText)")
            }
        }
    }

    guard let enclosure = children.first(where: { $0.name == "enclosure" || $0.localName == "enclosure" }) else {
        throw CLIError.message("Refusing to merge appcast item missing an <enclosure> element.")
    }
    guard let urlString = enclosure.attribute(forName: "url")?.stringValue,
          isAllowedGitHubReleaseURL(urlString, requiredPathPrefix: expectedDownloadPrefix) else {
        throw CLIError.message("Refusing to merge appcast item with disallowed enclosure URL.")
    }
    let edSigAttr = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue
        ?? enclosure.attributes?.first(where: { $0.localName == "edSignature" })?.stringValue
    guard let edSig = edSigAttr,
          let sigBytes = Data(base64Encoded: edSig.trimmingCharacters(in: .whitespacesAndNewlines)),
          sigBytes.count == 64 else {
        throw CLIError.message("Refusing to merge appcast item missing a valid 64-byte Base64 sparkle:edSignature.")
    }
}

/// Loads existing `<item>...</item>` XML fragments from an existing signed appcast
/// (verifying its Ed25519 signature and item URLs first, and excluding any item matching
/// `replacingBuildVersion` so re-signing a build replaces it in place).
func loadMergedItemFragments(
    from path: String,
    replacingBuildVersion: String,
    verifyingWith publicKey: Curve25519.Signing.PublicKey
) throws -> [String] {
    let resolved = expandTilde(path)
    guard FileManager.default.fileExists(atPath: resolved) else {
        return []
    }
    let rawData = try Data(contentsOf: URL(fileURLWithPath: resolved))
    try verifySignedAppcast(rawData, publicKey: publicKey)
    let (unsignedContent, _, _) = extractSignedAppcast(rawData)
    let document = try XMLDocument(data: unsignedContent, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
    let items = try document.nodes(forXPath: "/rss/channel/item")

    var kept: [String] = []
    for node in items {
        guard let element = node as? XMLElement else { continue }
        let versionNodes = element.children?.compactMap { child -> XMLElement? in
            guard let el = child as? XMLElement else { return nil }
            return (el.localName == "version" || el.name == "sparkle:version") ? el : nil
        } ?? []
        if let existingBuild = versionNodes.first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           existingBuild == replacingBuildVersion {
            continue
        }
        try validateMergedAppcastItem(element)
        // Normalize indentation cleanly inside `<channel>`.
        let rawXML = element.xmlString(options: [.nodePreserveWhitespace])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = rawXML.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let indented = lines.enumerated().map { index, line -> String in
            if index == 0 {
                return "    " + line.trimmingCharacters(in: .whitespaces)
            }
            return line
        }.joined(separator: "\n")
        kept.append(indented)
    }
    return kept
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
          swift Scripts/sign-release.swift appcast <archive.zip> --short-version <X.Y.Z> --build <N> [--min-os <14.0>] [--channel <beta>] [--tag <vX.Y.Z>] [--notes <markdown>] [--notes-file <path>] [--merge <existing-appcast.xml>] [--key-path <path>] [--verify-public-key <base64>] --output <appcast.xml>
          swift Scripts/sign-release.swift verify-appcast <appcast.xml> --public-key <base64>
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

        let publicKey = try decodePublicKey(pubB64)
        let archiveBytes = try Data(contentsOf: URL(fileURLWithPath: archivePath), options: .mappedIfSafe)
        let sigRaw = try decodeSignature(Data(contentsOf: URL(fileURLWithPath: sigPath)))

        guard publicKey.isValidSignature(sigRaw, for: archiveBytes) else {
            throw CLIError.message("Signature verification FAILED for \(archivePath)")
        }
        print("OK: valid Ed25519 signature for \(archivePath) (SHA-256: \(sha256Hex(of: archiveBytes)))")

    case "verify-appcast":
        guard let pubB64 = try parseOption("--public-key", from: &args),
              args.count == 1 else {
            throw CLIError.usage("Usage: verify-appcast <appcast.xml> --public-key <base64>")
        }
        let appcastPath = expandTilde(args[0])
        let publicKey = try decodePublicKey(pubB64)
        let data = try Data(contentsOf: URL(fileURLWithPath: appcastPath))
        try verifySignedAppcast(data, publicKey: publicKey)
        print("OK: valid Sparkle signed appcast at \(appcastPath)")

    case "appcast":
        let keyPath = try parseOption("--key-path", from: &args) ?? defaultKeyPath()
        guard let shortVersion = try parseOption("--short-version", from: &args),
              let buildVersion = try parseOption("--build", from: &args),
              let outputPath = try parseOption("--output", from: &args) else {
            throw CLIError.usage("Usage: appcast <archive.zip> --short-version <X.Y.Z> --build <N> [--min-os <14.0>] [--channel <beta>] [--tag <vX.Y.Z>] [--notes <markdown>] [--notes-file <path>] [--merge <existing-appcast.xml>] [--key-path <path>] [--verify-public-key <base64>] --output <appcast.xml>")
        }
        let minOS = try parseOption("--min-os", from: &args) ?? "14.0"
        let channel = try parseOption("--channel", from: &args)
        let explicitTag = try parseOption("--tag", from: &args)
        let inlineNotes = try parseOption("--notes", from: &args)
        let notesFile = try parseOption("--notes-file", from: &args)
        let mergePath = try parseOption("--merge", from: &args)
        let explicitPubKey = try parseOption("--verify-public-key", from: &args)
        guard args.count == 1 else {
            throw CLIError.usage("Usage: appcast <archive.zip> --short-version <X.Y.Z> --build <N> --output <appcast.xml>")
        }

        let notesText: String?
        if let inlineNotes {
            notesText = inlineNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let notesFile {
            notesText = try String(contentsOfFile: expandTilde(notesFile), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            notesText = nil
        }

        let archivePath = expandTilde(args[0])
        let archiveURL = URL(fileURLWithPath: archivePath)
        let archiveName = archiveURL.lastPathComponent
        let tag = explicitTag ?? "v\(shortVersion)"

        let key = try loadPrivateKey(from: keyPath)
        let archiveBytes = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
        let archiveSignature = try key.signature(for: archiveBytes)
        let edSignature = archiveSignature.base64EncodedString()

        let expectedPublicKey = try explicitPubKey.map(decodePublicKey)
        if let expectedPublicKey, !expectedPublicKey.isValidSignature(archiveSignature, for: archiveBytes) {
            throw CLIError.message("Generated EdDSA archive signature does not match SUPublicEDKey.")
        }

        let downloadURL = "https://github.com/tixtixtixtix/weather-wallpaper/releases/download/\(tag)/\(archiveName)"
        let fullNotesURL = "https://github.com/tixtixtixtix/weather-wallpaper/releases/tag/\(tag)"
        let channelLine = channel.map { "      <sparkle:channel>\(xmlEscaped($0))</sparkle:channel>\n" } ?? ""
        let descriptionLine: String
        if let notesText, !notesText.isEmpty {
            descriptionLine = "      <description sparkle:format=\"markdown\">\(xmlEscaped(notesText))</description>\n"
        } else {
            descriptionLine = ""
        }

        let newItem = """
            <item>
              <title>Version \(xmlEscaped(shortVersion))</title>
              <pubDate>\(xmlEscaped(rfc2822Date()))</pubDate>
              <sparkle:version>\(xmlEscaped(buildVersion))</sparkle:version>
              <sparkle:shortVersionString>\(xmlEscaped(shortVersion))</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>\(xmlEscaped(minOS))</sparkle:minimumSystemVersion>
        \(channelLine)\(descriptionLine)      <sparkle:fullReleaseNotesLink>\(xmlEscaped(fullNotesURL))</sparkle:fullReleaseNotesLink>
              <enclosure url="\(xmlEscaped(downloadURL))" length="\(archiveBytes.count)" type="application/octet-stream" sparkle:edSignature="\(xmlEscaped(edSignature))" />
            </item>
        """

        var allItems = [newItem]
        if let mergePath {
            let previous = try loadMergedItemFragments(
                from: mergePath,
                replacingBuildVersion: buildVersion,
                verifyingWith: expectedPublicKey ?? key.publicKey
            )
            allItems.append(contentsOf: previous)
        }
        if allItems.count > maxRetainedAppcastItems {
            allItems = Array(allItems.prefix(maxRetainedAppcastItems))
        }

        let unsignedXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <!-- sparkle-sign-warning:
        IMPORTANT: This file was signed by Sparkle EdDSA. Any modifications require re-signing with Scripts/sign-release.swift or Sparkle's sign_update/generate_appcast.
        -->
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel>
            <title>Weather Wallpaper Updates</title>
            <link>https://github.com/tixtixtixtix/weather-wallpaper/releases</link>
            <description>Signed software updates for Weather Wallpaper.</description>
            <language>en</language>
        \(allItems.joined(separator: "\n"))
          </channel>
        </rss>

        """

        let unsignedData = Data(unsignedXML.utf8)
        let signedData = try signAppcastContent(unsignedData, with: key)
        try verifySignedAppcast(signedData, publicKey: expectedPublicKey ?? key.publicKey)

        try signedData.write(to: URL(fileURLWithPath: expandTilde(outputPath)), options: .atomic)
        print("Signed appcast written: \(expandTilde(outputPath)) (\(allItems.count) item(s))")
        print("Archive:                \(archiveName) (\(archiveBytes.count) bytes)")
        print("EdDSA Signature:        \(edSignature)")
        print("SHA-256:                \(sha256Hex(of: archiveBytes))")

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
