import AppKit
import SwiftUI

struct SoftwareUpdateView: View {
    let model: AppModel
    let updater: UpdateManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            content
        }
        .padding(24)
        .frame(width: 500)
        .background(UpdateWindowBridge())
    }

    @ViewBuilder
    private var content: some View {
        switch updater.phase {
        case .idle, .checking:
            checkingView
        case let .upToDate(checkedAt):
            upToDateView(checkedAt: checkedAt)
        case let .updateAvailable(update, wasSkipped):
            availableView(update: update, wasSkipped: wasSkipped)
        case let .downloading(update, received, total):
            progressView(
                update: update,
                headline: "Downloading Weather Wallpaper \(update.version.canonicalString)…",
                detail: downloadProgressDescription(received: received, total: total),
                fraction: downloadFraction(received: received, total: total),
                canCancel: true
            )
        case let .verifying(update):
            progressView(
                update: update,
                headline: "Verifying Update Integrity…",
                detail: "Checking SHA-256 digest, cryptographic signature, and bundle version.",
                fraction: nil,
                canCancel: true
            )
        case let .extracting(update):
            progressView(
                update: update,
                headline: "Unpacking Update Safely…",
                detail: "Extracting into an isolated staging directory.",
                fraction: nil,
                canCancel: true
            )
        case let .installing(update):
            progressView(
                update: update,
                headline: "Installing & Relaunching…",
                detail: "Swapping app bundle atomically and reopening Weather Wallpaper.",
                fraction: nil,
                canCancel: false
            )
        case let .failed(info):
            failedView(info: info)
        }
    }

    // MARK: - Phase Views

    private var checkingView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                AppIconPreviewImage(key: model.activeAppIconKey, size: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.black.opacity(0.001))
                            .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Text("Checking for Updates…")
                        .font(.title3.bold())
                    Text("Contacting GitHub Releases for \(UpdatePolicy.owner)/\(UpdatePolicy.repository)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            ProgressView()
                .progressViewStyle(.linear)

            HStack {
                Spacer()
                Button("Cancel") {
                    updater.cancelActiveOperation()
                    dismiss()
                }
                .pillButton()
            }
        }
    }

    private func upToDateView(checkedAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                AppIconPreviewImage(key: model.activeAppIconKey, size: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.black.opacity(0.001))
                            .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Label("You’re Up to Date", systemImage: "checkmark.circle.fill")
                        .font(.title3.bold())
                        .symbolRenderingMode(.hierarchical)
                    Text("Weather Wallpaper \(updater.currentVersionDisplay) is currently the newest version available.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Last checked \(checkedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }

            HStack {
                Button("Releases on GitHub") {
                    updater.openReleasesPageInBrowser()
                }
                .pillButton()
                Spacer()
                Button("Check Again") {
                    updater.checkForUpdatesManually()
                }
                .pillButton()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .pillButton()
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func availableView(update: AvailableUpdate, wasSkipped: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                AppIconPreviewImage(key: model.activeAppIconKey, size: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.black.opacity(0.001))
                            .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                    )
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Update Available")
                            .font(.title3.bold())
                        if update.isPrerelease {
                            badge("Prerelease", tint: .orange)
                        }
                        if wasSkipped {
                            badge("Skipped", tint: .secondary)
                        }
                    }

                    Text("Version \(updater.currentVersionDisplay) → \(update.version.canonicalString)")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()

                    HStack(spacing: 8) {
                        Text(ByteCountFormatter.string(fromByteCount: update.archiveAsset.size, countStyle: .file))
                        if let published = update.publishedAt {
                            Text("·")
                            Text(published.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Release Notes")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                ReleaseNotesView(rawNotes: update.releaseNotes)
                    .frame(minHeight: 140, maxHeight: 240)
            }

            HStack(spacing: 10) {
                Button("Skip This Version") {
                    updater.skipCurrentUpdate()
                    dismiss()
                }
                .pillButton()

                Spacer()

                Button("Later") {
                    dismiss()
                }
                .pillButton()

                Button("Install & Relaunch") {
                    updater.installAndRelaunch()
                }
                .buttonStyle(.borderedProminent)
                .pillButton()
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func progressView(
        update: AvailableUpdate,
        headline: String,
        detail: String,
        fraction: Double?,
        canCancel: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                AppIconPreviewImage(key: model.activeAppIconKey, size: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.black.opacity(0.001))
                            .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline)
                        .font(.title3.bold())
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }

            if let fraction {
                ProgressView(value: fraction, total: 1.0)
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }

            HStack {
                Text("Version \(update.version.canonicalString)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer()
                Button("Cancel") {
                    updater.cancelActiveOperation()
                }
                .pillButton()
                .disabled(!canCancel)
            }
        }
    }

    private func failedView(info: UpdateFailureInfo) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(.orange)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 6) {
                    Text(info.title)
                        .font(.title3.bold())
                    Text(info.message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Button("Open Releases Page") {
                    updater.openReleasesPageInBrowser(url: info.releasesURL)
                }
                .buttonStyle(.borderedProminent)
                .pillButton()

                Spacer()

                if info.canRetry {
                    Button("Try Again") {
                        updater.checkForUpdatesManually()
                    }
                    .pillButton()
                }

                Button("Close") { dismiss() }
                    .pillButton()
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }

    private func downloadFraction(received: Int64, total: Int64?) -> Double? {
        guard let total, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(received) / Double(total)))
    }

    private func downloadProgressDescription(received: Int64, total: Int64?) -> String {
        let receivedText = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if let total, total > 0 {
            let totalText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(receivedText) of \(totalText)"
        }
        return receivedText
    }
}

