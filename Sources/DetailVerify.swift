import CryptoKit
import Foundation

// Local-only disk reader and strict unified-diff verifier for item detail blocks.
// Zero external binaries; zero bytes ever returned to callers.

let maxDiskFileBytes = 2 * 1024 * 1024

enum VerifyError: Error, Equatable {
    case notFound
    case evictedICloud
    case nonLocalVolume
    case notRegularFile
    case tooLarge
    case binaryOrInvalidUTF8
    case unreadable(String)
    case lineOutOfRange(Int, Int)
    case malformedDiff(String)
    case timedOut

    var message: String {
        switch self {
        case .notFound: return "File not found"
        case .evictedICloud: return "File is evicted in iCloud"
        case .nonLocalVolume: return "File is not on a local volume"
        case .notRegularFile: return "Not a regular file"
        case .tooLarge: return "File exceeds 2 MiB limit"
        case .binaryOrInvalidUTF8: return "Binary or non-UTF-8 file"
        case .unreadable(let s): return "Cannot read file: \(s)"
        case .lineOutOfRange(let start, let total): return "Line \(start) past end of file (\(total) lines)"
        case .malformedDiff(let s): return "Malformed unified diff: \(s)"
        case .timedOut: return "Timed out reading file from disk"
        }
    }
}

struct LocalFileData: Equatable {
    var canonicalPath: String
    var rawLines: [String]
    var sha256: String
}

struct ParsedHunk: Equatable {
    var header: String
    var oldStart: Int
    var oldCount: Int
    var newStart: Int
    var newCount: Int
    var lines: [(kind: DiffLineKind, raw: String)]

    static func == (lhs: ParsedHunk, rhs: ParsedHunk) -> Bool {
        lhs.header == rhs.header && lhs.oldStart == rhs.oldStart && lhs.oldCount == rhs.oldCount &&
        lhs.newStart == rhs.newStart && lhs.newCount == rhs.newCount &&
        lhs.lines.count == rhs.lines.count && zip(lhs.lines, rhs.lines).allSatisfy { $0.kind == $1.kind && $0.raw == $1.raw }
    }
}

/// Splits raw text into lines, normalising CRLF/CR to LF only (preserving tabs and any Unicode).
/// A trailing newline does not create an extra empty line; an empty string has 0 lines.
func splitRawLines(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    let norm = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    var lines = norm.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if norm.hasSuffix("\n"), !lines.isEmpty { lines.removeLast() }
    return lines
}

func readLocalFile(path: String, maxBytes: Int = maxDiskFileBytes) -> Result<LocalFileData, VerifyError> {
    var st = stat()
    let stRc: Int32 = stat(path, &st)
    if stRc != 0 {
        let e = errno
        return .failure(e == ENOENT ? .notFound : .unreadable(String(cString: strerror(e))))
    }
    if (st.st_flags & UInt32(SF_DATALESS)) != 0 { return .failure(.evictedICloud) }
    if (st.st_mode & S_IFMT) != S_IFREG { return .failure(.notRegularFile) }

    var fs = statfs()
    let fsRc: Int32 = statfs(path, &fs)
    if fsRc == 0, (fs.f_flags & UInt32(MNT_LOCAL)) == 0 {
        return .failure(.nonLocalVolume)
    }

    let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else {
        let e = errno
        return .failure(e == ENOENT ? .notFound : .unreadable(String(cString: strerror(e))))
    }
    defer { Darwin.close(fd) }

    var fst = stat()
    guard Darwin.fstat(fd, &fst) == 0 else { return .failure(.unreadable(String(cString: strerror(errno)))) }
    if (fst.st_flags & UInt32(SF_DATALESS)) != 0 { return .failure(.evictedICloud) }
    if (fst.st_mode & S_IFMT) != S_IFREG { return .failure(.notRegularFile) }
    if fst.st_size > off_t(maxBytes) { return .failure(.tooLarge) }

    var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    let canonical = Darwin.fcntl(fd, F_GETPATH, &pathBuf) == 0 ? String(cString: pathBuf) : path

    var data = Data()
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = Darwin.read(fd, &buf, buf.count)
        if n < 0 {
            if errno == EINTR { continue }
            return .failure(.unreadable(String(cString: strerror(errno))))
        }
        if n == 0 { break }
        data.append(buf, count: n)
        if data.count > maxBytes { return .failure(.tooLarge) }
    }

    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    if data.contains(0) { return .failure(.binaryOrInvalidUTF8) }
    guard let text = String(data: data, encoding: .utf8) else { return .failure(.binaryOrInvalidUTF8) }
    return .success(LocalFileData(canonicalPath: canonical, rawLines: splitRawLines(text), sha256: digest))
}

