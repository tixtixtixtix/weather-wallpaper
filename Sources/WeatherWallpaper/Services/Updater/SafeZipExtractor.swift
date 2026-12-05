import Compression
import Darwin
import Foundation

/// Pure-Swift + Apple `Compression` safe ZIP unpacker for macOS `.app` update archives.
///
/// Security guarantees:
/// - Zero external processes or shell commands.
/// - Parses and validates the entire Central Directory before writing any bytes to disk.
/// - Blocks Zip Slip (`..`, `.`, absolute paths, backslashes, NUL bytes).
/// - Blocks malicious symlinks (absolute targets, escaping relative targets, symlink-ancestor
///   directory writes, top-level symlinks, symlink cycles, and multi-hop escapes).
/// - Blocks Zip Bombs (entry count cap, declared size cap, AND actual decompressed byte cap).
/// - Blocks local-vs-central filename spoofing, special files (FIFOs/devices/sockets),
///   setuid/setgid/world-writable bits, and case-insensitive APFS path collisions.
/// - Verifies CRC-32 and exact uncompressed size on every entry.
enum SafeZipExtractor {
    private struct CentralDirectoryEntry {
        enum Kind {
            case directory
            case regularFile(executable: Bool)
            case symlink
        }

        let rawPathBytes: Data
        let normalizedComponents: [String]
        let normalizedPath: String
        let lowercasedPath: String
        let kind: Kind
        let compressionMethod: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    /// Safely extracts a single `.app` bundle from `archiveURL` into `destinationDirectory`
    /// (which must already be a `0700` owner-only staging directory) and returns the extracted `.app` URL.
    static func extractAppBundle(
        from archiveURL: URL,
        into destinationDirectory: URL,
        maxEntries: Int = UpdatePolicy.maxArchiveEntries,
        maxUncompressedBytes: UInt64 = UpdatePolicy.maxUncompressedBytes,
        maxArchiveBytes: Int64 = UpdatePolicy.maxArchiveBytes
    ) throws -> URL {
        // Verify destination directory is a real directory owned by us (never a symlink).
        try verifyRealDirectory(at: destinationDirectory)

        // Read archive from an O_NOFOLLOW regular file descriptor to avoid symlink attacks.
        let archiveData = try readRegularArchiveData(at: archiveURL, maxBytes: maxArchiveBytes)

        // 1. Locate and parse End of Central Directory (including ZIP64).
        let eocd = try parseEndOfCentralDirectory(in: archiveData)
        guard eocd.entryCount > 0 else {
            throw UpdateError.invalidArchive("archive contains no entries")
        }
        guard eocd.entryCount <= UInt64(maxEntries) else {
            throw UpdateError.archiveSecurityViolation("archive exceeds maximum entry limit (\(maxEntries))")
        }

        // 2. Parse and validate ALL Central Directory headers before touching disk.
        let entries = try parseCentralDirectory(
            in: archiveData,
            offset: eocd.centralDirectoryOffset,
            size: eocd.centralDirectorySize,
            expectedCount: Int(eocd.entryCount),
            maxUncompressedBytes: maxUncompressedBytes
        )

        // 3. Enforce single top-level `.app` directory, symlink-ancestor safety, and no path collisions.
        let topLevelAppName = try validateDirectoryStructure(entries: entries)

        // 4. Separate entries by type so directories are created first, regular files second,
        //    and verified internal symlinks LAST (no write can ever traverse a symlink).
        let directoryEntries = entries.filter {
            if case .directory = $0.kind { return true }
            return false
        }
        let fileEntries = entries.filter {
            if case .regularFile = $0.kind { return true }
            return false
        }
        let symlinkEntries = entries.filter {
            if case .symlink = $0.kind { return true }
            return false
        }

        var remainingBudget = maxUncompressedBytes

        // 5. Create directories (ensuring top-level .app exists even if ZIP omitted explicit dir entries).
        try ensureSafeDirectory(
            components: [topLevelAppName],
            under: destinationDirectory
        )
        for entry in directoryEntries {
            guard entry.uncompressedSize == 0 else {
                throw UpdateError.archiveSecurityViolation("directory entry has non-zero payload (\(entry.normalizedPath))")
            }
            _ = try extractEntryPayload(entry, from: archiveData, remainingBudget: &remainingBudget)
            try ensureSafeDirectory(components: entry.normalizedComponents, under: destinationDirectory)
        }

        // 6. Extract regular files atomically with O_CREAT | O_EXCL | O_NOFOLLOW.
        for entry in fileEntries {
            guard case let .regularFile(executable) = entry.kind else { continue }
            let payload = try extractEntryPayload(entry, from: archiveData, remainingBudget: &remainingBudget)
            let parentComponents = Array(entry.normalizedComponents.dropLast())
            try ensureSafeDirectory(components: parentComponents, under: destinationDirectory)

            let targetURL = entry.normalizedComponents.reduce(destinationDirectory) {
                $0.appendingPathComponent($1, isDirectory: false)
            }
            let mode: mode_t = executable ? 0o755 : 0o644
            try writeNewRegularFile(payload, to: targetURL, mode: mode)
        }

        // 7. Validate and create internal symlinks strictly inside the .app bundle.
        var createdSymlinks: [(components: [String], target: String)] = []
        for entry in symlinkEntries {
            let payload = try extractEntryPayload(entry, from: archiveData, remainingBudget: &remainingBudget)
            guard payload.count > 0, payload.count <= 1024,
                  let target = String(data: payload, encoding: .utf8),
                  !target.contains("\0"),
                  !target.contains("\\") else {
                throw UpdateError.archiveSecurityViolation("invalid symlink target in \(entry.normalizedPath)")
            }
            // Reject absolute symlink targets unconditionally.
            guard !target.hasPrefix("/") else {
                throw UpdateError.archiveSecurityViolation("absolute symlink target disallowed (\(entry.normalizedPath))")
            }

            let resolvedComponents = try resolveRelativeTarget(
                target,
                fromLinkAt: entry.normalizedComponents,
                requiredTopLevelRoot: topLevelAppName
            )
            _ = resolvedComponents

            let parentComponents = Array(entry.normalizedComponents.dropLast())
            try ensureSafeDirectory(components: parentComponents, under: destinationDirectory)
            let linkURL = entry.normalizedComponents.reduce(destinationDirectory) {
                $0.appendingPathComponent($1, isDirectory: false)
            }

            var st = stat()
            if lstat(linkURL.path, &st) == 0 {
                throw UpdateError.archiveSecurityViolation("symlink path collision at \(entry.normalizedPath)")
            }
            guard symlink(target, linkURL.path) == 0 else {
                throw UpdateError.stagingFailure("failed creating internal symlink \(entry.normalizedPath)")
            }
            createdSymlinks.append((entry.normalizedComponents, target))
        }

        // 8. Multi-hop symlink chain check: verify no chain of symlinks escapes the `.app` root or loops.
        try verifyMultiHopSymlinks(
            createdSymlinks,
            rootAppName: topLevelAppName,
            destinationDirectory: destinationDirectory
        )

        let extractedAppURL = destinationDirectory.appendingPathComponent(topLevelAppName, isDirectory: true)
        try verifyRealDirectory(at: extractedAppURL)
        return extractedAppURL
    }

