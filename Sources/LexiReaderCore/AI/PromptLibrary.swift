import Foundation

/// Prompt templates from `Resources/Prompts` (the same files `tools/lexi.py` uses for the
/// subscription workflow), with `{{NAME}}` placeholders.
public enum PromptLibrary {
    public static func template(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("missing prompt \(name)")
            return ""
        }
        return text
    }

    public static func fill(_ template: String, _ values: [String: String]) -> String {
        values.reduce(template) { $0.replacingOccurrences(of: "{{\($1.key)}}", with: $1.value) }
    }

    /// Level guide section ("## B1" … next "## ") from levels.md.
    public static func levelGuide(_ level: String) -> String {
        let text = template("levels")
        var sections: [String: String] = [:]
        var current: String?
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                if let current { sections[current] = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
                current = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                lines = []
            } else {
                lines.append(line)
            }
        }
        if let current { sections[current] = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        return sections[level] ?? sections["B1"] ?? ""
    }

    static func languageName(_ code: String) -> String {
        switch code {
        case "uk": "Ukrainian"
        case "ru": "Russian"
        default: "English"
        }
    }

    public static func adaptationSystem(level: String, sourceLanguage: String) -> String {
        let task = sourceLanguage == "en"
            ? (level == Edition.originalLevel
                ? "Take the English text as it is, split it into sentences, and add Ukrainian and Russian translations, word glosses and lexicon entries."
                : "Rewrite the English text for the target level, then add Ukrainian and Russian translations, word glosses and lexicon entries.")
            : "Translate the \(languageName(sourceLanguage)) text into English adapted to the target level, then add Ukrainian and Russian translations of your English sentences, word glosses and lexicon entries."
        return fill(template("adapt-system"), [
            "TASK": task,
            "LEVEL": level,
            "LEVEL_GUIDE": levelGuide(level),
            "FUNCTION_WORDS": LexiBookValidator.promptFunctionWords.joined(separator: ", "),
        ])
    }

    public static func adaptationChunk(_ chunk: PreparationChunk, document: SourceDocument, level: String, knownKeys: [String]) -> String {
        fill(template("adapt-chunk"), [
            "CHUNK_ID": chunk.id,
            "TITLE": document.title,
            "SOURCE_LANGUAGE_NAME": languageName(document.language),
            "LEVEL": level,
            "KNOWN_KEYS": knownKeys.isEmpty ? "(none yet)" : knownKeys.joined(separator: "\n"),
            "SOURCE": chunk.source,
        ])
    }

    public static func wordDetails(word: String, sentence: String) -> String {
        fill(template("word-details"), ["WORD": word, "SENTENCE": sentence])
    }

    public static func wordQuick(word: String, sentence: String) -> String {
        fill(template("word-quick"), ["WORD": word, "SENTENCE": sentence])
    }

    public static func sentence(_ sentence: String) -> String {
        fill(template("sentence"), ["SENTENCE": sentence])
    }
}