private func parseHunkHeader(_ line: String) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int)? {
    guard line.hasPrefix("@@ -") else { return nil }
    let rest = line.dropFirst(4)
    guard let close = rest.range(of: " @@") else { return nil }
    let coords = rest[..<close.lowerBound].split(separator: " ")
    guard coords.count == 2, coords[1].hasPrefix("+") else { return nil }
    func pair(_ s: Substring) -> (Int, Int)? {
        let parts = s.split(separator: ",", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let start = Int(parts[0]), start >= 0 else { return nil }
        if parts.count == 1 { return (start, 1) }
        guard let count = Int(parts[1]), count >= 0 else { return nil }
        return (start, count)
    }
    guard let (os, oc) = pair(coords[0]), let (ns, nc) = pair(coords[1].dropFirst()) else { return nil }
    return (os, oc, ns, nc)
}

/// Strict unified-diff parser: only optional `---`/`+++` headers before the first hunk, exact
/// hunk line counts, and `\ No newline at end of file` inside hunks. Any stray line fails so
/// callers can never smuggle unverified text under a `Matches disk` badge.
func parseUnifiedDiff(_ raw: String) -> Result<[ParsedHunk], VerifyError> {
    let lines = splitRawLines(raw)
    guard !lines.isEmpty else { return .failure(.malformedDiff("empty diff")) }
    var hunks: [ParsedHunk] = []
    var i = 0
    while i < lines.count && !lines[i].hasPrefix("@@ ") {
        if lines[i].hasPrefix("--- ") || lines[i].hasPrefix("+++ ") {
            i += 1
        } else {
            return .failure(.malformedDiff("unexpected line before first hunk"))
        }
    }
    while i < lines.count {
        let header = lines[i]
        guard let h = parseHunkHeader(header) else {
            return .failure(.malformedDiff("invalid hunk header"))
        }
        i += 1
        var body: [(kind: DiffLineKind, raw: String)] = []
        var gotOld = 0, gotNew = 0
        while gotOld < h.oldCount || gotNew < h.newCount {
            guard i < lines.count else {
                return .failure(.malformedDiff("hunk truncated before expected line count"))
            }
            let l = lines[i]
            i += 1
            if l.hasPrefix("\\ ") {
                body.append((.meta, l))
            } else if l.hasPrefix(" ") {
                body.append((.context, String(l.dropFirst())))
                gotOld += 1; gotNew += 1
            } else if l.hasPrefix("-") {
                body.append((.remove, String(l.dropFirst())))
                gotOld += 1
            } else if l.hasPrefix("+") {
                body.append((.add, String(l.dropFirst())))
                gotNew += 1
            } else {
                return .failure(.malformedDiff("unexpected line inside hunk"))
            }
            if gotOld > h.oldCount || gotNew > h.newCount {
                return .failure(.malformedDiff("hunk exceeds declared line count"))
            }
        }
        // Optional `\ No newline at end of file` right after the last line of a hunk.
        while i < lines.count && lines[i].hasPrefix("\\ ") {
            body.append((.meta, lines[i]))
            i += 1
        }
        hunks.append(ParsedHunk(header: header, oldStart: h.oldStart, oldCount: h.oldCount, newStart: h.newStart, newCount: h.newCount, lines: body))
    }
    guard !hunks.isEmpty else { return .failure(.malformedDiff("no unified diff hunks")) }
    return .success(hunks)
}

func verifyBlock(_ block: DetailBlock) -> VerifiedBlock {
    switch block {
    case .kv(_, let entries):
        var stripped = false
        let cleaned = entries.map { e -> KVEntry in
            let c = cleanMultiline(e.value, maxChars: maxKVValueBytes)
            if c.strippedHidden { stripped = true }
            return KVEntry(key: e.key, value: c.text)
        }
        return VerifiedBlock(title: block.displayTitle, trust: .caller, strippedHidden: stripped, content: .kv(cleaned))

    case .prose(_, let text):
        let c = cleanMultiline(text, maxChars: maxProseBytes)
        return VerifiedBlock(title: block.displayTitle, trust: .caller, strippedHidden: c.strippedHidden, content: .prose(c.text))

    case .file(_, let path, let startLine, let endLine, let highlight, let sha256):
        switch readLocalFile(path: path) {
        case .failure(let err):
            return VerifiedBlock(title: block.displayTitle, trust: .mismatch(err.message), strippedHidden: false, content: .error(err.message))
        case .success(let file):
            guard startLine <= file.rawLines.count else {
                let err = VerifyError.lineOutOfRange(startLine, file.rawLines.count)
                return VerifiedBlock(title: block.displayTitle, trust: .mismatch(err.message), strippedHidden: false, content: .error(err.message))
            }
            let last = min(endLine, file.rawLines.count)
            let hi = Set(highlight)
            var stripped = false
            var out: [VerifiedFileLine] = []
            for num in startLine...last {
                let c = cleanMultiline(file.rawLines[num - 1])
                if c.strippedHidden { stripped = true }
                out.append(VerifiedFileLine(number: num, text: c.text, highlighted: hi.contains(num)))
            }
            let shownPath = displayPath(file.canonicalPath)
            if let sha256, sha256 != file.sha256 {
                return VerifiedBlock(title: block.displayTitle, trust: .mismatch("SHA-256 mismatch"), strippedHidden: stripped,
                                     content: .file(canonicalPath: shownPath, lines: out))
            }
            let label = sha256 != nil ? "Verified on disk (SHA-256)" : "Verified on disk"
            return VerifiedBlock(title: block.displayTitle, trust: .verified(label), strippedHidden: stripped,
                                 content: .file(canonicalPath: shownPath, lines: out))
        }

    case .diff(_, let text, let path, let anchor, let sha256):
        guard let path, let anchor else {
            var stripped = false
            let displayLines: [VerifiedDiffLine] = splitRawLines(text).map { raw in
                let c = cleanMultiline(raw)
                if c.strippedHidden { stripped = true }
                let kind: DiffLineKind
                if raw.hasPrefix("@@ ") { kind = .hunkHeader }
                else if raw.hasPrefix("+++ ") || raw.hasPrefix("--- ") || raw.hasPrefix("\\ ") { kind = .meta }
                else if raw.hasPrefix("+") { kind = .add }
                else if raw.hasPrefix("-") { kind = .remove }
                else { kind = .context }
                return VerifiedDiffLine(kind: kind, text: c.text)
            }
            return VerifiedBlock(title: block.displayTitle, trust: .caller, strippedHidden: stripped,
                                 content: .diff(canonicalPath: nil, lines: displayLines))
        }

        switch readLocalFile(path: path) {
        case .failure(let err):
            return VerifiedBlock(title: block.displayTitle, trust: .mismatch(err.message), strippedHidden: false, content: .error(err.message))
        case .success(let file):
            let shownPath = displayPath(file.canonicalPath)
            let hunks: [ParsedHunk]
            switch parseUnifiedDiff(text) {
            case .failure(let err):
                return VerifiedBlock(title: block.displayTitle, trust: .mismatch(err.message), strippedHidden: false, content: .error(err.message))
            case .success(let parsed):
                hunks = parsed
            }
            var stripped = false
            var mismatchReason: String? = (sha256 != nil && sha256 != file.sha256) ? "SHA-256 mismatch" : nil
            var displayLines: [VerifiedDiffLine] = []

            for h in hunks {
                let hc = cleanMultiline(h.header)
                if hc.strippedHidden { stripped = true }
                displayLines.append(VerifiedDiffLine(kind: .hunkHeader, text: hc.text))

                let start = anchor == .before ? h.oldStart : h.newStart
                let expectedCount = anchor == .before ? h.oldCount : h.newCount
                let expected: [String] = h.lines.compactMap { entry in
                    switch (anchor, entry.kind) {
                    case (.before, .context), (.before, .remove), (.after, .context), (.after, .add): return entry.raw
                    default: return nil
                    }
                }
                if mismatchReason == nil {
                    if start == 0 && expectedCount == 0 {
                        if !file.rawLines.isEmpty && !expected.isEmpty { mismatchReason = "Hunk at line 0 differs from disk" }
                    } else if start < 1 || start - 1 + expected.count > file.rawLines.count {
                        mismatchReason = "Hunk at line \(start) extends past end of file"
                    } else {
                        for (offset, exp) in expected.enumerated() {
                            let diskLine = file.rawLines[start - 1 + offset]
                            if cleanMultiline(diskLine).strippedHidden { stripped = true }
                            if diskLine != exp {
                                mismatchReason = "Hunk at line \(start + offset) differs from disk"
                                break
                            }
                        }
                    }
                }
                for entry in h.lines {
                    let prefix: String
                    switch entry.kind {
                    case .context: prefix = " "
                    case .add: prefix = "+"
                    case .remove: prefix = "-"
                    case .meta, .hunkHeader: prefix = ""
                    }
                    let c = cleanMultiline(entry.raw)
                    if c.strippedHidden { stripped = true }
                    displayLines.append(VerifiedDiffLine(kind: entry.kind, text: prefix + c.text))
                }
            }
            let trust: TrustStatus = mismatchReason.map { .mismatch($0) } ?? .verified("Matches disk (\(anchor.rawValue))")
            return VerifiedBlock(title: block.displayTitle, trust: trust, strippedHidden: stripped,
                                 content: .diff(canonicalPath: shownPath, lines: displayLines))
        }
    }
}

/// Runs block verification off the main thread when disk I/O is needed, with a hard timeout so
/// slow mounts or unexpected I/O stalls can never freeze the main approval event loop.
func verifyBlocksAsync(_ blocks: [DetailBlock], timeout: TimeInterval = 2.0, completion: @escaping ([VerifiedBlock]) -> Void) {
    if !blocks.contains(where: \.needsDiskIO) {
        completion(blocks.map(verifyBlock))
        return
    }
    let state = Guarded(false)
    let work = DispatchWorkItem {
        let verified = blocks.map(verifyBlock)
        let deliver = state.with { done -> Bool in
            if done { return false }
            done = true
            return true
        }
        if deliver { DispatchQueue.main.async { completion(verified) } }
    }
    DispatchQueue.global(qos: .userInitiated).async(execute: work)
    DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
        let timedOut = state.with { done -> Bool in
            if done { return false }
            done = true
            return true
        }
        guard timedOut else { return }
        work.cancel()
        let fallback = blocks.map { b -> VerifiedBlock in
            if b.needsDiskIO {
                return VerifiedBlock(title: b.displayTitle, trust: .mismatch(VerifyError.timedOut.message),
                                     strippedHidden: false, content: .error(VerifyError.timedOut.message))
            }
            return verifyBlock(b)
        }
        completion(fallback)
    }
}