    // MARK: - EOCD & Central Directory Parsing

    private struct EOCDInfo {
        let entryCount: UInt64
        let centralDirectorySize: UInt64
        let centralDirectoryOffset: UInt64
    }

    private static func parseEndOfCentralDirectory(in data: Data) throws -> EOCDInfo {
        let count = data.count
        guard count >= 22 else {
            throw UpdateError.invalidArchive("file is smaller than minimum ZIP header")
        }

        let maxSearch = min(count, 22 + 65_535)
        let searchStart = count - maxSearch
        var eocdOffset: Int?

        // Scan backwards for exact EOCD signature (0x06054b50) with matching comment length.
        var pos = count - 22
        while pos >= searchStart {
            if readUInt32LE(data, at: pos) == 0x0605_4b50 {
                let commentLength = Int(readUInt16LE(data, at: pos + 20))
                if pos + 22 + commentLength == count {
                    eocdOffset = pos
                    break
                }
            }
            pos -= 1
        }

        guard let offset = eocdOffset else {
            throw UpdateError.invalidArchive("missing ZIP End of Central Directory record")
        }

        let diskNumber = readUInt16LE(data, at: offset + 4)
        let cdDiskNumber = readUInt16LE(data, at: offset + 6)
        let entriesOnDisk = readUInt16LE(data, at: offset + 8)
        let totalEntries16 = readUInt16LE(data, at: offset + 10)
        let cdSize32 = readUInt32LE(data, at: offset + 12)
        let cdOffset32 = readUInt32LE(data, at: offset + 16)

        let needsZip64 = diskNumber == 0xFFFF ||
            cdDiskNumber == 0xFFFF ||
            entriesOnDisk == 0xFFFF ||
            totalEntries16 == 0xFFFF ||
            cdSize32 == 0xFFFF_FFFF ||
            cdOffset32 == 0xFFFF_FFFF

        if !needsZip64 {
            guard diskNumber == 0, cdDiskNumber == 0, entriesOnDisk == totalEntries16 else {
                throw UpdateError.invalidArchive("multi-disk ZIP archives are not supported")
            }
            let cdStart = UInt64(cdOffset32)
            let cdSize = UInt64(cdSize32)
            guard cdStart <= UInt64(offset), cdSize <= UInt64(offset) - cdStart else {
                throw UpdateError.invalidArchive("Central Directory bounds exceed archive size")
            }
            return EOCDInfo(
                entryCount: UInt64(totalEntries16),
                centralDirectorySize: cdSize,
                centralDirectoryOffset: cdStart
            )
        }

        // ZIP64 End of Central Directory Locator is 20 bytes immediately preceding EOCD.
        guard offset >= 20 else {
            throw UpdateError.invalidArchive("truncated ZIP64 EOCD locator")
        }
        let locatorOffset = offset - 20
        guard readUInt32LE(data, at: locatorOffset) == 0x0706_4b50 else {
            throw UpdateError.invalidArchive("missing ZIP64 EOCD locator signature")
        }
        let zip64EOCDOffset = readUInt64LE(data, at: locatorOffset + 8)
        let totalDisks = readUInt32LE(data, at: locatorOffset + 16)
        guard totalDisks <= 1,
              zip64EOCDOffset <= UInt64(locatorOffset),
              UInt64(locatorOffset) - zip64EOCDOffset >= 56 else {
            throw UpdateError.invalidArchive("invalid ZIP64 EOCD bounds")
        }

        let z64 = Int(zip64EOCDOffset)
        guard readUInt32LE(data, at: z64) == 0x0606_4b50 else {
            throw UpdateError.invalidArchive("missing ZIP64 EOCD signature")
        }
        let z64Disk = readUInt32LE(data, at: z64 + 16)
        let z64CDDisk = readUInt32LE(data, at: z64 + 20)
        let z64EntriesDisk = readUInt64LE(data, at: z64 + 24)
        let z64TotalEntries = readUInt64LE(data, at: z64 + 32)
        let z64CDSize = readUInt64LE(data, at: z64 + 40)
        let z64CDOffset = readUInt64LE(data, at: z64 + 48)

        guard z64Disk == 0, z64CDDisk == 0, z64EntriesDisk == z64TotalEntries else {
            throw UpdateError.invalidArchive("multi-disk ZIP64 archives are not supported")
        }
        guard z64CDOffset <= zip64EOCDOffset, z64CDSize <= zip64EOCDOffset - z64CDOffset else {
            throw UpdateError.invalidArchive("ZIP64 Central Directory bounds exceed archive size")
        }

        return EOCDInfo(
            entryCount: z64TotalEntries,
            centralDirectorySize: z64CDSize,
            centralDirectoryOffset: z64CDOffset
        )
    }

