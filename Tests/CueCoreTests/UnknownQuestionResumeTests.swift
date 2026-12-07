import Foundation
import XCTest
@testable import CueCore

final class UnknownQuestionResumeTests: XCTestCase {
    func testUnknownQuestionResumesWithoutTappingEvenWithTinyPartials() {
        let main = "今天介绍我们的保温水杯"
        let engine = CueEngine(document: ScriptDocument(title: "", mainText: main + "\n\n接下来说明清洗方法"))
        let id = UUID()
        let question = "请问可以治疗感冒吗"
        engine.ingest(question, segmentID: id)
        XCTAssertNotNil(engine.notice)
        XCTAssertNil(engine.activeAnswerID)
        var speech = question
        for character in main {
            speech.append(character)
            engine.ingest(speech, segmentID: id)
        }
        XCTAssertEqual(engine.progress.mainIndex, 1)
        XCTAssertNil(engine.notice)
    }

    func testUnknownQuestionResumesSavedPartialMainWithoutTapping() {
        let engine = CueEngine(document: ScriptDocument(title: "", mainText: "今天介绍我们的保温水杯\n\n接下来说明清洗方法"))
        let id = UUID()
        engine.ingest("今天介绍我们", segmentID: id)
        let question = "今天介绍我们有人问可以治疗感冒吗"
        engine.ingest(question, segmentID: id)
        XCTAssertEqual(engine.progress.mainOffset, 6)
        XCTAssertNotNil(engine.notice)
        engine.ingest(question + "的保", segmentID: id)
        engine.ingest(question + "的保温水杯", segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
        XCTAssertNil(engine.notice)
    }
}
