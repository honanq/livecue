import XCTest
import SwiftUI
import UIKit
@testable import LiveCue

@MainActor
enum ScreenTestSupport {
    static func makeWindow(model: AppModel, size: CGSize = CGSize(width: 390, height: 844)) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: PrompterView(model: model))
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    static func pane(in view: UIView, identifier: String = "livecue.mainCards") -> ReadingCardsScrollView? {
        if let pane = view as? ReadingCardsScrollView, pane.accessibilityIdentifier == identifier { return pane }
        for child in view.subviews {
            if let pane = pane(in: child, identifier: identifier) { return pane }
        }
        return nil
    }

    static func pane(in window: UIWindow, identifier: String = "livecue.mainCards") -> ReadingCardsScrollView? {
        pane(in: window as UIView, identifier: identifier)
    }

    static func wait(_ message: String, file: StaticString = #filePath, line: UInt = #line,
                     until ready: @escaping () -> Bool) async {
        for _ in 0..<100 {
            if ready() { return }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(ready(), message, file: file, line: line)
    }

    static func readingY(_ pane: ReadingCardsScrollView, card: ReadingCardView, offset: Int) -> CGFloat {
        let line = card.readingLineRect(normalizedOffset: offset)
        return min(max(0, line.minY + card.frame.minY - pane.bounds.height / 3),
                   max(0, pane.contentSize.height - pane.bounds.height))
    }

    static func hasHoldGesture(_ pane: ReadingCardsScrollView) -> Bool {
        (pane.gestureRecognizers ?? []).contains { recognizer in
            guard let hold = recognizer as? UILongPressGestureRecognizer else { return false }
            return hold.isEnabled && hold.numberOfTouchesRequired == 1 &&
                abs(hold.minimumPressDuration - 1) < 0.001
        }
    }
}