    private static func parseCentralDirectory(
        in data: Data,
        offset: UInt64,
        size: UInt64,
        expectedCount: Int,
        maxUncompressedBytes: UInt64
    ) throws -> [CentralDirectoryEntry] {
        var cursor = Int(offset)
        let end = Int(offset + size)
        var entries: [CentralDirectoryEntry] = []
        entries.reserveCapacity(expectedCount)
        var cumulativeUncompressed: UInt64 = 0

        for _ in 0..<expectedCount {
            guard cursor + 46 <= end else {
                throw UpdateError.invalidArchive("truncated Central Directory header")
            }
            guard readUInt32LE(data, at: cursor) == 0x0201_4b50 else {
                throw UpdateError.invalidArchive("invalid Central Directory entry signature")
            }

            let versionMadeBy = readUInt16LE(data, at: cursor + 4)
            let flags = readUInt16LE(data, at: cursor + 8)
            let method = readUInt16LE(data, at: cursor + 10)
            let crc32 = readUInt32LE(data, at: cursor + 16)
            var compressedSize = UInt64(readUInt32LE(data, at: cursor + 20))
            var uncompressedSize = UInt64(readUInt32LE(data, at: cursor + 24))
            let nameLen = Int(readUInt16LE(data, at: cursor + 28))
            let extraLen = Int(readUInt16LE(data, at: cursor + 30))
            let commentLen = Int(readUInt16LE(data, at: cursor + 32))
            let externalAttributes = readUInt32LE(data, at: cursor + 38)
            var localOffset = UInt64(readUInt32LE(data, at: cursor + 42))

            // Reject encrypted entries.
            if (flags & 0x0001) != 0 {
                throw UpdateError.archiveSecurityViolation("encrypted ZIP entries are not supported")
            }
            // Only allow Stored (0) and Deflate (8).
            guard method == 0 || method == 8 else {
                throw UpdateError.invalidArchive("unsupported ZIP compression method \(method)")
            }

            let headerEnd = cursor + 46 + nameLen + extraLen + commentLen
            guard headerEnd <= end else {
                throw UpdateError.invalidArchive("Central Directory variable fields out of bounds")
            }

            let nameStart = cursor + 46
            let rawNameBytes = data[nameStart..<(nameStart + nameLen)]
            let extraStart = nameStart + nameLen
            let extraSlice = data[extraStart..<(extraStart + extraLen)]

            if uncompressedSize == 0xFFFF_FFFF || compressedSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                try applyZip64ExtraField(
                    extraSlice,
                    uncompressedSize: &uncompressedSize,
                    compressedSize: &compressedSize,
                    localHeaderOffset: &localOffset
                )
            }

            cursor = headerEnd

            guard let rawName = String(data: rawNameBytes, encoding: .utf8) else {
                throw UpdateError.archiveSecurityViolation("non-UTF-8 entry name in archive")
            }

            // Validate path strictly BEFORE deciding whether to skip `__MACOSX`.
            let (components, endsWithSlash) = try validateAndSplitArchivePath(rawName)
            if components.first == "__MACOSX" {
                continue
            }

            let (newTotal, overflow) = cumulativeUncompressed.addingReportingOverflow(uncompressedSize)
            if overflow || newTotal > maxUncompressedBytes {
                throw UpdateError.archiveSecurityViolation("archive exceeds maximum uncompressed size limit")
            }
            cumulativeUncompressed = newTotal

            let kind = try classifyEntryKind(
                versionMadeBy: versionMadeBy,
                externalAttributes: externalAttributes,
                endsWithSlash: endsWithSlash,
                entryPath: rawName
            )

            if case .symlink = kind {
                if endsWithSlash || components.count < 2 {
                    throw UpdateError.archiveSecurityViolation("invalid top-level or directory symlink \(rawName)")
                }
            }

            let normalizedPath = components.joined(separator: "/")
            entries.append(CentralDirectoryEntry(
                rawPathBytes: Data(rawNameBytes),
                normalizedComponents: components,
                normalizedPath: normalizedPath,
                lowercasedPath: normalizedPath.lowercased(),
                kind: kind,
                compressionMethod: method,
                crc32: crc32,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localOffset
            ))
        }