/// Safely renders sanitized Markdown / plain text release notes using native SwiftUI `Text`.
/// Never parses or displays raw HTML, and never executes scripts.
struct ReleaseNotesView: View {
    private enum RenderedBlock: Identifiable {
        case heading(id: Int, level: Int, text: AttributedString)
        case bullet(id: Int, text: AttributedString)
        case paragraph(id: Int, text: AttributedString)
        case codeBlock(id: Int, text: String)

        var id: Int {
            switch self {
            case let .heading(id, _, _), let .bullet(id, _), let .paragraph(id, _), let .codeBlock(id, _):
                id
            }
        }
    }

    @MainActor
    private static var renderedCache: [String: [RenderedBlock]] = [:]

    let rawNotes: String

    @MainActor
    private var renderedBlocks: [RenderedBlock] {
        if let cached = Self.renderedCache[rawNotes] {
            return cached
        }
        let parsed = ReleaseNotesSanitizer.parseBlocks(from: rawNotes).enumerated().map { offset, block -> RenderedBlock in
            switch block {
            case let .heading(level, text):
                return .heading(id: offset, level: level, text: ReleaseNotesSanitizer.safeInlineAttributedString(from: text))
            case let .bullet(text):
                return .bullet(id: offset, text: ReleaseNotesSanitizer.safeInlineAttributedString(from: text))
            case let .paragraph(text):
                return .paragraph(id: offset, text: ReleaseNotesSanitizer.safeInlineAttributedString(from: text))
            case let .codeBlock(text):
                return .codeBlock(id: offset, text: text)
            }
        }
        if Self.renderedCache.count >= 4 {
            Self.renderedCache.removeAll(keepingCapacity: true)
        }
        Self.renderedCache[rawNotes] = parsed
        return parsed
    }

    var body: some View {
        let blocks = renderedBlocks
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if blocks.isEmpty {
                    Text("No release notes were provided for this version.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(blocks) { block in
                        blockView(block)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .textSelection(.enabled)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func blockView(_ block: RenderedBlock) -> some View {
        switch block {
        case let .heading(_, level, attributed):
            Text(attributed)
                .font(level <= 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, 2)
        case let .bullet(_, attributed):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                    .foregroundStyle(.secondary)
                Text(attributed)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case let .paragraph(_, attributed):
            Text(attributed)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        case let .codeBlock(_, text):
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}
