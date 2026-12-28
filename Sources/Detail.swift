import Foundation

// Structured per-item detail blocks, displayed on demand in the companion detail window.
// Never written to queue/ or log.jsonl, and never sent back to callers.

enum DiffAnchor: String, Equatable {
    case before
    case after
}

struct KVEntry: Equatable {
    var key: String
    var value: String
}

enum DetailBlock: Equatable {
    case kv(title: String?, entries: [KVEntry])
    case prose(title: String?, text: String)
    case file(title: String?, path: String, startLine: Int, endLine: Int, highlight: [Int], sha256: String?)
    case diff(title: String?, text: String, path: String?, anchor: DiffAnchor?, sha256: String?)

    var defaultTitle: String {
        switch self {
        case .kv: return "Metadata"
        case .prose: return "Notes"
        case .file: return "File"
        case .diff: return "Diff"
        }
    }

    var displayTitle: String {
        switch self {
        case .kv(let t, _), .prose(let t, _), .file(let t, _, _, _, _, _), .diff(let t, _, _, _, _):
            return (t?.isEmpty == false) ? t! : defaultTitle
        }
    }

    var needsDiskIO: Bool {
        switch self {
        case .file: return true
        case .diff(_, _, let path, let anchor, _): return path != nil && anchor != nil
        case .kv, .prose: return false
        }
    }
}

enum TrustStatus: Equatable {
    case caller
    case verified(String)
    case mismatch(String)
    case loading
}

struct VerifiedFileLine: Equatable {
    var number: Int
    var text: String
    var highlighted: Bool
}

enum DiffLineKind: Equatable {
    case hunkHeader
    case context
    case add
    case remove
    case meta
}

struct VerifiedDiffLine: Equatable {
    var kind: DiffLineKind
    var text: String
}

enum VerifiedContent: Equatable {
    case kv([KVEntry])
    case prose(String)
    case file(canonicalPath: String?, lines: [VerifiedFileLine])
    case diff(canonicalPath: String?, lines: [VerifiedDiffLine])
    case error(String)
}

struct VerifiedBlock: Equatable {
    var title: String
    var trust: TrustStatus
    var strippedHidden: Bool
    var content: VerifiedContent
}