        return entries
    }

    private static func validateAndSplitArchivePath(_ raw: String) throws -> ([String], Bool) {
        guard !raw.isEmpty else {
            throw UpdateError.archiveSecurityViolation("empty archive entry name")
        }
        guard !raw.contains("\0"), !raw.contains("\\") else {
            throw UpdateError.archiveSecurityViolation("disallowed path character in \(raw)")
        }
        guard !raw.hasPrefix("/") else {
            throw UpdateError.archiveSecurityViolation("absolute path disallowed (\(raw))")
        }
        // Reject Windows drive letters like C:...
        if raw.count >= 2, raw[raw.index(after: raw.startIndex)] == ":" {
            throw UpdateError.archiveSecurityViolation("drive-qualified path disallowed (\(raw))")
        }

        let endsWithSlash = raw.hasSuffix("/")
        let trimmed = endsWithSlash ? String(raw.dropLast()) : raw
        guard !trimmed.isEmpty else {
            throw UpdateError.archiveSecurityViolation("root slash entry disallowed")
        }

        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else {
            throw UpdateError.archiveSecurityViolation("empty path components")
        }

        for part in parts {
            guard !part.isEmpty, part != ".", part != ".." else {
                throw UpdateError.archiveSecurityViolation("path traversal segment in \(raw)")
            }
            guard part.utf8.count <= 255 else {
                throw UpdateError.archiveSecurityViolation("path segment exceeds 255 bytes")
            }
        }
        return (parts, endsWithSlash)
    }

