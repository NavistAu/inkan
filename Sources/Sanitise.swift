import Foundation

/// Cuts s to one printable line of at most `max` characters, so that nothing a
/// caller sends can break the window's layout or hide text in it: no control,
/// format (bidi, zero-width), separator, private or unassigned characters, and
/// at most two combining marks in a row. Too long: the middle is replaced by "…".
func clean(_ s: String, max: Int = 64) -> String {
    var out = ""
    var marks = 0
    for u in s.unicodeScalars {
        switch u.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
            continue
        case .spaceSeparator:
            out.unicodeScalars.append(" ")
            marks = 0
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
