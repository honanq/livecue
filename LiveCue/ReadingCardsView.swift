import SwiftUI
import UIKit
import CueCore

@MainActor
struct ReadingCardsView: UIViewRepresentable {
    let cards: [CueCard]
    let fontSize: Double
    let mainOffset: Int
    let activeOffset: Int
    let activeAnswerID: UUID?
    let followEnabled: Bool
    let followRevision: Int
    var isParked = false
    var scrollIdentifier: String? = nil
    var onSeek: ((String, Int) -> Bool)? = nil
    let onManualScroll: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> ReadingCardsScrollView {
        ReadingCardsScrollView()
    }

    func updateUIView(_ view: ReadingCardsScrollView, context: Context) {
        view.accessibilityIdentifier = scrollIdentifier
        view.onSeek = onSeek
        view.onManualScroll = onManualScroll
        view.apply(cards: cards, fontSize: fontSize, mainOffset: mainOffset,
                   activeOffset: activeOffset, activeAnswerID: activeAnswerID,
                   followEnabled: followEnabled, followRevision: followRevision,
                   reduceMotion: reduceMotion, isParked: isParked)
    }
}

/// Normalized characters are matching units, never indices into the displayed UTF-16 text.
struct CueTextUTF16Map {
    private var readEnds = [0]
    private var readingStarts: [Int] = []
    private let sourceLength: Int

    init(_ source: String) {
        sourceLength = source.utf16.count
        var normalized = ""
        var starts: [Int] = []
        var ends: [Int] = []
        var utf16 = 0
        for character in source {
            let raw = String(character)
            let end = utf16 + raw.utf16.count
            for scalar in CueText.normalized(raw).unicodeScalars {
                normalized.unicodeScalars.append(scalar)
                starts.append(utf16)
                ends.append(end)
            }
            utf16 = end
        }
        // Filtering can join scalars into one grapheme, so count after joining, like CueText.
        var scalarIndex = 0
        for character in normalized {
            readingStarts.append(starts[scalarIndex])
            scalarIndex += character.unicodeScalars.count
            readEnds.append(ends[scalarIndex - 1])
        }
    }

    var normalizedCount: Int { readingStarts.count }

    /// First matching unit whose source grapheme hasn't ended yet. Ignored characters seek forward.
    func normalizedOffset(atUTF16 utf16: Int) -> Int? {
        guard (0..<sourceLength).contains(utf16), normalizedCount > 0 else { return nil }
        return (readEnds.firstIndex(where: { $0 > utf16 }) ?? normalizedCount) - 1
    }

    func readUTF16Offset(_ normalizedOffset: Int) -> Int {
        readEnds[min(max(0, normalizedOffset), normalizedCount)]
    }

    func readingUTF16Offset(_ normalizedOffset: Int) -> Int {
        let offset = min(max(0, normalizedOffset), normalizedCount)
        return offset < normalizedCount ? readingStarts[offset] : (normalizedCount == 0 ? 0 : sourceLength)
    }
}

@MainActor
final class ReadingCardView: UIView {
    let card: CueCard
    let textView = UITextView(usingTextLayoutManager: false)
    let sourceMap: CueTextUTF16Map
    private let marker = UIView()
    private var fontSize: CGFloat = 0
    private var isCurrent = false
    private var readEnd = -1
    private var measuredWidth: CGFloat = -1
    private var measuredHeight: CGFloat = 0

    private static var ink: UIColor { UIColor(red: 0.10, green: 0.16, blue: 0.14, alpha: 1) }
    private static var accent: UIColor { UIColor(red: 0.12, green: 0.39, blue: 0.30, alpha: 1) }

