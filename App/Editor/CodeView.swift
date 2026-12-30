import AgentCore
import AppKit
import SwiftUI

/// 写代码用的文字框：系统自带的 NSTextView，加上行号、高亮和自动缩进。
struct CodeView: NSViewRepresentable {
    let editor: EditorModel

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        // 自己搭好旧的排版系统：行号要靠 NSLayoutManager 找每一行的位置。
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = false
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = CodeTextView(frame: .zero, textContainer: container)
        view.configure()
        view.string = editor.text
        view.delegate = context.coordinator
        scroll.documentView = view

        let ruler = LineNumberView(textView: view)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        editor.textView = view
        context.coordinator.highlight(view, language: editor.language)
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(editor: editor) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private let editor: EditorModel

        init(editor: EditorModel) { self.editor = editor }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? CodeTextView else { return }
            editor.textChanged(to: view.string)
            highlight(view, language: editor.language)
        }

        /// 颜色只是画上去的，不算改动，不进撤销记录。
        func highlight(_ view: CodeTextView, language: ScriptLanguage) {
            guard let layout = view.layoutManager else { return }
            let text = view.string
            let whole = NSRange(location: 0, length: (text as NSString).length)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
            // 特别长的文件就不上色了，免得每敲一个字都要等。
            guard whole.length < 200_000 else { return }
            for token in SyntaxHighlighter(language).tokens(in: text) {
                layout.addTemporaryAttribute(.foregroundColor, value: Self.color(token.kind), forCharacterRange: token.range)
            }
        }

        private static func color(_ kind: SyntaxHighlighter.Kind) -> NSColor {
            switch kind {
            case .comment: return .secondaryLabelColor
            case .string: return .systemRed
            case .variable: return .systemTeal
            case .number: return .systemBlue
            case .keyword: return .systemPink
            }
        }
    }
}

final class CodeTextView: NSTextView {
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    func configure() {
        font = Self.codeFont
        textColor = .textColor
        backgroundColor = .textBackgroundColor
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        // 系统会把引号、破折号换成好看的，也会自动改字，在代码里都会出错。
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        inlinePredictionType = .no
        setAccessibilityIdentifier("editor.text")

        textContainerInset = NSSize(width: 4, height: 8)
        isVerticallyResizable = true
        isHorizontallyResizable = true
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        autoresizingMask = [.width]
        // 制表符按 4 个字宽显示。
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = " ".size(withAttributes: [.font: Self.codeFont]).width * 4
        defaultParagraphStyle = paragraph
        typingAttributes = [.font: Self.codeFont, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
    }

    /// 换行后接着上一行的缩进。
    override func insertNewline(_ sender: Any?) {
        let text = string as NSString
        let line = text.substring(with: text.lineRange(for: NSRange(location: selectedRange().location, length: 0)))
        let typed = selectedRange().location - text.lineRange(for: NSRange(location: selectedRange().location, length: 0)).location
        let indent = line.prefix { $0 == " " || $0 == "\t" }.prefix(typed)
        super.insertNewline(sender)
        if !indent.isEmpty { insertText(String(indent), replacementRange: selectedRange()) }
    }

    /// 从网页或聊天里拷来的常带着看不见的空格，粘贴时换成普通空格，不然脚本会报奇怪的错。
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string || type == .init("NSStringPboardType"), let text = pasteboard.string(forType: .string) else {
            return super.readSelection(from: pasteboard, type: type)
        }
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ")
        guard clean != text else { return super.readSelection(from: pasteboard, type: type) }
        insertText(clean, replacementRange: selectedRange())
        return true
    }
}

/// 左边的行号。
final class LineNumberView: NSRulerView {
    private weak var codeView: NSTextView?
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    init(textView: NSTextView) {
        codeView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 40
        // 新系统默认不裁剪，不设的话会画到文字上去。
        clipsToBounds = true
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSText.didChangeNotification, object: textView)
        textView.enclosingScrollView?.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: textView.enclosingScrollView?.contentView
        )
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("不从文件里载入") }

    @objc private func refresh() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) { drawHashMarksAndLabels(in: dirtyRect) }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let view = codeView, let layout = view.layoutManager, let container = view.textContainer else { return }
        let text = view.string as NSString
        let visible = layout.glyphRange(forBoundingRect: view.visibleRect, in: container)
        let first = layout.characterIndexForGlyph(at: visible.location)
        var number = 1
        text.enumerateSubstrings(in: NSRange(location: 0, length: first), options: [.byLines, .substringNotRequired]) { _, _, _, _ in number += 1 }

        let offset = convert(NSPoint.zero, from: view).y + view.textContainerOrigin.y
        var index = first
        let end = NSMaxRange(layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil))
        while index <= end, index < text.length {
            let line = text.lineRange(for: NSRange(location: index, length: 0))
            let glyph = layout.glyphIndexForCharacter(at: line.location)
            draw(number, at: layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil), offset: offset)
            number += 1
            index = NSMaxRange(line)
        }
        // 最后的空行没有字，要单独算。
        if index >= text.length, layout.extraLineFragmentTextContainer != nil { draw(number, at: layout.extraLineFragmentRect, offset: offset) }
    }

    private func draw(_ number: Int, at fragment: NSRect, offset: CGFloat) {
        let label = "\(number)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.tertiaryLabelColor]
        let size = label.size(withAttributes: attributes)
        label.draw(
            at: NSPoint(x: ruleThickness - size.width - 8, y: fragment.minY + offset + (fragment.height - size.height) / 2),
            withAttributes: attributes
        )
    }
}
