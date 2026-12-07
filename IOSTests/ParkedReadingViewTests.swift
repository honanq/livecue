import XCTest
import UIKit
import CueCore
@testable import LiveCue

@MainActor
final class ParkedReadingViewTests: XCTestCase {
    private let faq = CueCard(id: "same-faq", text: String(repeating: "先核对玻璃瓶上的刻度，再把量好的水倒入杯中。", count: 65), isAnswer: true)

    private func apply(_ view: ReadingCardsScrollView, _ offset: Int, parked: Bool,
                       follow: Bool = true, font: Double = 32) {
        view.apply(cards: [faq], fontSize: font, mainOffset: 0, activeOffset: offset, activeAnswerID: nil,
                   followEnabled: follow, followRevision: 0, reduceMotion: false, isParked: parked)
    }

    private func position(_ view: ReadingCardsScrollView, _ offset: Int) -> CGFloat {
        let card = view.cardViews[0]
        let line = card.readingLineRect(normalizedOffset: offset)
        return min(view.contentSize.height - view.bounds.height, max(0, card.frame.minY + line.minY - view.bounds.height / 3))
    }

    func testParkingCommitsFinalFAQLineAndCancelsInFlightAnimation() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let view = ReadingCardsScrollView()
        view.frame = CGRect(x: 0, y: 0, width: 340, height: 270)
        controller.view.addSubview(view)
        apply(view, 250, parked: false)
        XCTAssertEqual(view.contentOffset.y, position(view, 250), accuracy: 1)
        let card = view.cardViews[0]
        apply(view, 450, parked: false)
        apply(view, 680, parked: true)
        let finalY = position(view, 680)
        XCTAssertEqual(view.contentOffset.y, finalY, accuracy: 1)
        apply(view, 0, parked: true)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(view.cardViews[0] === card)
        XCTAssertEqual(view.contentOffset.y, finalY, accuracy: 1)
        let index = card.sourceMap.readUTF16Offset(680) - 1
        let color = try XCTUnwrap(card.textView.textStorage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(color.cgColor.alpha, 0.48, accuracy: 0.001)
    }

    func testManualParkedLineSurvivesReflowAndReactivationUsesNewOffset() throws {
        let view = ReadingCardsScrollView()
        view.frame = CGRect(x: 0, y: 0, width: 370, height: 280)
        apply(view, 710, parked: false)
        apply(view, 710, parked: true)
        view.scrollViewWillBeginDragging(view)
        let manualY = position(view, 290)
        view.setContentOffset(CGPoint(x: 0, y: manualY), animated: false)
        apply(view, 0, parked: true, follow: false)
        XCTAssertEqual(view.contentOffset.y, manualY, accuracy: 1)

        let card = view.cardViews[0]
        let guide = view.contentOffset.y + view.bounds.height / 3 - card.frame.minY
        let character = try XCTUnwrap(card.character(atY: guide))
        let distance = guide - card.readingLineRect(utf16: character).minY
        view.frame.size = CGSize(width: 460, height: 215)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        let resizedGuide = view.contentOffset.y + view.bounds.height / 3 - card.frame.minY
        XCTAssertEqual(resizedGuide - card.readingLineRect(utf16: character).minY, distance, accuracy: 1)

        let resizedCharacter = try XCTUnwrap(card.character(atY: resizedGuide))
        let resizedDistance = resizedGuide - card.readingLineRect(utf16: resizedCharacter).minY
        apply(view, 0, parked: true, follow: false, font: 46)
        let enlargedGuide = view.contentOffset.y + view.bounds.height / 3 - card.frame.minY
        XCTAssertEqual(enlargedGuide - card.readingLineRect(utf16: resizedCharacter).minY, resizedDistance, accuracy: 1)
        XCTAssertTrue(view.isFollowPaused)
        apply(view, 530, parked: false, follow: false, font: 46)
        XCTAssertFalse(view.isFollowPaused)
        XCTAssertEqual(view.contentOffset.y, position(view, 530), accuracy: 1)
    }
}