    init(card: CueCard) {
        self.card = card
        sourceMap = CueTextUTF16Map(card.text)
        super.init(frame: .zero)
        layer.cornerRadius = 25
        layer.borderWidth = 1
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = false
        textView.isUserInteractionEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.contentInset = .zero
        textView.isAccessibilityElement = true
        textView.accessibilityTraits = .staticText
        textView.accessibilityLabel = card.text
        marker.backgroundColor = Self.accent
        marker.layer.cornerRadius = 2
        marker.isAccessibilityElement = false
        addSubview(textView)
        addSubview(marker)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(fontSize: CGFloat, isCurrent: Bool, normalizedOffset: Int) {
        if self.fontSize != fontSize || self.isCurrent != isCurrent {
            self.fontSize = fontSize
            self.isCurrent = isCurrent
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = fontSize * 0.24
            textView.attributedText = NSAttributedString(string: card.text, attributes: [
                .font: UIFont.systemFont(ofSize: fontSize, weight: isCurrent ? .semibold : .regular),
                .paragraphStyle: paragraph
            ])
            backgroundColor = UIColor.white.withAlphaComponent(isCurrent ? 1 : 0.62)
            layer.borderColor = Self.accent.withAlphaComponent(isCurrent ? 0.15 : 0).cgColor
            marker.isHidden = !isCurrent
            measuredWidth = -1
            readEnd = -1
        }
        let end = sourceMap.readUTF16Offset(normalizedOffset)
        if end != readEnd {
            let storage = textView.textStorage
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: Self.ink.withAlphaComponent(isCurrent ? 1 : 0.78),
                                 range: NSRange(location: 0, length: storage.length))
            if end > 0 {
                storage.addAttribute(.foregroundColor, value: Self.ink.withAlphaComponent(0.48),
                                     range: NSRange(location: 0, length: end))
            }
            storage.endEditing()
            readEnd = end
        }
        assert(textView.textStorage.string == card.text, "Styling must never rewrite the script")
    }

    func height(for width: CGFloat) -> CGFloat {
        let textWidth = max(1, width - 48)
        if measuredWidth != width {
            textView.frame = CGRect(x: 24, y: 24, width: textWidth, height: 1)
            measuredHeight = ceil(textView.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height) + 48
            measuredWidth = width
        }
        textView.frame = CGRect(x: 24, y: 24, width: textWidth, height: max(1, measuredHeight - 48))
        marker.frame = CGRect(x: 1, y: (measuredHeight - 40) / 2, width: 4, height: 40)
        return measuredHeight
    }

    /// TextKit's actual wrapped line, in this card's coordinate space.
    func readingLineRect(normalizedOffset: Int) -> CGRect {
        readingLineRect(utf16: sourceMap.readingUTF16Offset(normalizedOffset))
    }

    func normalizedOffset(at point: CGPoint) -> Int? {
        let location = convert(point, to: textView)
        guard textView.bounds.contains(location), sourceMap.normalizedCount > 0 else { return nil }
        let inset = textView.textContainerInset
        let p = CGPoint(x: location.x - inset.left, y: location.y - inset.top)
        let manager = textView.layoutManager, container = textView.textContainer
        manager.ensureLayout(for: container)
        let glyph = manager.glyphIndex(for: p, in: container)
        guard glyph < manager.numberOfGlyphs else { return nil }
        var line = NSRange()
        // TextKit returns the *nearest* glyph even outside the drawn line.
        guard manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &line).contains(p),
              manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(p)
        else { return nil }
        let utf16 = manager.characterIndexForGlyph(at: glyph)
        let end = NSMaxRange(manager.characterRange(forGlyphRange: line, actualGlyphRange: nil))
        // A line-ending control glyph or trailing spaces may occupy a large, visually empty rect.
        let text = textView.textStorage.string as NSString
        guard utf16 < end, end <= text.length,
              text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: [],
                                    range: NSRange(location: utf16, length: end - utf16)).location != NSNotFound
        else { return nil }
        return sourceMap.normalizedOffset(atUTF16: utf16)
    }

    func character(atY y: CGFloat) -> Int? {
        let manager = textView.layoutManager
        manager.ensureLayout(for: textView.textContainer)
        guard manager.numberOfGlyphs > 0 else { return nil }
        let point = CGPoint(x: 0, y: max(0, y - textView.frame.minY))
        let glyph = manager.glyphIndex(for: point, in: textView.textContainer)
        return manager.characterIndexForGlyph(at: min(glyph, manager.numberOfGlyphs - 1))
    }

    func readingLineRect(utf16: Int) -> CGRect {
        let manager = textView.layoutManager
        manager.ensureLayout(for: textView.textContainer)
        guard manager.numberOfGlyphs > 0 else { return CGRect(x: 24, y: 24, width: 1, height: fontSize) }
        let glyph: Int
        if utf16 >= textView.textStorage.length {
            glyph = manager.numberOfGlyphs - 1
        } else {
            glyph = manager.glyphIndexForCharacter(at: utf16)
        }
        let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let inset = textView.textContainerInset
        return textView.convert(rect.offsetBy(dx: inset.left, dy: inset.top), to: self)
    }
}

