import Foundation

/// Swift's contains("/") misses a slash that carries a combining mark.
func hasSlash(_ s: String) -> Bool { s.utf8.contains(0x2F) }

/// Cuts s to one printable line of at most `max` characters, so that nothing a
/// caller sends can break the window's layout or hide text in it: no control,
/// format (bidi, zero-width), invisible, separator, private or unassigned characters, and
/// at most two combining marks in a row. Too long: the middle is replaced by "…".
func clean(_ s: String, max: Int = 64) -> String {
    var out = ""
    var marks = 2   // none at the start or after a space, where they would join the text before
    for u in s.unicodeScalars {
        if u.properties.isDefaultIgnorableCodePoint { continue }   // fillers and selectors: nothing to see
        switch u.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
            continue
        case _ where u == "\u{2800}" || u == "\u{FFFC}", .spaceSeparator:   // a braille cell with no dots, and a stand-in for nothing
            out.unicodeScalars.append(" ")
            marks = 2
        case .nonspacingMark, .spacingMark, .enclosingMark:
            marks += 1
            if marks <= 2 { out.unicodeScalars.append(u) }
        default:
            out.unicodeScalars.append(u)
            marks = 0
        }
    }
    let chars = Array(out.trimmingCharacters(in: .whitespaces))
    guard chars.count > max else { return String(chars) }
    let keep = max - 1, head = keep - keep / 2
    return String(chars[..<head]) + "…" + String(chars[(chars.count - keep / 2)...])
}

let maxReason = 140

/// The first n characters, with "…" in place of the rest.
func cut(_ s: String, _ n: Int) -> String {
    let chars = Array(s)
    return chars.count <= n ? s : String(chars[..<(n - 1)]).trimmingCharacters(in: .whitespaces) + "…"
}

/// The agent's reason: cleaned as all shown text is, one line, runs of space made one, cut at maxReason.
func cleanReason(_ s: String) -> String? {
    let spaced = String(String.UnicodeScalarView(s.unicodeScalars.map { CharacterSet.whitespacesAndNewlines.contains($0) ? " " : $0 }))
    let words = clean(spaced, max: .max).split(separator: " ").joined(separator: " ")
    return words.isEmpty ? nil : cut(words, maxReason)
}

/// Multi-line sanitiser for detail blocks and disk files: normalises CRLF/CR to LF, expands tabs to
/// 4 spaces, strips control/bidi/format/invisible/surrogate/private/unassigned scalars, and caps
/// combining marks at 2 in a row. Reports `strippedHidden == true` if any invisible or control
/// characters were removed so Trojan Source tricks are surfaced visibly.
func cleanMultiline(_ s: String, maxChars: Int = .max) -> (text: String, strippedHidden: Bool) {
    var out = ""
    var stripped = false
    var marks = 2
    let scalars = Array(s.unicodeScalars)
    var i = 0
    while i < scalars.count {
        let u = scalars[i]
        i += 1
        if u == "\r" {
            if i < scalars.count && scalars[i] == "\n" { i += 1 }
            out.append("\n")
            marks = 2
            continue
        }
        if u == "\n" {
            out.append("\n")
            marks = 2
            continue
        }
        if u == "\t" {
            out.append("    ")
            marks = 2
            continue
        }
        if u.properties.isDefaultIgnorableCodePoint {
            stripped = true
            continue
        }
        switch u.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
            stripped = true
            continue
        case _ where u == "\u{2800}" || u == "\u{FFFC}":
            stripped = true
            out.unicodeScalars.append(" ")
            marks = 2
        case .spaceSeparator:
            out.unicodeScalars.append(" ")
            marks = 2
        case .nonspacingMark, .spacingMark, .enclosingMark:
            marks += 1
            if marks <= 2 { out.unicodeScalars.append(u) } else { stripped = true }
        default:
            out.unicodeScalars.append(u)
            marks = 0
        }
    }
    guard maxChars < .max else { return (out, stripped) }
    let chars = Array(out)
    guard chars.count > maxChars else { return (out, stripped) }
    return (String(chars[..<max(0, maxChars - 1)]) + "…", stripped)
}
