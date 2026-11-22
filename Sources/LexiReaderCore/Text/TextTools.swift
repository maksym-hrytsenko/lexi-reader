import Foundation
import NaturalLanguage

public enum WordCounter {
    /// Number of words (runs of letters/digits) in `text`.
    public static func count(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let isWordChar = CharacterSet.alphanumerics.contains(scalar)
            if isWordChar && !inWord { count += 1 }
            inWord = isWordChar || (inWord && (scalar == "'" || scalar == "’" || scalar == "-"))
        }
        return count
    }
}

public enum SentenceSplitter {
    /// Splits a paragraph into sentences with NaturalLanguage; falls back to the whole text.
    public static func split(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = trimmed
        var result: [String] = []
        tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
            let sentence = trimmed[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { result.append(sentence) }
            return true
        }
        return result.isEmpty ? [trimmed] : result
    }
}

public enum Slug {
    /// Lowercase ASCII slug ("Кайдашева сім'я" → "kaidasheva-simia"), max 60 chars.
    public static func make(_ text: String) -> String {
        let latin = text.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false) ?? text
        var slug = ""
        var lastDash = false
        for ch in latin.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                slug.append(ch)
                lastDash = false
            } else if !lastDash && !slug.isEmpty {
                slug.append("-")
                lastDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? "book" : String(slug.prefix(60))
    }
}

/// A word located in a sentence: its text and UTF-16 range (for TextKit).
public struct LocatedWord: Equatable, Sendable {
    public var text: String
    public var range: NSRange

    public init(text: String, range: NSRange) {
        self.text = text
        self.range = range
    }
}

public enum WordLocator {
    static func isWordCharacter(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
    }

    static func isJoiner(_ c: unichar) -> Bool {
        c == 0x27 || c == 0x2019 || c == 0x2D // ' ’ -
    }

    /// The word at UTF-16 `offset` of `text` (letters, digits and inner apostrophes/hyphens).
    public static func word(in text: String, at offset: Int) -> LocatedWord? {
        let ns = text as NSString
        guard offset >= 0, offset < ns.length else { return nil }
        var index = offset
        if !isWordCharacter(ns.character(at: index)) {
            // A tap just after a word still selects it.
            if index > 0, isWordCharacter(ns.character(at: index - 1)) { index -= 1 } else { return nil }
        }
        var start = index
        while start > 0 {
            let prev = ns.character(at: start - 1)
            if isWordCharacter(prev) { start -= 1; continue }
            if isJoiner(prev), start > 1, isWordCharacter(ns.character(at: start - 2)) { start -= 1; continue }
            break
        }
        var end = index + 1
        while end < ns.length {
            let next = ns.character(at: end)
            if isWordCharacter(next) { end += 1; continue }
            if isJoiner(next), end + 1 < ns.length, isWordCharacter(ns.character(at: end + 1)) { end += 1; continue }
            break
        }
        let range = NSRange(location: start, length: end - start)
        return LocatedWord(text: ns.substring(with: range), range: range)
    }

    /// All words of `text` with their ranges.
    public static func words(in text: String) -> [LocatedWord] {
        let ns = text as NSString
        var result: [LocatedWord] = []
        var i = 0
        while i < ns.length {
            if isWordCharacter(ns.character(at: i)), let word = word(in: text, at: i) {
                result.append(word)
                i = word.range.location + word.range.length
            } else {
                i += 1
            }
        }
        return result
    }
}

/// Lemma and part of speech of a word in context (NaturalLanguage + small fallback rules).
public struct WordAnalysis: Equatable, Sendable {
    public var surface: String
    public var lemma: String
    /// Lowercase part of speech: noun, verb, adjective, adverb, pronoun, preposition, ...
    public var pos: String?

    public init(surface: String, lemma: String, pos: String?) {
        self.surface = surface
        self.lemma = lemma
        self.pos = pos
    }
}