@MainActor
final class ReadingCardsScrollView: UIScrollView, UIScrollViewDelegate {
    var onSeek: ((String, Int) -> Bool)?
    var onManualScroll: (() -> Void)?
    private var manualScrollGeneration = 0
    private var pendingSeek: (card: ReadingCardView, offset: Int)?
    private(set) var cardViews: [ReadingCardView] = []
    private(set) var isFollowPaused = false
    private var cards: [CueCard] = []
    private var followEnabled = false
    private var followRevision: Int?
    private var reduceMotion = false
    private var isParked = false
    private var readingOffset = 0
    private var pendingCardTop = false
    private var forceFollow = false
    private var positionImmediately = false
    private var animatingFollow = false
    private var manualAnchor: (card: ReadingCardView, utf16: Int, distance: CGFloat)?
    private var lastSize = CGSize.zero
    private var lastLine: CGRect?
    private var lastFontSize: CGFloat = 0

    init() {
        super.init(frame: .zero)
        delegate = self
        backgroundColor = UIColor(red: 0.95, green: 0.96, blue: 0.94, alpha: 1)
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = true
        showsHorizontalScrollIndicator = false
        isDirectionalLockEnabled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        tap.numberOfTapsRequired = 2
        tap.numberOfTouchesRequired = 1
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        addGestureRecognizer(tap)
    }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        seekFromTap(at: tap.location(in: self))
    }

    @discardableResult
    func seekFromTap(at point: CGPoint) -> Bool {
        guard isFollowPaused || !followEnabled, !isDragging,
              panGestureRecognizer.state != .began, panGestureRecognizer.state != .changed,
              let onSeek, bounds.contains(point),
              let card = cardViews.first(where: { $0.frame.contains(point) }),
              let offset = card.normalizedOffset(at: convert(point, to: card)) else { return false }
        let revision = followRevision
        guard onSeek(card.card.id, offset) else { return false }
        manualScrollGeneration &+= 1
        manualAnchor = nil
        stopNativeScroll()
        isFollowPaused = false
        followEnabled = true
        guard cardViews.contains(where: { $0 === card }) else { return true }
        pendingSeek = revision == followRevision ? (card, offset) : nil
        pendingCardTop = false
        if card === cardViews.first { readingOffset = offset }
        card.apply(fontSize: lastFontSize, isCurrent: card === cardViews.first, normalizedOffset: offset)
        forceFollow = true
        followLine(in: card, at: offset, immediately: true)
        return true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(cards: [CueCard], fontSize: Double, mainOffset: Int, activeOffset: Int,
               activeAnswerID: UUID?, followEnabled: Bool, followRevision: Int,
               reduceMotion: Bool, isParked: Bool = false) {
        // Pane follow revisions advance with wrapping arithmetic. A queued older snapshot can't undo a seek.
        if let last = self.followRevision, (followRevision &- last) < 0 { return }
        let deck = Array(cards.prefix(5))
        let firstChanged = self.cards.first?.id != deck.first?.id
        let revisionChanged = self.followRevision != followRevision
        let incomingOffset = deck.first?.isAnswer == true ? activeOffset : mainOffset
        let committingSeek = pendingSeek != nil
        if let seek = pendingSeek, deck == self.cards, !revisionChanged,
           !followEnabled || deck.first != seek.card.card || incomingOffset != seek.offset {
            // A pre-tap SwiftUI snapshot must not briefly restore the old card or reading line.
            return
        }
        pendingSeek = nil
        let resumed = !self.followEnabled && followEnabled
        let parking = !self.isParked && isParked
        let activating = self.isParked && !isParked
        let size = CGFloat(fontSize.isFinite ? max(12, min(96, fontSize)) : 32)
        if lastFontSize != size { rememberManualLine() }
        if activating || resumed || revisionChanged {
            isFollowPaused = false
            manualAnchor = nil
        }
        if firstChanged { manualAnchor = nil }
        if !isTracking, !isDragging, (parking && animatingFollow) || (activating && (animatingFollow || isDecelerating)) {
            stopNativeScroll()
            forceFollow = true
        }
        // Capture the final offset delivered with a route change. Parked publications don't advance it.
        if !isParked || !self.isParked || firstChanged || committingSeek {
            readingOffset = incomingOffset
        }
        self.isParked = isParked
        self.followEnabled = followEnabled || activating
        self.followRevision = followRevision
        self.reduceMotion = reduceMotion
        forceFollow = forceFollow || committingSeek || activating || revisionChanged || resumed || lastFontSize != size
        positionImmediately = positionImmediately || committingSeek || firstChanged || activating || parking
        lastFontSize = size
        pendingCardTop = pendingCardTop || firstChanged
        if self.cards != deck {
            let oldViews = cardViews
            cardViews = deck.map { card in
                oldViews.first(where: { $0.card == card }) ?? ReadingCardView(card: card)
            }
            for view in oldViews where !cardViews.contains(where: { $0 === view }) {
                view.removeFromSuperview()
            }
            for view in cardViews where view.superview == nil { addSubview(view) }
            self.cards = deck
        }
        let mainIndex = deck.firstIndex(where: { !$0.isAnswer })
        for (index, view) in cardViews.enumerated() {
            let offset: Int
            if index == 0 {
                // A displayed FAQ retains its own read prefix after its active routing ID clears.
                offset = view.card.isAnswer && deck.count > 1 && activeAnswerID == nil ? 0 : readingOffset
            } else {
                offset = index == mainIndex ? mainOffset : 0
            }
            view.apply(fontSize: size, isCurrent: index == 0, normalizedOffset: offset)
        }
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if lastSize != bounds.size {
            if lastSize.width != bounds.width { rememberManualLine() }
            if !isParked || lastSize.width != bounds.width { forceFollow = true }
            lastSize = bounds.size
        }
        let width = max(1, bounds.width - 36)
        var y: CGFloat = 4
        for view in cardViews {
            let height = view.height(for: width)
            view.frame = CGRect(x: 18, y: y, width: width, height: height)
            y += height + 14
        }
        // Runway lets the last real text line reach the upper third, even with a short deck.
        let height = cardViews.isEmpty ? bounds.height : max(bounds.height, y - 14 + max(16, bounds.height * 2 / 3))
        let size = CGSize(width: bounds.width, height: height)
        if contentSize != size { contentSize = size }
        guard !isTracking, !isDragging, !isDecelerating else { return }
        defer { positionImmediately = false }
        if let anchor = manualAnchor {
            manualAnchor = nil
            let line = anchor.card.readingLineRect(utf16: anchor.utf16)
            move(to: anchor.card.frame.minY + line.minY + anchor.distance - bounds.height / 3, immediately: true)
            return
        }
        if pendingCardTop {
            pendingCardTop = false
            lastLine = nil
            if !followEnabled || isFollowPaused || readingOffset <= 0 {
                forceFollow = false
                move(to: 0)
                return
            }
        }
        guard followEnabled, !isFollowPaused, let current = pendingSeek?.card ?? cardViews.first else { return }
        followLine(in: current, at: pendingSeek?.offset ?? readingOffset, immediately: pendingSeek != nil)
    }

    private func followLine(in card: ReadingCardView, at offset: Int, immediately: Bool = false) {
        let line = card.readingLineRect(normalizedOffset: offset).offsetBy(dx: card.frame.minX, dy: card.frame.minY)
        guard forceFollow || lastLine != line else { return }
        forceFollow = false
        lastLine = line
        move(to: line.minY - bounds.height / 3, immediately: immediately)
    }

    private func rememberManualLine() {
        guard manualAnchor == nil, !followEnabled || isFollowPaused,
              !isTracking, !isDragging, !isDecelerating, lastSize != .zero else { return }
        let guide = contentOffset.y + lastSize.height / 3
        guard let card = cardViews.first(where: { $0.frame.maxY >= guide }) ?? cardViews.last,
              let utf16 = card.character(atY: guide - card.frame.minY) else { return }
        let lineY = card.frame.minY + card.readingLineRect(utf16: utf16).minY
        manualAnchor = (card, utf16, guide - lineY)
    }

    private func stopNativeScroll() {
        if #available(iOS 17.4, *) {
            stopScrollingAndZooming()
        } else {
            setContentOffset(contentOffset, animated: false)
        }
        animatingFollow = false
    }

    private func move(to y: CGFloat, immediately: Bool = false) {
        let maximum = max(0, contentSize.height - bounds.height)
        let target = CGPoint(x: 0, y: min(maximum, max(0, y)))
        guard abs(contentOffset.y - target.y) > 0.5 || contentOffset.x != 0 else { return }
        animatingFollow = !immediately && !positionImmediately && !isParked && !reduceMotion && window != nil
        setContentOffset(target, animated: animatingFollow)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        animatingFollow = false
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        animatingFollow = false
        manualAnchor = nil
        pendingSeek = nil
        setContentOffset(contentOffset, animated: false)
        guard !isFollowPaused else { return }
        isFollowPaused = true
        manualScrollGeneration &+= 1
        let generation = manualScrollGeneration
        let callback = onManualScroll
        // Never synchronously publish SwiftUI state from UIKit layout/update work.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFollowPaused, self.manualScrollGeneration == generation else { return }
            callback?()
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { setNeedsLayout() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        setNeedsLayout()
    }
}
