//
//  SegmentTextView.swift
//  Memora
//
//  Native keyboard typing layer for one virtual notebook segment. It shares
//  the same canonical notebook coordinate space as PencilKit and is recycled
//  with the segment canvas, so typed text survives scrolling and relaunch.
//

import UIKit

protocol SegmentTextViewDelegate: AnyObject {
    func segmentTextViewDidBeginEditing(_ textView: SegmentTextView, segmentID: UUID)
    func segmentTextViewDidEndEditing(_ textView: SegmentTextView, segmentID: UUID)
    func segmentTextViewDidChange(
        _ textView: SegmentTextView,
        segmentID: UUID,
        text: String,
        style: TypedTextStyle
    )
}

@MainActor
final class SegmentTextView: UITextView, UITextViewDelegate {

    private(set) var segmentID: UUID?
    weak var segmentTextDelegate: SegmentTextViewDelegate?

    private var installing = false
    private(set) var currentStyle: TypedTextStyle = .default

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure() {
        backgroundColor = .clear
        isOpaque = false
        isScrollEnabled = false
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        bounces = false
        // Safe, unlike the same line on a PKCanvasView subclass: `UITextView`
        // does not itself conform to `UITextViewDelegate`, so nothing here
        // forwards a callback back into UIKit's own implementation of it. See
        // SegmentCanvasDelegateProxy for the case where it is not safe.
        delegate = self

        // Mirrors the approved HTML typing layer.
        textContainerInset = UIEdgeInsets(top: 60, left: 86, bottom: 120, right: 72)
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false

        autocorrectionType = .yes
        spellCheckingType = .yes
        smartDashesType = .yes
        smartQuotesType = .yes
        smartInsertDeleteType = .yes
        keyboardDismissMode = .interactive

        // The outer UIScrollView owns notebook scrolling. Disabling this pan
        // recognizer lets a one-finger drag fall through to the notebook while
        // taps still place the insertion point when typing mode is active.
        panGestureRecognizer.isEnabled = false
    }

    func bind(
        segmentID: UUID,
        text: String,
        style: TypedTextStyle,
        isTypingMode: Bool,
        inkColor: UIColor
    ) {
        self.segmentID = segmentID
        installing = true
        if self.text != text { self.text = text }
        apply(style: style, inkColor: inkColor, preserveSelection: true)
        installing = false
        setTypingMode(isTypingMode)
    }

    func unbind() {
        resignFirstResponder()
        segmentID = nil
        installing = true
        text = ""
        currentStyle = .default
        installing = false
        setTypingMode(false)
    }

    func setTypingMode(_ enabled: Bool) {
        isEditable = enabled
        isSelectable = enabled
        isUserInteractionEnabled = enabled
        if !enabled { resignFirstResponder() }
    }

    func apply(style: TypedTextStyle, inkColor: UIColor, preserveSelection: Bool = true) {
        currentStyle = style
        let selection = selectedRange
        let font = style.family.font(
            size: CGFloat(style.size),
            bold: style.bold,
            italic: style.italic
        )

        // The line has to follow the font. Pinning min and max line height to
        // a constant 38 meant every size above that had nowhere to grow into,
        // so the glyphs were squeezed back onto a 38-unit line and the size
        // control looked broken.
        //
        // Snapping to whole multiples of the rule keeps typed text sitting on
        // the ruled lines instead of drifting between them, which is what the
        // handwriting layer does by construction.
        let rule = NotebookGeometry.ruleHeight
        let needed = font.lineHeight * 1.08
        let lineHeight = max(rule, (needed / rule).rounded(.up) * rule)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 0
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: inkColor,
            .underlineStyle: style.underline ? NSUnderlineStyle.single.rawValue : 0,
            .paragraphStyle: paragraph
        ]

        typingAttributes = attributes
        if !text.isEmpty {
            let mutable = NSMutableAttributedString(string: text, attributes: attributes)
            attributedText = mutable
            if preserveSelection {
                let safeLocation = min(selection.location, mutable.length)
                let safeLength = min(selection.length, mutable.length - safeLocation)
                selectedRange = NSRange(location: safeLocation, length: safeLength)
            }
        }
    }

    // MARK: UITextViewDelegate

    func textViewDidBeginEditing(_ textView: UITextView) {
        guard let segmentID else { return }
        segmentTextDelegate?.segmentTextViewDidBeginEditing(self, segmentID: segmentID)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        guard let segmentID else { return }
        segmentTextDelegate?.segmentTextViewDidEndEditing(self, segmentID: segmentID)
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !installing, let segmentID else { return }
        segmentTextDelegate?.segmentTextViewDidChange(
            self,
            segmentID: segmentID,
            text: textView.text ?? "",
            style: currentStyle
        )
    }
}