    private static func classifyEntryKind(
        versionMadeBy: UInt16,
        externalAttributes: UInt32,
        endsWithSlash: Bool,
        entryPath: String
    ) throws -> CentralDirectoryEntry.Kind {
        let creatorOS = versionMadeBy >> 8
        let unixMode = (externalAttributes >> 16) & 0xFFFF
        let fileType = unixMode & 0o170000

        if creatorOS == 3 && fileType != 0 { // Unix attributes present
            switch fileType {
            case 0o120000: // S_IFLNK
                return .symlink
            case 0o040000: // S_IFDIR
                return .directory
            case 0o100000: // S_IFREG
                if endsWithSlash {
                    throw UpdateError.archiveSecurityViolation("regular file with trailing slash (\(entryPath))")
                }
                let isExecutable = (unixMode & 0o111) != 0
                return .regularFile(executable: isExecutable)
            default:
                // Reject FIFOs, sockets, character devices, block devices, etc.
                throw UpdateError.archiveSecurityViolation("special file type disallowed (\(entryPath))")
            }
        }

        if endsWithSlash {
            return .directory
        }
        let isExecutable = creatorOS == 3 && ((unixMode & 0o111) != 0)
        return .regularFile(executable: isExecutable)
    }

    private static func validateDirectoryStructure(entries: [CentralDirectoryEntry]) throws -> String {
        guard !entries.isEmpty else {
            throw UpdateError.extractedAppNotFound
        }

        // Detect case-insensitive path collisions (APFS/HFS+ defense) and collect symlinks.
        var seenEntries: [String: CentralDirectoryEntry.Kind] = [:]
        var symlinkPrefixes: Set<String> = []
        var topLevelNames: Set<String> = []

        for entry in entries {
            topLevelNames.insert(entry.normalizedComponents[0])
            if let existing = seenEntries[entry.lowercasedPath] {
                // Allow benign duplicate directory entries only.
                guard case .directory = existing, case .directory = entry.kind else {
                    throw UpdateError.archiveSecurityViolation("duplicate or case-colliding entry \(entry.normalizedPath)")
                }
            } else {
                seenEntries[entry.lowercasedPath] = entry.kind
            }
            if case .symlink = entry.kind {
                symlinkPrefixes.insert(entry.lowercasedPath)
            }
        }

        // Reject any entry whose ancestor path is a symlink (defeats symlink-dir traversal writes).
        for entry in entries where entry.normalizedComponents.count > 1 {
            var prefix = entry.normalizedComponents[0].lowercased()
            for index in 1..<(entry.normalizedComponents.count) {
                if symlinkPrefixes.contains(prefix) {
                    throw UpdateError.archiveSecurityViolation("entry traverses symlink directory (\(entry.normalizedPath))")
                }
                prefix += "/" + entry.normalizedComponents[index].lowercased()
            }
        }

        // Require strictly one top-level `.app` bundle directory.
        guard topLevelNames.count == 1, let appName = topLevelNames.first,
              appName.lowercased().hasSuffix(".app"),
              appName.count > 4 else {
            throw UpdateError.extractedAppNotFound
        }

        // Ensure the top-level `.app` entry itself isn't a regular file or symlink.
        if let topEntry = entries.first(where: { $0.normalizedComponents.count == 1 }) {
            guard case .directory = topEntry.kind else {
                throw UpdateError.archiveSecurityViolation("top-level .app entry is not a directory")
            }
        }

        return appName
    }

