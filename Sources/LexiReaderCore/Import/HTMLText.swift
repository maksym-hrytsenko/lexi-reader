import Foundation

/// A block of text extracted from markup: a paragraph or a heading.
public struct TextBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case paragraph, heading(level: Int) }
    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }

    public var isHeading: Bool { if case .heading = kind { true } else { false } }
}

/// Tolerant HTML/XHTML → text blocks. Not a full parser: it only needs paragraphs and
/// headings out of e-book markup, which is often not well-formed XML.
public enum HTMLText {
    static let blockTags: Set<String> = [
        "p", "div", "li", "blockquote", "br", "tr", "section", "article", "dd", "dt", "pre", "table", "ul", "ol", "hr",
    ]
    static let skippedTags: Set<String> = ["head", "script", "style", "svg", "nav"]

    public static func blocks(from html: String) -> [TextBlock] {
        var blocks: [TextBlock] = []
        var current = ""
        var currentHeading: Int?
        var skipDepth = 0
        var skipTag = ""

        func flush() {
            let text = normalizeWhitespace(decodeEntities(current))
            if !text.isEmpty {
                blocks.append(TextBlock(kind: currentHeading.map { .heading(level: $0) } ?? .paragraph, text: text))
            }
            current = ""
        }

        let chars = Array(html.unicodeScalars)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "<" {
                // Comments and CDATA.
                if i + 3 < chars.count, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                    var j = i + 4
                    while j + 2 < chars.count && !(chars[j] == "-" && chars[j + 1] == "-" && chars[j + 2] == ">") { j += 1 }
                    i = j + 3
                    continue
                }
                var j = i + 1
                while j < chars.count && chars[j] != ">" { j += 1 }
                let tagBody = String(String.UnicodeScalarView(chars[(i + 1)..<min(j, chars.count)]))
                i = j + 1
                let isClosing = tagBody.hasPrefix("/")
                let name = tagBody
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                    .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "/" })
                    .first.map { String($0).lowercased() } ?? ""
                let localName = name.split(separator: ":").last.map(String.init) ?? name

                if skipDepth > 0 {
                    if localName == skipTag { skipDepth += isClosing ? -1 : (tagBody.hasSuffix("/") ? 0 : 1) }
                    continue
                }
                if skippedTags.contains(localName), !isClosing, !tagBody.hasSuffix("/") {
                    skipDepth = 1
                    skipTag = localName
                    continue
                }
                if localName.count == 2, localName.first == "h", let level = Int(String(localName.last!)), (1...6).contains(level) {
                    flush()
                    currentHeading = isClosing ? nil : level
                } else if localName == "title" {
                    // <title> in <body>-less files: treat as nothing (metadata comes from the OPF).
                    if !isClosing { skipDepth = 1; skipTag = "title" }
                } else if blockTags.contains(localName) {
                    flush()
                }
                continue
            }
            if skipDepth == 0 { current.unicodeScalars.append(c) }
            i += 1
        }
        flush()
        return blocks
    }

    static func normalizeWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "mdash": "—", "ndash": "–",
        "hellip": "…", "laquo": "«", "raquo": "»", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "bdquo": "„", "shy": "", "copy": "©", "thinsp": " ", "ensp": " ", "emsp": " ", "middot": "·",
    ]

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "&", let semicolon = text[i...].prefix(12).firstIndex(of: ";") {
                let name = String(text[text.index(after: i)..<semicolon])
                var replacement: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
                } else if name.hasPrefix("#") {
                    replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
                } else {
                    replacement = namedEntities[name]
                }
                if let replacement {
                    result += replacement
                    i = text.index(after: semicolon)
                    continue
                }
            }
            result.append(text[i])
            i = text.index(after: i)
        }
        return result
    }
}
