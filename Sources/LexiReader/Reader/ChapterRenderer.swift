import UIKit
import SwiftUI
import LexiReaderCore

/// Colors of a reader theme. "system" follows iOS light/dark through dynamic colors.
struct ThemeColors {
    var background: UIColor
    var text: UIColor
    var secondary: UIColor
    var accent: UIColor

    static func make(_ theme: ReaderTheme, custom: String) -> ThemeColors {
        let accent = UIColor.tintColor
        switch theme {
        case .system: return ThemeColors(background: .systemBackground, text: .label, secondary: .secondaryLabel, accent: accent)
        case .light: return ThemeColors(background: .white, text: UIColor(hex: "#1B1B1B"), secondary: UIColor(hex: "#6B6B70"), accent: accent)
        case .sepia: return ThemeColors(background: UIColor(hex: "#F4ECD8"), text: UIColor(hex: "#4F3F2F"), secondary: UIColor(hex: "#8B7358"), accent: UIColor(hex: "#B5651D"))
        case .gray: return ThemeColors(background: UIColor(hex: "#E4E4E1"), text: UIColor(hex: "#262626"), secondary: UIColor(hex: "#5F5F5C"), accent: accent)
        case .dark: return ThemeColors(background: UIColor(hex: "#1C1C1E"), text: UIColor(hex: "#E5E5E7"), secondary: UIColor(hex: "#9C9CA1"), accent: UIColor(hex: "#7DA7FF"))
        case .black: return ThemeColors(background: .black, text: UIColor(hex: "#CFCFCF"), secondary: UIColor(hex: "#8A8A8E"), accent: UIColor(hex: "#7DA7FF"))
        case .custom:
            let background = UIColor(hex: custom)
            let dark = background.luminance < 0.45
            return ThemeColors(background: background,
                               text: dark ? UIColor(hex: "#ECECEC") : UIColor(hex: "#1E1E1E"),
                               secondary: dark ? UIColor(hex: "#A5A5A5") : UIColor(hex: "#5E5E5E"),
                               accent: dark ? UIColor(hex: "#7DA7FF") : accent)
        }
    }

    /// Whether the content is dark (for status bar and bar materials).
    func isDark(in traits: UITraitCollection) -> Bool {
        background.resolvedColor(with: traits).luminance < 0.45
    }
}

extension UIColor {
    convenience init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var luminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

extension NSAttributedString.Key {
    /// "paragraphIndex.sentenceIndex" on the English text of each sentence.
    static let lexiSentence = NSAttributedString.Key("lexiSentence")
    /// Paragraph index on translation lines.
    static let lexiTranslation = NSAttributedString.Key("lexiTranslation")
}

/// Everything that changes how a chapter is laid out.
struct RenderOptions: Equatable {
    var font: ReaderFont
    var fontSize: CGFloat
    var lineSpacing: CGFloat
    var paragraphSpacing: CGFloat
    var layout: TranslationLayout
    var language: TranslationLanguage
    var translationScale: CGFloat
    var justify: Bool
    var markSaved: Bool
    var theme: ReaderTheme
    var customBackground: String
    var savedForms: Set<String>
}

struct RenderedChapter {
    var text: NSAttributedString
    /// Location of each paragraph's English text (for scrolling and the visible position).
    var paragraphStarts: [Int]
}

enum ChapterRenderer {
    static func render(_ chapter: Chapter, options: RenderOptions, showTranslations: Bool) -> RenderedChapter {
        let colors = ThemeColors.make(options.theme, custom: options.customBackground)
        let result = NSMutableAttributedString()
        let body = options.font.uiFont(size: options.fontSize)
        let lineHeight = max(1.0, options.lineSpacing)

        func style(alignment: NSTextAlignment, spacing: CGFloat, indent: CGFloat = 0) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = lineHeight
            style.paragraphSpacing = spacing
            style.alignment = alignment
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            style.hyphenationFactor = options.justify ? 0.9 : 0.2
            return style
        }

        let alignment: NSTextAlignment = options.justify ? .justified : .natural
        let paragraphGap = options.fontSize * options.paragraphSpacing
        let translationFont = options.font.uiFont(size: options.fontSize * options.translationScale)

        // Chapter title (English, and the translation under it).
        let titleFont = options.font.uiFont(size: options.fontSize * 1.35, bold: true)
        result.append(NSAttributedString(string: chapter.title(in: "en") + "\n", attributes: [
            .font: titleFont, .foregroundColor: colors.text,
            .paragraphStyle: style(alignment: .center, spacing: showTranslations ? 4 : paragraphGap * 1.6),
        ]))
        if showTranslations, let title = chapter.title[options.language.rawValue], title != chapter.title(in: "en") {
            result.append(NSAttributedString(string: title + "\n", attributes: [
                .font: translationFont, .foregroundColor: colors.secondary,
                .paragraphStyle: style(alignment: .center, spacing: paragraphGap * 1.6),
            ]))
        }

        var starts: [Int] = []
        for (pIndex, paragraph) in chapter.paragraphs.enumerated() {
            starts.append(result.length)
            let isHeading = paragraph.kind == .heading
            let isQuote = paragraph.kind == .quote
            var font = isHeading ? options.font.uiFont(size: options.fontSize * 1.1, bold: true) : body
            if isQuote, let italic = font.fontDescriptor.withSymbolicTraits(.traitItalic) { font = UIFont(descriptor: italic, size: font.pointSize) }
            let hasTranslation = showTranslations && paragraph.translation(options.language) != nil
            let paragraphStyle = style(alignment: isHeading || isQuote ? .center : alignment,
                                       spacing: hasTranslation ? options.fontSize * 0.35 : paragraphGap)
            for (sIndex, sentence) in paragraph.sentences.enumerated() {
                if sIndex > 0 {
                    result.append(NSAttributedString(string: " ", attributes: [.font: font, .paragraphStyle: paragraphStyle]))
                }
                let text = NSMutableAttributedString(string: sentence.en, attributes: [
                    .font: font, .foregroundColor: colors.text, .paragraphStyle: paragraphStyle,
                    .lexiSentence: "\(pIndex).\(sIndex)" as NSString,
                ])
                if options.markSaved && !options.savedForms.isEmpty {
                    for word in WordLocator.words(in: sentence.en) {
                        let lower = word.text.lowercased()
                        if options.savedForms.contains(lower) || options.savedForms.contains(Lemmatizer.fallbackLemma(lower)) {
                            text.addAttributes([
                                .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                                .underlineColor: colors.accent,
                            ], range: word.range)
                        }
                    }
                }
                result.append(text)
            }
            result.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraphStyle]))

            if hasTranslation, let translation = paragraph.translation(options.language) {
                let translationStyle = style(alignment: isHeading || isQuote ? .center : .natural, spacing: paragraphGap)
                result.append(NSAttributedString(string: translation + "\n", attributes: [
                    .font: translationFont, .foregroundColor: colors.secondary, .paragraphStyle: translationStyle,
                    .lexiTranslation: NSNumber(value: pIndex),
                ]))
            }
        }
        return RenderedChapter(text: result, paragraphStarts: starts)
    }
}