public enum Lemmatizer {
    /// Analyses the word at `range` (UTF-16) of `sentence`.
    public static func analyze(sentence: String, range: NSRange) -> WordAnalysis {
        let ns = sentence as NSString
        let surface = ns.substring(with: range)
        guard let swiftRange = Range(range, in: sentence) else {
            return WordAnalysis(surface: surface, lemma: fallbackLemma(surface), pos: nil)
        }
        let tagger = NLTagger(tagSchemes: [.lemma, .lexicalClass])
        tagger.string = sentence
        tagger.setLanguage(.english, range: sentence.startIndex..<sentence.endIndex)
        let lemmaTag = tagger.tag(at: swiftRange.lowerBound, unit: .word, scheme: .lemma).0
        let classTag = tagger.tag(at: swiftRange.lowerBound, unit: .word, scheme: .lexicalClass).0
        var lemma = lemmaTag?.rawValue.lowercased() ?? ""
        if lemma.isEmpty || lemma.contains(" ") { lemma = fallbackLemma(surface) }
        return WordAnalysis(surface: surface, lemma: lemma, pos: classTag.flatMap(posName))
    }

    /// Analyses a single word without context.
    public static func analyze(word: String) -> WordAnalysis {
        analyze(sentence: word, range: NSRange(location: 0, length: (word as NSString).length))
    }

    static func posName(_ tag: NLTag) -> String? {
        switch tag {
        case .noun: "noun"
        case .verb: "verb"
        case .adjective: "adjective"
        case .adverb: "adverb"
        case .pronoun: "pronoun"
        case .determiner: "determiner"
        case .particle: "particle"
        case .preposition: "preposition"
        case .number: "number"
        case .conjunction: "conjunction"
        case .interjection: "interjection"
        case .classifier: "classifier"
        case .idiom: "idiom"
        case .personalName, .placeName, .organizationName: "name"
        default: nil
        }
    }

    static let irregular: [String: String] = [
        "was": "be", "were": "be", "is": "be", "are": "be", "am": "be", "been": "be", "being": "be",
        "had": "have", "has": "have", "did": "do", "does": "do", "done": "do", "went": "go", "gone": "go",
        "saw": "see", "seen": "see", "came": "come", "took": "take", "taken": "take", "made": "make",
        "said": "say", "got": "get", "gotten": "get", "knew": "know", "known": "know", "thought": "think",
        "told": "tell", "found": "find", "gave": "give", "given": "give", "left": "leave", "felt": "feel",
        "brought": "bring", "began": "begin", "begun": "begin", "kept": "keep", "held": "hold", "stood": "stand",
        "heard": "hear", "ran": "run", "sat": "sit", "spoke": "speak", "spoken": "speak", "wrote": "write",
        "written": "write", "met": "meet", "paid": "pay", "lost": "lose", "fell": "fall", "fallen": "fall",
        "ate": "eat", "eaten": "eat", "drank": "drink", "drunk": "drink", "slept": "sleep", "woke": "wake",
        "woken": "wake", "sang": "sing", "sung": "sing", "swam": "swim", "threw": "throw", "thrown": "throw",
        "flew": "fly", "flown": "fly", "drove": "drive", "driven": "drive", "rode": "ride", "ridden": "ride",
        "rose": "rise", "risen": "rise", "chose": "choose", "chosen": "choose", "forgot": "forget",
        "forgotten": "forget", "broke": "break", "broken": "break", "bought": "buy", "caught": "catch",
        "taught": "teach", "fought": "fight", "sought": "seek", "sold": "sell", "sent": "send", "spent": "spend",
        "built": "build", "lent": "lend", "meant": "mean", "led": "lead", "fed": "feed", "fled": "flee",
        "hung": "hang", "struck": "strike", "won": "win", "wore": "wear", "worn": "wear", "tore": "tear",
        "torn": "tear", "hid": "hide", "hidden": "hide", "bit": "bite", "bitten": "bite", "shook": "shake",
        "shaken": "shake", "grew": "grow", "grown": "grow", "drew": "draw", "drawn": "draw", "blew": "blow",
        "blown": "blow", "lay": "lie", "lain": "lie", "laid": "lay", "became": "become", "understood": "understand",
        "men": "man", "women": "woman", "children": "child", "feet": "foot", "teeth": "tooth", "mice": "mouse",
        "people": "person", "geese": "goose", "better": "good", "best": "good", "worse": "bad", "worst": "bad",
    ]

