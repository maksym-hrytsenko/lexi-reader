import SwiftUI
import UIKit
import LexiReaderCore

/// One chapter in a scrolling UITextView (TextKit 1, so taps map to characters reliably).
/// A tap on an English word selects it; a long press on a sentence asks for its translation.
/// Translation lines (optional parallel mode) are not tappable.
struct ChapterTextView: UIViewRepresentable {
    let reader: ReaderModel
    let options: RenderOptions
    let showTranslations: Bool
    let horizontalInset: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(reader: reader) }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = false
        textView.backgroundColor = .clear
        textView.alwaysBounceVertical = true
        textView.layoutManager.allowsNonContiguousLayout = true
        textView.textContainer.lineFragmentPadding = 0
        textView.delegate = context.coordinator
        textView.adjustsFontForContentSizeCategory = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        tap.require(toFail: longPress)
        textView.addGestureRecognizer(longPress)
        textView.addGestureRecognizer(tap)
        context.coordinator.textView = textView
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        let coordinator = context.coordinator
        textView.textContainerInset = UIEdgeInsets(top: topInset, left: horizontalInset, bottom: bottomInset + 60, right: horizontalInset)
        let signature = Signature(chapter: reader.chapterIndex, options: options, showTranslations: showTranslations)
        if coordinator.signature != signature {
            let keepParagraph = coordinator.signature?.chapter == signature.chapter ? reader.paragraphIndex : nil
            coordinator.signature = signature
            coordinator.rendered = ChapterRenderer.render(reader.chapter, options: options, showTranslations: showTranslations)
            textView.attributedText = coordinator.rendered?.text
            coordinator.selectionRange = nil
            coordinator.passageRange = nil
            if let keepParagraph {
                coordinator.scroll(to: keepParagraph, animated: false)
            } else {
                coordinator.scroll(to: reader.scrollRequest.paragraph, animated: false)
                coordinator.handledToken = reader.scrollRequest.token
            }
        }
        if coordinator.handledToken != reader.scrollRequest.token {
            coordinator.handledToken = reader.scrollRequest.token
            coordinator.scroll(to: reader.scrollRequest.paragraph, animated: false, highlight: reader.scrollRequest.highlight)
        }
        coordinator.showSelection(reader.selection, passage: reader.passage,
                                  colors: ThemeColors.make(options.theme, custom: options.customBackground))
    }

    struct Signature: Equatable {
        var chapter: Int
        var options: RenderOptions
        var showTranslations: Bool
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        let reader: ReaderModel
        weak var textView: UITextView?
        var rendered: RenderedChapter?
        var signature: Signature?
        var handledToken = 0
        var selectionRange: NSRange?
        var passageRange: NSRange?
        private var isRestoring = false

        init(reader: ReaderModel) {
            self.reader = reader
        }

        // MARK: Tap → word

        /// The English sentence under a point: its paragraph/sentence indices, its range in the text
        /// and the character offset inside it.
        private struct Hit {
            var paragraph: Int
            var sentence: Int
            var range: NSRange
            var offset: Int
        }

        private func hit(at location: CGPoint) -> Hit? {
            guard let textView, let storage = textView.attributedText, storage.length > 0 else { return nil }
            let layout = textView.layoutManager
            var point = location
            point.x -= textView.textContainerInset.left
            point.y -= textView.textContainerInset.top
            let glyph = layout.glyphIndex(for: point, in: textView.textContainer)
            let glyphRect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textView.textContainer)
            guard glyphRect.insetBy(dx: -6, dy: -4).contains(point) else { return nil }
            let index = layout.characterIndexForGlyph(at: glyph)
            var sentenceRange = NSRange()
            // The longest range: saved-word underlines split the attribute runs inside a sentence.
            guard index < storage.length,
                  let ref = storage.attribute(.lexiSentence, at: index, longestEffectiveRange: &sentenceRange,
                                              in: NSRange(location: 0, length: storage.length)) as? String else { return nil }
            let parts = ref.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            return Hit(paragraph: parts[0], sentence: parts[1], range: sentenceRange, offset: index - sentenceRange.location)
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            // A tap anywhere hides an open sentence translation.
            if reader.passage != nil { reader.passage = nil }
            guard let hit = hit(at: gesture.location(in: textView)) else {
                reader.selection = nil
                return
            }
            let sentence = reader.chapter.paragraphs[hit.paragraph].sentences[hit.sentence]
            guard let word = WordLocator.word(in: sentence.en, at: hit.offset) else {
                reader.selection = nil
                return
            }
            UISelectionFeedbackGenerator().selectionChanged()
            reader.selection = WordSelection(chapter: reader.chapterIndex, paragraph: hit.paragraph, sentence: hit.sentence, word: word)
            selectionRange = NSRange(location: hit.range.location + word.range.location, length: word.range.length)
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let hit = hit(at: gesture.location(in: textView)) else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            reader.selection = nil
            reader.passage = PassageSelection(chapter: reader.chapterIndex, paragraph: hit.paragraph, sentence: hit.sentence)
            passageRange = hit.range
        }

        func showSelection(_ selection: WordSelection?, passage: PassageSelection?, colors: ThemeColors) {
            guard let textView else { return }
            let storage = textView.textStorage
            storage.beginEditing()
            storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
            if passage != nil, let range = passageRange, NSMaxRange(range) <= storage.length {
                storage.addAttribute(.backgroundColor, value: colors.accent.withAlphaComponent(0.12), range: range)
            } else if passage == nil {
                passageRange = nil
            }
            if selection != nil, let range = selectionRange, NSMaxRange(range) <= storage.length {
                storage.addAttribute(.backgroundColor, value: colors.accent.withAlphaComponent(0.22), range: range)
            } else if selection == nil {
                selectionRange = nil
            }
            storage.endEditing()
        }

        // MARK: Scrolling

        func scroll(to paragraph: Int, animated: Bool, highlight: String? = nil) {
            guard let textView, let rendered else { return }
            isRestoring = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let layout = textView.layoutManager
                var offset: CGFloat = 0
                if paragraph > 0, rendered.paragraphStarts.indices.contains(paragraph) {
                    let location = rendered.paragraphStarts[paragraph]
                    layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: location + 1))
                    let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
                    offset = layout.boundingRect(forGlyphRange: glyphs, in: textView.textContainer).minY
                }
                let maxOffset = max(0, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
                textView.setContentOffset(CGPoint(x: 0, y: min(offset, maxOffset) - textView.adjustedContentInset.top), animated: animated)
                if let highlight { self.flash(highlight, in: paragraph) }
                self.isRestoring = false
            }
        }

        private func flash(_ text: String, in paragraph: Int) {
            guard let textView, let rendered, rendered.paragraphStarts.indices.contains(paragraph) else { return }
            let storage = textView.textStorage
            let start = rendered.paragraphStarts[paragraph]
            let end = paragraph + 1 < rendered.paragraphStarts.count ? rendered.paragraphStarts[paragraph + 1] : storage.length
            let range = (storage.string as NSString).range(of: text, options: [.caseInsensitive, .diacriticInsensitive],
                                                           range: NSRange(location: start, length: end - start))
            guard range.location != NSNotFound else { return }
            storage.addAttribute(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(0.45), range: range)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                storage.removeAttribute(.backgroundColor, range: range)
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isRestoring, let textView, let rendered else { return }
            let y = scrollView.contentOffset.y + scrollView.adjustedContentInset.top - textView.textContainerInset.top + 8
            let point = CGPoint(x: 10, y: max(0, y))
            let glyph = textView.layoutManager.glyphIndex(for: point, in: textView.textContainer)
            let character = textView.layoutManager.characterIndexForGlyph(at: glyph)
            var paragraph = 0
            for (index, start) in rendered.paragraphStarts.enumerated() where start <= character { paragraph = index }
            reader.visibleParagraphChanged(paragraph)
            let bottom = scrollView.contentOffset.y + scrollView.bounds.height
            let atEnd = bottom >= scrollView.contentSize.height - 120
            if reader.isAtChapterEnd != atEnd { reader.isAtChapterEnd = atEnd }
        }
    }
}
