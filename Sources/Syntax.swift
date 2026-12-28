import AppKit

// Zero-dependency Monokai-inspired line tokenizer for file snippets and diffs.
// Preserves every character verbatim and uses WCAG AAA Palette tokens.

enum SyntaxLanguage: Equatable {
    case yaml, json, python, swift, go, shell, hcl, toml, markdown, plain

    static func from(path: String?) -> SyntaxLanguage {
        guard let path, !path.isEmpty else { return .plain }
        let lower = (path as NSString).lastPathComponent.lowercased()
        if lower == "makefile" || lower == "dockerfile" { return .shell }
        let ext = (lower as NSString).pathExtension
        switch ext {
        case "yaml", "yml": return .yaml
        case "json", "jsonl": return .json
        case "py", "pyi": return .python
        case "swift": return .swift
        case "go": return .go
        case "sh", "bash", "zsh", "fish": return .shell
        case "tf", "tfvars", "hcl": return .hcl
        case "toml": return .toml
        case "md", "markdown": return .markdown
        default: return .plain
        }
    }
}

private let pythonKeywords: Set<String> = ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "import", "from", "as", "with", "try", "except", "finally", "raise", "pass", "break", "continue", "yield", "lambda", "async", "await", "True", "False", "None"]
private let swiftKeywords: Set<String> = ["func", "let", "var", "struct", "class", "enum", "protocol", "extension", "return", "if", "else", "guard", "for", "while", "switch", "case", "default", "import", "private", "public", "internal", "static", "final", "throw", "throws", "try", "catch", "defer", "true", "false", "nil", "self", "Self"]
private let goKeywords: Set<String> = ["func", "var", "const", "type", "struct", "interface", "package", "import", "return", "if", "else", "for", "range", "switch", "case", "default", "defer", "go", "select", "chan", "map", "true", "false", "nil"]
private let shellKeywords: Set<String> = ["if", "then", "else", "elif", "fi", "for", "do", "done", "while", "case", "esac", "in", "function", "export", "local", "return", "exit", "set", "true", "false"]
private let hclKeywords: Set<String> = ["resource", "data", "variable", "output", "locals", "module", "provider", "terraform", "true", "false", "null"]
private let yamlBooleans: Set<String> = ["true", "false", "null", "yes", "no", "on", "off", "True", "False", "Null", "~"]

private func keywords(for lang: SyntaxLanguage) -> Set<String> {
    switch lang {
    case .python: return pythonKeywords
    case .swift: return swiftKeywords
    case .go: return goKeywords
    case .shell: return shellKeywords
    case .hcl: return hclKeywords
    case .yaml, .json, .toml: return yamlBooleans
    case .markdown, .plain: return []
    }
}

private func isIdentStart(_ c: Character) -> Bool { c.isLetter || c == "_" }
private func isIdent(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "-" }

func highlightLine(_ line: String, language: SyntaxLanguage, font: NSFont) -> NSMutableAttributedString {
    let out = NSMutableAttributedString(string: line, attributes: [.font: font, .foregroundColor: Palette.text])
    guard language != .plain, !line.isEmpty else { return out }

    let ns = line as NSString
    let chars = Array(line)
    // Map Swift Character indices to UTF-16 offsets for NSRange.
    var utf16: [Int] = []
    utf16.reserveCapacity(chars.count + 1)
    var pos = 0
    for ch in chars { utf16.append(pos); pos += ch.utf16.count }
    utf16.append(pos)

    func paint(_ start: Int, _ end: Int, _ color: NSColor) {
        guard end > start else { return }
        out.addAttribute(.foregroundColor, value: color, range: NSRange(location: utf16[start], length: utf16[end] - utf16[start]))
    }

    if language == .markdown {
        let trimmed = line.drop(while: { $0 == " " })
        if trimmed.hasPrefix("#") {
            paint(0, chars.count, Palette.synKeyword)
            return out
        }
        if trimmed.hasPrefix(">") {
            paint(0, chars.count, Palette.synComment)
            return out
        }
    }

    // YAML / TOML leading key before `:` or `=`
    var startIndex = 0
    if language == .yaml || language == .toml {
        var i = 0
        while i < chars.count && chars[i] == " " { i += 1 }
        if language == .yaml && i + 1 < chars.count && chars[i] == "-" && chars[i + 1] == " " {
            paint(i, i + 1, Palette.synKeyword)
            i += 2
            while i < chars.count && chars[i] == " " { i += 1 }
        }
        if i < chars.count && chars[i] == "#" {
            paint(i, chars.count, Palette.synComment)
            return out
        }
        if language == .toml && i < chars.count && chars[i] == "[" {
            paint(i, chars.count, Palette.synKey)
            return out
        }
        let sep: Character = language == .yaml ? ":" : "="
        if let colon = (i..<chars.count).first(where: { idx in
            guard chars[idx] == sep else { return false }
            if language == .yaml { return idx + 1 == chars.count || chars[idx + 1] == " " }
            return true
        }), colon > i, chars[i] != "\"", chars[i] != "'" {
            paint(i, colon, Palette.synKey)
            startIndex = colon + 1
        }
    }

    let hashComment = [.yaml, .python, .shell, .toml, .hcl].contains(language)
    let slashComment = [.swift, .go, .hcl].contains(language)
    let kws = keywords(for: language)

    var i = startIndex
    while i < chars.count {
        let ch = chars[i]
        // Line comments
        if hashComment && ch == "#" {
            paint(i, chars.count, Palette.synComment)
            break
        }
        if slashComment && ch == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
            paint(i, chars.count, Palette.synComment)
            break
        }
        // Quoted strings (and JSON keys when followed by `:`)
        if ch == "\"" || ch == "'" {
            let quote = ch
            var j = i + 1
            while j < chars.count {
                if chars[j] == "\\" && j + 1 < chars.count { j += 2; continue }
                if chars[j] == quote { j += 1; break }
                j += 1
            }
            var isJSONKey = false
            if language == .json {
                var k = j
                while k < chars.count && chars[k] == " " { k += 1 }
                if k < chars.count && chars[k] == ":" { isJSONKey = true }
            }
            paint(i, j, isJSONKey ? Palette.synKey : Palette.synString)
            i = j
            continue
        }
        // Numbers
        if ch.isNumber && (i == 0 || !isIdent(chars[i - 1])) {
            var j = i + 1
            while j < chars.count && (chars[j].isNumber || chars[j] == "." || chars[j] == "_" || chars[j] == "x" || chars[j] == "X" || (chars[j] >= "a" && chars[j] <= "f") || (chars[j] >= "A" && chars[j] <= "F")) {
                j += 1
            }
            paint(i, j, Palette.synNumber)
            i = j
            continue
        }
        // Identifiers / keywords
        if isIdentStart(ch) {
            var j = i + 1
            while j < chars.count && isIdent(chars[j]) { j += 1 }
            let word = String(chars[i..<j])
            if kws.contains(word) {
                paint(i, j, (word == "true" || word == "false" || word == "null" || word == "True" || word == "False" || word == "None" || word == "nil") ? Palette.synNumber : Palette.synKeyword)
            }
            i = j
            continue
        }
        i += 1
    }
    _ = ns
    return out
}