    // MARK: - Local Header Validation & Decompression

    private static func extractEntryPayload(
        _ entry: CentralDirectoryEntry,
        from archive: Data,
        remainingBudget: inout UInt64
    ) throws -> Data {
        let localOffset = Int(entry.localHeaderOffset)
        guard localOffset >= 0, localOffset + 30 <= archive.count else {
            throw UpdateError.invalidArchive("local file header out of bounds")
        }
        guard readUInt32LE(archive, at: localOffset) == 0x0403_4b50 else {
            throw UpdateError.invalidArchive("invalid local file header signature")
        }

        let localNameLen = Int(readUInt16LE(archive, at: localOffset + 26))
        let localExtraLen = Int(readUInt16LE(archive, at: localOffset + 28))
        let nameStart = localOffset + 30
        let dataStart = nameStart + localNameLen + localExtraLen
        guard dataStart <= archive.count else {
            throw UpdateError.invalidArchive("local file header variable fields out of bounds")
        }

        // Guard against local-vs-central filename spoofing.
        let localNameBytes = archive[nameStart..<(nameStart + localNameLen)]
        guard localNameBytes.elementsEqual(entry.rawPathBytes) else {
            throw UpdateError.archiveSecurityViolation("local and central ZIP filenames mismatch")
        }

        guard entry.compressedSize <= UInt64(archive.count - dataStart) else {
            throw UpdateError.invalidArchive("compressed entry payload exceeds archive bounds")
        }

        let compressedSlice = archive[dataStart..<(dataStart + Int(entry.compressedSize))]
        let expectedSize = entry.uncompressedSize
        guard expectedSize <= remainingBudget else {
            throw UpdateError.archiveSecurityViolation("decompressed output exceeds safety budget")
        }

        let uncompressed: Data
        switch entry.compressionMethod {
        case 0: // Stored
            guard entry.compressedSize == expectedSize else {
                throw UpdateError.invalidArchive("stored entry compressed/uncompressed size mismatch")
            }
            uncompressed = Data(compressedSlice)

        case 8: // Deflate (raw RFC 1951 stream via Apple Compression framework)
            uncompressed = try inflateRawDeflate(
                compressedSlice,
                expectedOutputSize: expectedSize,
                maxAllowedOutputSize: remainingBudget
            )

        default:
            throw UpdateError.invalidArchive("unsupported compression method \(entry.compressionMethod)")
        }

        guard UInt64(uncompressed.count) == expectedSize else {
            throw UpdateError.archiveSecurityViolation("actual decompressed size does not match header")
        }

        let computedCRC = CRC32.compute(uncompressed)
        guard computedCRC == entry.crc32 else {
            throw UpdateError.invalidArchive("CRC-32 mismatch for \(entry.normalizedPath)")
        }

        remainingBudget -= UInt64(uncompressed.count)
        return uncompressed
    }

