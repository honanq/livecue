import XCTest
import CueCore

final class WholeScriptTests: XCTestCase {
    func testBrowseUsesDocumentOrderAndCanSeekEarlierOrLaterWithoutChangingLap() throws {
        let paragraphs = (1...20).map { "第\($0)段\n把画册翻开，观察白鹤翅膀上的灰色花纹。" }
        let doc = ScriptDocument(title: "展览", mainText: paragraphs.joined(separator: "\n\n"))
        let reader = CueEngine(document: doc, progress: CueProgress(mainIndex: 11, mainOffset: 3, cycle: 4))
        let deck = reader.mainBrowseCards()
        XCTAssertEqual(deck.map(\.text), paragraphs)
        XCTAssertEqual(reader.mainCards(count: 3).count, 3)
        XCTAssertEqual(deck[11].id, reader.mainCards(count: 3)[0].id)
        XCTAssertEqual(Set(deck.map(\.id)).count, paragraphs.count)
        let stale = CueEngine(document: doc).mainBrowseCards()[0].id
        XCTAssertFalse(reader.seekMainParagraph(at: 0, cardID: stale, offset: 0))
        XCTAssertFalse(reader.seekMainParagraph(at: 0, cardID: deck[3].id, offset: 0))
        XCTAssertFalse(reader.seekMainParagraph(at: -1, cardID: deck[0].id, offset: 0))
        XCTAssertFalse(reader.seekMainParagraph(at: 19, cardID: deck[19].id, offset: Int.max))
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 11, mainOffset: 3, cycle: 4))
        XCTAssertTrue(reader.seekMainParagraph(at: 0, cardID: deck[0].id, offset: 2))
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 0, mainOffset: 2, cycle: 4))
        let start = CueText.normalized("第20段把画册翻开").count
        XCTAssertTrue(reader.seekMainParagraph(at: 19, cardID: deck[19].id, offset: start))
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 19, mainOffset: start, cycle: 4))
        reader.ingest("观察白鹤翅膀上的灰色花纹", segmentID: UUID())
        XCTAssertEqual(reader.progress, CueProgress(cycle: 5))
        XCTAssertFalse(reader.seekMainParagraph(at: 19, cardID: deck[19].id, offset: start))
    }

    func testSelectingFarParagraphParksFAQAndFencesEarlierSpeech() throws {
        let faq = FAQEntry(question: "印章藏在哪里", keywords: ["印章"], answer: "它在右侧木架的盒子里。")
        let doc = ScriptDocument(title: "寻宝", mainText: (1...12).map { "展览第\($0)柜的红色木雕值得仔细观看。" }.joined(separator: "\n\n"), questions: [faq])
        let reader = CueEngine(document: doc), segment = UUID()
        reader.ingest("印章", segmentID: segment)
        let prior = "印章它在右侧木架"
        reader.ingest(prior, segmentID: segment)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        let last = try XCTUnwrap(reader.mainBrowseCards().last)
        let sideOffset = reader.secondaryOffset
        XCTAssertTrue(reader.seekMainParagraph(at: 11, cardID: last.id, offset: 7))
        reader.ingest(prior, segmentID: segment)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 11, mainOffset: 7))
        XCTAssertNil(reader.activeAnswerID)
        XCTAssertEqual(reader.displayedSecondaryCard?.text, faq.answer)
        XCTAssertEqual(reader.displayedSecondaryOffset, sideOffset)
    }
}
