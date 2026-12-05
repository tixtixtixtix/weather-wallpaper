import Foundation

/// Strict Semantic Versioning 2.0.0 parser and comparator.
///
/// Accepts an optional single leading `"v"` for GitHub release tags (e.g. `v1.2.3`, `1.2.3-beta.1`),
/// enforces exact `MAJOR.MINOR.PATCH` core tuples with no leading zeros, validates prerelease
/// and build metadata tokens per SemVer 2.0.0, and ignores build metadata in precedence comparisons.
struct SemanticVersion: Equatable, Hashable, Comparable, Sendable, CustomStringConvertible {
    enum PrereleaseIdentifier: Equatable, Hashable, Comparable, Sendable, CustomStringConvertible {
        case numeric(UInt64)
        case alphanumeric(String)

        var description: String {
            switch self {
            case let .numeric(value): String(value)
            case let .alphanumeric(text): text
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.numeric(a), .numeric(b)):
                return a < b
            case (.numeric, .alphanumeric):
                // SemVer 2.0.0 §11.4.3: Numeric identifiers always have lower precedence than non-numeric.
                return true
            case (.alphanumeric, .numeric):
                return false
            case let (.alphanumeric(a), .alphanumeric(b)):
                // SemVer 2.0.0 §11.4.2: Compare lexically in ASCII sort order.
                return a.utf8.lexicographicallyPrecedes(b.utf8)
            }
        }
    }

    let major: UInt64
    let minor: UInt64
    let patch: UInt64
    let prerelease: [PrereleaseIdentifier]
    let buildMetadata: [String]

    var isPrerelease: Bool { !prerelease.isEmpty }

    /// Canonical version string without leading `v` and without build metadata (used for identity & skip tracking).
    var canonicalString: String {
        let core = "\(major).\(minor).\(patch)"
        if prerelease.isEmpty { return core }
        return "\(core)-\(prerelease.map(\.description).joined(separator: "."))"
    }

    var description: String {
        let base = canonicalString
        if buildMetadata.isEmpty { return base }
        return "\(base)+\(buildMetadata.joined(separator: "."))"
    }

    /// Parses a strict SemVer 2.0.0 string. Set `allowLeadingV` to `true` for Git tags (`v1.2.3`)
    /// or `false` for strict bundle `CFBundleShortVersionString` values (`1.2.3`).
    init?(parsing raw: String, allowLeadingV: Bool = true) {
        guard !raw.isEmpty, raw.count <= 128 else { return nil }
        // Reject any leading/trailing whitespace or non-ASCII characters.
        guard raw.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }) else { return nil }

        var slice = Substring(raw)
        if allowLeadingV, slice.first == "v" {
            slice = slice.dropFirst()
        }
        guard !slice.isEmpty else { return nil }

        // Split optional +buildMetadata (at most one '+').
        let beforeBuild: Substring
        let buildTokens: [String]
        if let plusIndex = slice.firstIndex(of: "+") {
            beforeBuild = slice[..<plusIndex]
            let buildPart = slice[slice.index(after: plusIndex)...]
            guard !buildPart.isEmpty, !buildPart.contains("+") else { return nil }
            let parts = buildPart.split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty else { return nil }
            for token in parts {
                guard Self.isValidIdentifierToken(token) else { return nil }
            }
            buildTokens = parts.map(String.init)
        } else {
            beforeBuild = slice
            buildTokens = []
        }

        // Split optional -prerelease (first '-' separates core from prerelease).
        let corePart: Substring
        let prereleaseTokens: [PrereleaseIdentifier]
        if let hyphenIndex = beforeBuild.firstIndex(of: "-") {
            corePart = beforeBuild[..<hyphenIndex]
            let prePart = beforeBuild[beforeBuild.index(after: hyphenIndex)...]
            guard !prePart.isEmpty else { return nil }
            let parts = prePart.split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty else { return nil }
            var parsed: [PrereleaseIdentifier] = []
            parsed.reserveCapacity(parts.count)
            for token in parts {
                guard Self.isValidIdentifierToken(token) else { return nil }
                if token.utf8.allSatisfy(Self.isASCIIDigit) {
                    // SemVer 2.0.0 §9: Numeric prerelease identifiers MUST NOT include leading zeros.
                    guard token.count == 1 || token.first != "0",
                          let number = UInt64(token) else { return nil }
                    parsed.append(.numeric(number))
                } else {
                    parsed.append(.alphanumeric(String(token)))
                }
            }
            prereleaseTokens = parsed
        } else {
            corePart = beforeBuild
            prereleaseTokens = []
        }

        // Core must be strictly MAJOR.MINOR.PATCH.
        let coreParts = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard coreParts.count == 3,
              let major = Self.parseCoreNumber(coreParts[0]),
              let minor = Self.parseCoreNumber(coreParts[1]),
              let patch = Self.parseCoreNumber(coreParts[2]) else {
            return nil
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prereleaseTokens
        self.buildMetadata = buildTokens
    }

    init(
        major: UInt64,
        minor: UInt64,
        patch: UInt64,
        prerelease: [PrereleaseIdentifier] = [],
        buildMetadata: [String] = []
    ) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
        self.buildMetadata = buildMetadata
    }

    // SemVer 2.0.0 §10: Build metadata MUST be ignored when determining version precedence.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.major == rhs.major &&
            lhs.minor == rhs.minor &&
            lhs.patch == rhs.patch &&
            lhs.prerelease == rhs.prerelease
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(major)
        hasher.combine(minor)
        hasher.combine(patch)
        hasher.combine(prerelease)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // SemVer 2.0.0 §11.3: Normal version has higher precedence than a pre-release version.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
            return a < b
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func parseCoreNumber(_ token: Substring) -> UInt64? {
        guard !token.isEmpty,
              token.utf8.allSatisfy(isASCIIDigit),
              token.count == 1 || token.first != "0" else {
            return nil
        }
        return UInt64(token)
    }

    private static func isValidIdentifierToken(_ token: Substring) -> Bool {
        !token.isEmpty && token.utf8.allSatisfy { byte in
            isASCIIDigit(byte) ||
                (byte >= 0x41 && byte <= 0x5A) || // A-Z
                (byte >= 0x61 && byte <= 0x7A) || // a-z
                byte == 0x2D                      // -
        }
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }
}
