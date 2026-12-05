import Foundation

/// Converts untrusted remote release notes into safe structured plain text / restricted inline Markdown.
///
/// Security guarantees:
/// - Never invokes HTML parsers, `NSAttributedString(html:)`, or web views.
/// - Strips `<script>`/`<style>` blocks, raw HTML tags/comments, ASCII control characters,
///   and Unicode BiDi override characters (Trojan Source defense).
/// - Bounds output size to prevent UI DoS from oversized payloads.
/// - Allows inline Markdown formatting while stripping any link whose scheme is not strictly `https`
///   without credentials.
enum ReleaseNotesSanitizer {
    enum Block: Equatable, Identifiable, Sendable {
        case heading(level: Int, text: String)
        case bullet(text: String)
        case paragraph(text: String)
        case codeBlock(text: String)

        var id: String {
            switch self {
            case let .heading(level, text): "h\(level):\(text)"
            case let .bullet(text): "b:\(text)"
            case let .paragraph(text): "p:\(text)"
            case let .codeBlock(text): "c:\(text)"
            }
        }
    }

    static func sanitizeRawText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let normalizedLineEndings = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let bounded: String
        if normalizedLineEndings.count > UpdatePolicy.maxReleaseNotesCharacters {
            bounded = String(normalizedLineEndings.prefix(UpdatePolicy.maxReleaseNotesCharacters))
                + "\n\n(Release notes truncated — view full notes on GitHub.)"
        } else {
            bounded = normalizedLineEndings
        }

        let withoutDangerousBlocks = stripTagBlock(named: "script", from: stripTagBlock(named: "style", from: bounded))
        let withoutComments = stripHTMLComments(from: withoutDangerousBlocks)
        let withoutHTMLTags = stripHTMLTags(from: withoutComments)
        let decodedEntities = decodeBasicEntities(in: withoutHTMLTags)
        return stripControlAndBidiCharacters(from: decodedEntities)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseBlocks(from raw: String) -> [Block] {
        let sanitized = sanitizeRawText(raw)
        guard !sanitized.isEmpty else { return [] }

        let lines = sanitized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [Block] = []
        var paragraphBuffer: [String] = []
        var codeBuffer: [String] = []
        var inCodeFence = false

        func flushParagraph() {
            let joined = paragraphBuffer
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !joined.isEmpty {
                blocks.append(.paragraph(text: joined))
            }
            paragraphBuffer.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    let codeText = codeBuffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !codeText.isEmpty {
                        blocks.append(.codeBlock(text: codeText))
                    }
                    codeBuffer.removeAll(keepingCapacity: true)
                    inCodeFence = false
                } else {
                    flushParagraph()
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeBuffer.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                continue
            }

            if let bullet = parseBullet(trimmed) {
                flushParagraph()
                blocks.append(.bullet(text: bullet))
                continue
            }

            paragraphBuffer.append(trimmed)
        }

        if inCodeFence {
            let codeText = codeBuffer.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !codeText.isEmpty {
                blocks.append(.codeBlock(text: codeText))
            }
        } else {
            flushParagraph()
        }

        return blocks
    }

    /// Parses safe inline Markdown into an `AttributedString` with dangerous link schemes removed.
    static func safeInlineAttributedString(from sanitizedText: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var attributed = try? AttributedString(markdown: sanitizedText, options: options) else {
            return AttributedString(sanitizedText)
        }
        // Scrub any link whose URL is not strictly HTTPS with a valid host and no credentials.
        for run in attributed.runs {
            if let link = run.link {
                let isSafe = link.scheme?.lowercased() == "https" &&
                    link.host?.isEmpty == false &&
                    link.user == nil &&
                    link.password == nil
                if !isSafe {
                    attributed[run.range].link = nil
                }
            }
        }
        return attributed
    }

    private static func parseHeading(_ line: String) -> Block? {
        var hashes = 0
        for ch in line {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return .heading(level: hashes, text: title)
    }

    private static func parseBullet(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
            let text = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
        return nil
    }

    private static let scriptTagRegex = try! NSRegularExpression(pattern: "(?is)<script\\b[^>]*>.*?</script>")
    private static let styleTagRegex = try! NSRegularExpression(pattern: "(?is)<style\\b[^>]*>.*?</style>")
    private static let htmlCommentRegex = try! NSRegularExpression(pattern: "(?s)<!--.*?-->")
    // Only strip tag-like tokens starting with a letter or `/` so comparisons like `a < b` survive.
    private static let htmlTagRegex = try! NSRegularExpression(pattern: "</?[A-Za-z][A-Za-z0-9:-]*(?:\\s+[^<>]*)?/?>")

    private static func stripTagBlock(named tag: String, from input: String) -> String {
        let regex: NSRegularExpression
        switch tag {
        case "script": regex = scriptTagRegex
        case "style": regex = styleTagRegex
        default:
            let pattern = "(?is)<\(tag)\\b[^>]*>.*?</\(tag)>"
            guard let compiled = try? NSRegularExpression(pattern: pattern) else { return input }
            regex = compiled
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    private static func stripHTMLComments(from input: String) -> String {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return htmlCommentRegex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    private static func stripHTMLTags(from input: String) -> String {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return htmlTagRegex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    private static func decodeBasicEntities(in input: String) -> String {
        input
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    private static func stripControlAndBidiCharacters(from input: String) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            let v = scalar.value
            // Keep newline and tab; drop all other C0/C1 control chars and BiDi override/isolate controls.
            if v == 0x0A || v == 0x09 {
                result.append(scalar)
            } else if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
                continue
            } else if (v >= 0x202A && v <= 0x202E) ||
                (v >= 0x2066 && v <= 0x2069) ||
                v == 0x200E || v == 0x200F || v == 0x061C {
                continue
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }
}