    private static func inflateRawDeflate(
        _ compressed: Data.SubSequence,
        expectedOutputSize: UInt64,
        maxAllowedOutputSize: UInt64
    ) throws -> Data {
        let cap = min(expectedOutputSize, maxAllowedOutputSize)
        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>.allocate(capacity: 1),
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil
        )
        let dummyDst = stream.dst_ptr
        defer { dummyDst.deallocate() }

        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw UpdateError.invalidArchive("unable to initialize DEFLATE decoder")
        }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        if cap > 0 && cap <= 32 * 1024 * 1024 {
            output.reserveCapacity(Int(cap))
        }

        let chunkSize = 64 * 1024
        var scratch = [UInt8](repeating: 0, count: chunkSize)

        return try compressed.withUnsafeBytes { srcRaw -> Data in
            let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress
            stream.src_ptr = srcBase ?? UnsafePointer(dummyDst)
            stream.src_size = srcRaw.count

            while true {
                let status: compression_status = scratch.withUnsafeMutableBytes { dstRaw in
                    let dstBase = dstRaw.bindMemory(to: UInt8.self).baseAddress!
                    stream.dst_ptr = dstBase
                    stream.dst_size = chunkSize
                    let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                    return compression_stream_process(&stream, flags)
                }

                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    let nextSize = UInt64(output.count) + UInt64(produced)
                    guard nextSize <= cap else {
                        throw UpdateError.archiveSecurityViolation("deflate stream exceeded declared or maximum size")
                    }
                    output.append(contentsOf: scratch[0..<produced])
                }

                switch status {
                case COMPRESSION_STATUS_END:
                    return output
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && stream.src_size == 0 {
                        throw UpdateError.invalidArchive("truncated DEFLATE stream")
                    }
                default:
                    throw UpdateError.invalidArchive("corrupt DEFLATE stream")
                }
            }
        }
    }

    // MARK: - Safe Filesystem Operations & Symlink Resolution

    private static func readRegularArchiveData(at url: URL, maxBytes: Int64) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw UpdateError.stagingFailure("unable to open archive for extraction")
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw UpdateError.archiveSecurityViolation("archive is not a regular file")
        }
        guard st.st_size > 0, st.st_size <= maxBytes else {
            throw UpdateError.responseTooLarge
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try handle.readToEnd(), Int64(data.count) == st.st_size else {
            throw UpdateError.stagingFailure("unable to read archive bytes")
        }
        return data
    }

    private static func verifyRealDirectory(at url: URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw UpdateError.stagingFailure("expected directory missing")
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw UpdateError.archiveSecurityViolation("expected real directory, found non-directory/symlink")
        }
    }

    private static func ensureSafeDirectory(components: [String], under root: URL) throws {
        var current = root
        for component in components {
            current.appendPathComponent(component, isDirectory: true)
            var st = stat()
            if lstat(current.path, &st) == 0 {
                guard (st.st_mode & S_IFMT) == S_IFDIR else {
                    throw UpdateError.archiveSecurityViolation("non-directory obstacle at \(component)")
                }
            } else {
                guard mkdir(current.path, 0o755) == 0 else {
                    throw UpdateError.stagingFailure("failed creating directory \(component)")
                }
            }
        }
    }

    private static func writeNewRegularFile(_ data: Data, to url: URL, mode: mode_t) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw UpdateError.archiveSecurityViolation("refused to overwrite existing or symlinked path \(url.lastPathComponent)")
        }
        defer { close(fd) }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let n = write(fd, base.advanced(by: written), rawBuffer.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw UpdateError.stagingFailure("failed writing extracted file \(url.lastPathComponent)")
                }
                if n == 0 {
                    throw UpdateError.stagingFailure("short write while extracting \(url.lastPathComponent)")
                }
                written += n
            }
        }

        // Enforce exact safe permissions (umask-independent, never setuid/setgid/world-writable).
        _ = fchmod(fd, mode)
    }

    private static func resolveRelativeTarget(
        _ target: String,
        fromLinkAt linkComponents: [String],
        requiredTopLevelRoot: String
    ) throws -> [String] {
        var stack = Array(linkComponents.dropLast())
        let segments = target.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for seg in segments {
            if seg.isEmpty || seg == "." { continue }
            if seg == ".." {
                guard stack.count > 1 else {
                    throw UpdateError.archiveSecurityViolation("symlink escapes app bundle root (\(target))")
                }
                stack.removeLast()
            } else {
                stack.append(seg)
            }
        }
        guard stack.first == requiredTopLevelRoot else {
            throw UpdateError.archiveSecurityViolation("symlink resolves outside app bundle root (\(target))")
        }
        return stack
    }

    private static func verifyMultiHopSymlinks(
        _ symlinks: [(components: [String], target: String)],
        rootAppName: String,
        destinationDirectory: URL
    ) throws {
        guard !symlinks.isEmpty else { return }

        let targetMap = Dictionary(
            uniqueKeysWithValues: symlinks.map { ($0.components.joined(separator: "/").lowercased(), $0.target) }
        )

        for (components, _) in symlinks {
            var current = components
            var visited: Set<String> = [current.joined(separator: "/").lowercased()]

            for _ in 0..<16 {
                let key = current.joined(separator: "/").lowercased()
                guard let nextTarget = targetMap[key] else { break }
                let nextComponents = try resolveRelativeTarget(
                    nextTarget,
                    fromLinkAt: current,
                    requiredTopLevelRoot: rootAppName
                )
                let nextKey = nextComponents.joined(separator: "/").lowercased()
                guard !visited.contains(nextKey) else {
                    throw UpdateError.archiveSecurityViolation("symlink cycle detected in archive")
                }
                visited.insert(nextKey)
                current = nextComponents
            }

            // If still pointing at a symlink after 16 hops, reject as excessive/cyclic chain.
            if targetMap[current.joined(separator: "/").lowercased()] != nil {
                throw UpdateError.archiveSecurityViolation("excessive symlink chain depth in archive")
            }

            // Also verify OS realpath on the parent directory stays inside canonical destination/rootAppName.
            let canonicalAppRoot = destinationDirectory
                .appendingPathComponent(rootAppName, isDirectory: true)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            let linkURL = components.reduce(destinationDirectory) {
                $0.appendingPathComponent($1, isDirectory: false)
            }
            let resolvedURL = linkURL.resolvingSymlinksInPath().standardizedFileURL
            let rootPrefix = canonicalAppRoot.path.hasSuffix("/") ? canonicalAppRoot.path : canonicalAppRoot.path + "/"
            guard resolvedURL.path == canonicalAppRoot.path || resolvedURL.path.hasPrefix(rootPrefix) else {
                throw UpdateError.archiveSecurityViolation("symlink resolves outside extracted bundle")
            }
        }
    }

    // MARK: - Binary Helpers & ZIP64 Extra Field

    private static func applyZip64ExtraField(
        _ extra: Data.SubSequence,
        uncompressedSize: inout UInt64,
        compressedSize: inout UInt64,
        localHeaderOffset: inout UInt64
    ) throws {
        var pos = extra.startIndex
        while pos + 4 <= extra.endIndex {
            let headerID = readUInt16LE(extra, at: pos)
            let dataSize = Int(readUInt16LE(extra, at: pos + 2))
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + dataSize
            guard fieldEnd <= extra.endIndex else {
                throw UpdateError.invalidArchive("malformed ZIP64 extra field")
            }
            if headerID == 0x0001 {
                var fpos = fieldStart
                if uncompressedSize == 0xFFFF_FFFF {
                    guard fpos + 8 <= fieldEnd else { throw UpdateError.invalidArchive("truncated ZIP64 uncompressed size") }
                    uncompressedSize = readUInt64LE(extra, at: fpos)
                    fpos += 8
                }
                if compressedSize == 0xFFFF_FFFF {
                    guard fpos + 8 <= fieldEnd else { throw UpdateError.invalidArchive("truncated ZIP64 compressed size") }
                    compressedSize = readUInt64LE(extra, at: fpos)
                    fpos += 8
                }
                if localHeaderOffset == 0xFFFF_FFFF {
                    guard fpos + 8 <= fieldEnd else { throw UpdateError.invalidArchive("truncated ZIP64 local header offset") }
                    localHeaderOffset = readUInt64LE(extra, at: fpos)
                }
                return
            }
            pos = fieldEnd
        }
        throw UpdateError.invalidArchive("missing ZIP64 extra field for 64-bit entry")
    }

    private static func readUInt16LE<C: RandomAccessCollection>(_ data: C, at index: C.Index) -> UInt16 where C.Element == UInt8 {
        let i1 = data.index(after: index)
        return UInt16(data[index]) | (UInt16(data[i1]) << 8)
    }

    private static func readUInt32LE<C: RandomAccessCollection>(_ data: C, at index: C.Index) -> UInt32 where C.Element == UInt8 {
        let i1 = data.index(index, offsetBy: 1)
        let i2 = data.index(index, offsetBy: 2)
        let i3 = data.index(index, offsetBy: 3)
        return UInt32(data[index]) |
            (UInt32(data[i1]) << 8) |
            (UInt32(data[i2]) << 16) |
            (UInt32(data[i3]) << 24)
    }

    private static func readUInt64LE<C: RandomAccessCollection>(_ data: C, at index: C.Index) -> UInt64 where C.Element == UInt8 {
        let lo = UInt64(readUInt32LE(data, at: index))
        let hi = UInt64(readUInt32LE(data, at: data.index(index, offsetBy: 4)))
        return lo | (hi << 32)
    }
}

/// IEEE 802.3 CRC-32 checksum matching PKZIP.
private enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func compute(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}