    /// Rule-based lemma for when NaturalLanguage has none (rare words, single-word input).
    public static func fallbackLemma(_ word: String) -> String {
        var w = word.lowercased().replacingOccurrences(of: "’", with: "'")
        if w.hasSuffix("'s") { w.removeLast(2) }
        if let base = irregular[w] { return base }
        func strip(_ suffix: String, _ replacement: String = "", minStem: Int = 3) -> String? {
            guard w.hasSuffix(suffix), w.count - suffix.count >= minStem else { return nil }
            return String(w.dropLast(suffix.count)) + replacement
        }
        if let s = strip("ies", "y") { return s }
        if let s = strip("ied", "y") { return s }
        if let s = strip("sses", "ss") { return s }
        if let s = strip("ing") { return undouble(s) }
        if let s = strip("ed") { return undouble(s) }
        if let s = strip("es", minStem: 3), ["sh", "ch", "x", "z", "s"].contains(where: s.hasSuffix) { return s }
        if !w.hasSuffix("ss"), !w.hasSuffix("us"), !w.hasSuffix("is"), let s = strip("s") { return s }
        return w
    }

    private static func undouble(_ stem: String) -> String {
        let chars = Array(stem)
        if chars.count >= 3, chars[chars.count - 1] == chars[chars.count - 2],
           !"aeiouslz".contains(chars[chars.count - 1]) {
            return String(chars.dropLast())
        }
        return stem
    }
}

/// Where each gloss of a sentence sits in its text.
public enum GlossMatcher {
    public struct Match: Equatable, Sendable {
        public var gloss: Gloss
        public var range: NSRange
    }

    /// Finds glosses in reading order: each one is searched from the end of the previous
    /// match (case- and diacritic-insensitive, whole words). Glosses that are not found
    /// (e.g. a split phrasal verb) are matched on their first word, or skipped.
    public static func match(_ glosses: [Gloss], in sentence: String) -> [Match] {
        let ns = sentence as NSString
        var cursor = 0
        var result: [Match] = []
        for gloss in glosses {
            let candidates = [gloss.surface, gloss.surface.split(separator: " ").first.map(String.init) ?? ""]
            for candidate in candidates where !candidate.isEmpty {
                if let range = find(candidate, in: ns, from: cursor) ?? find(candidate, in: ns, from: 0) {
                    result.append(Match(gloss: gloss, range: range))
                    if range.location >= cursor { cursor = range.location + range.length }
                    break
                }
            }
        }
        return result
    }

    static func find(_ needle: String, in text: NSString, from start: Int) -> NSRange? {
        var searchStart = start
        while searchStart < text.length {
            let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive],
                                   range: NSRange(location: searchStart, length: text.length - searchStart))
            guard range.location != NSNotFound else { return nil }
            let beforeOK = range.location == 0 || !WordLocator.isWordCharacter(text.character(at: range.location - 1))
            let end = range.location + range.length
            let afterOK = end >= text.length || !WordLocator.isWordCharacter(text.character(at: end))
            if beforeOK && afterOK { return range }
            searchStart = range.location + 1
        }
        return nil
    }

    /// The gloss covering UTF-16 `offset`, preferring the shortest (most specific) match.
    public static func gloss(at offset: Int, in matches: [Match]) -> Match? {
        matches
            .filter { NSLocationInRange(offset, $0.range) }
            .min { $0.range.length < $1.range.length }
    }
}

/// Stable 64-bit FNV-1a hash (Swift's `hashValue` changes between launches), for cache keys.
public enum StableHash {
    public static func hex(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
