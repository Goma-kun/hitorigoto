import XCTest
@testable import HitorigotoCore

final class ExamTests: XCTestCase {

    func testDrawAvoidsRecent() {
        let recent = Array(ExamTopics.all.prefix(10))
        let five = ExamTopics.draw(5, avoiding: recent)
        XCTAssertEqual(five.count, 5)
        XCTAssertEqual(Set(five).count, 5)
        XCTAssertTrue(five.allSatisfy { !recent.contains($0) })
        // 全部避けても 5 つは出る
        XCTAssertEqual(ExamTopics.draw(5, avoiding: ExamTopics.all).count, 5)
    }

    func testParseSpeechTurn() {
        let raw = #"{"heard":"I agree.","pronunciation":{"score":12,"comment":"よし"},"note":"短い","question":"Why?"}"#
        let t = Exam.parseTurn(raw)
        XCTAssertEqual(t?.heard, "I agree.")
        XCTAssertEqual(t?.question, "Why?")
        XCTAssertEqual(t?.pronunciation?.score, 10)   // 10 点で頭打ち
        XCTAssertNil(Exam.parseTurn("not json"))
    }

    func testParseResult() {
        let raw = #"""
        ```json
        {"scores":{"speech":{"score":6,"comment":"a"},"interaction":{"score":"7","comment":"b"},"grammar":{"score":5.6,"comment":"c"}},
         "summary":"総評","fixes":[{"type":"grammar","original":"government should","suggestion":"the government should","reason":"the"},{"type":"x","original":"same","suggestion":"same"}],
         "model":"I firmly believe...","phrases":[{"said":"妨げる","ways":["stifle"]},{"said":"空","ways":[]}]}
        ```
        """#
        let r = Exam.parseResult(raw, pronunciation: ExamScore(key: "pronunciation", score: 8, comment: "d"))
        XCTAssertEqual(r?.scores.map(\.key), ["speech", "interaction", "grammar", "pronunciation"])
        XCTAssertEqual(r?.scores.map(\.score), [6, 7, 6, 8])
        XCTAssertEqual(r?.total, 27)
        XCTAssertEqual(r?.likelyPass, false)   // 28 点から
        XCTAssertEqual(r?.fixes.count, 1)      // 同じものへの直しは外す
        XCTAssertEqual(r?.phrases.count, 1)
        XCTAssertTrue(Exam.recordGood(r!).hasPrefix("英検 1 級 2 次の練習 27/40"))
    }

    func testMessageHasHistoryAndNoQuestionOnLast() {
        let h = [TalkLine(who: "me", text: "speech", tag: "exam_speech"), TalkLine(who: "native", text: "Why?")]
        let m = Exam.userMessage(.answer(topic: "T", last: true), history: h)
        XCTAssertTrue(m.contains("学習者のスピーチ: speech"))
        XCTAssertTrue(m.contains("面接官: Why?"))
        XCTAssertTrue(m.contains("\"question\" は空"))
    }
}

final class ExamOpinionTests: XCTestCase {

    func testThemesForOpinionLevels() {
        let five = ExamTopics.draw(5, level: .g2)
        XCTAssertTrue(five.allSatisfy { ExamTopics.themes.contains($0) })
        XCTAssertEqual(ExamLevel.gp1.questionCount, 3)
        XCTAssertEqual(ExamLevel.g2.questionCount, 2)
    }

    func testOpinionResultReadsAllFourFromJSON() {
        let raw = #"{"scores":{"answers":{"score":7,"comment":"a"},"grammar":{"score":6,"comment":"b"},"pronunciation":{"score":5,"comment":"c"},"attitude":{"score":8,"comment":"d"}},"summary":"s","model":"Q: x\nA: y"}"#
        let r = Exam.parseResult(raw, pronunciation: nil, level: .g2)
        XCTAssertEqual(r?.scores.map(\.key), ["answers", "grammar", "pronunciation", "attitude"])
        XCTAssertEqual(r?.total, 26)
        XCTAssertTrue(Exam.recordGood(r!, level: .g2).hasPrefix("英検 2 級 2 次（意見の質問）の練習 26/40"))
    }

    func testFollowUpOnlyForGrade2() {
        let t = Exam.parseTurn(#"{"heard":"Yes.","question":"Why do you think so?","follow_up":true}"#)
        XCTAssertEqual(t?.followUp, true)
        XCTAssertTrue(Exam.userMessage(.answer(topic: "T", last: false), history: [], level: .g2).contains("follow_up"))
        XCTAssertFalse(Exam.userMessage(.answer(topic: "T", last: false), history: [], level: .gp1).contains("聞き返し（Why"))
        XCTAssertTrue(Exam.system(level: .gp1).contains("準 1 級"))
        XCTAssertTrue(Exam.userMessage(.open(topic: "Pets"), history: [], level: .g2).contains("## 選んだテーマ"))
    }
}

final class ExamCopyTests: XCTestCase {

    private let labels = Exam.CopyLabels(title: "英検 1 級 2 次の練習", topic: "トピック", scores: "観点ごとの点", summary: "総評", said: "話した内容",
                                         speech: "スピーチ", examiner: "面接官", me: "自分", fixes: "直すべし", model: "組み直したスピーチ",
                                         phrases: "次に使える言い回し", types: ["grammar": "文法"])

    func testCopyTextCarriesEverythingOnTheResultScreen() {
        var r = ExamResult()
        r.scores = [ExamScore(key: "speech", score: 5, comment: "短い"), ExamScore(key: "interaction", score: 4, comment: ""),
                    ExamScore(key: "grammar", score: 5, comment: ""), ExamScore(key: "pronunciation", score: 4, comment: "th")]
        r.summary = "よくやった"
        r.fixes = [Issue(type: "grammar", original: "he go", suggestion: "he goes", reason: "三単現")]
        r.model = "I believe zoos should stay."
        r.phrases = [Ask(said: "一方で", ways: ["on the other hand"])]
        let lines = [TalkLine(who: "native", text: "Topic: Zoos", tag: "exam_topic"),
                     TalkLine(who: "me", text: "I think zoo is good.", tag: "exam_speech"),
                     TalkLine(who: "native", text: "Why do you think so?"),
                     TalkLine(who: "me", text: "Because he go there.", tag: "exam_answer")]
        let t = Exam.copyText(topic: "Should zoos be abolished?", lines: lines, result: r, labels: labels)
        XCTAssertTrue(t.hasPrefix("【英検 1 級 2 次の練習】18/40\nトピック: Should zoos be abolished?"))
        XCTAssertTrue(t.contains("スピーチ 5/10\n   短い"))
        XCTAssertTrue(t.contains("【総評】\nよくやった"))
        // 質問と答えが交互に並ぶ。トピックの行は見出しに出したので繰り返さない
        XCTAssertTrue(t.contains("スピーチ: I think zoo is good.\n\n面接官: Why do you think so?\n\n自分: Because he go there."))
        XCTAssertFalse(t.contains("Topic: Zoos"))
        XCTAssertTrue(t.contains("1. [文法] he go\n   → he goes\n   三単現"))
        XCTAssertTrue(t.contains("【組み直したスピーチ】\nI believe zoos should stay."))
        XCTAssertTrue(t.contains("1. 一方で\n   → on the other hand"))
    }

    func testCopyTextFromHistoryRecord() {
        let lines = [TalkLine(who: "native", text: "Topic: Zoos", tag: "exam_topic"),
                     TalkLine(who: "me", text: "I think zoo is good.", fixes: [Issue(type: "grammar", original: "zoo is", suggestion: "zoos are", reason: "複数")], tag: "exam_speech"),
                     TalkLine(who: "native", text: "Why?"),
                     TalkLine(who: "me", text: "Because fun.", tag: "exam_answer"),
                     TalkLine(who: "tora", text: "Zoos should stay.", asks: [Ask(said: "一方で", ways: ["on the other hand"])], tag: "exam_model")]
        let s = Talk.makeSession(id: "x", lines: lines, good: "英検 1 級 2 次の練習 18/40（スピーチ 5）。よし", engine: "t")
        XCTAssertTrue(Exam.isRecord(s))
        let t = Exam.copyText(record: s, labels: labels)
        XCTAssertTrue(t.hasPrefix("英検 1 級 2 次の練習 18/40（スピーチ 5）。よし\nTopic: Zoos\n\n【話した内容】\nスピーチ: I think zoo is good.\n\n面接官: Why?\n\n自分: Because fun."))
        XCTAssertTrue(t.contains("1. [文法] zoo is\n   → zoos are\n   複数"))
        XCTAssertTrue(t.contains("【組み直したスピーチ】\nZoos should stay."))
        XCTAssertFalse(t.contains("tora"))
        XCTAssertTrue(t.contains("1. 一方で\n   → on the other hand"))
        XCTAssertFalse(Exam.isRecord(Session(id: "y")))
    }

    func testCopyTextSkipsEmptySections() {
        var r = ExamResult()
        r.scores = [ExamScore(key: "speech", score: 3, comment: "")]
        let t = Exam.copyText(topic: "T", lines: [], result: r, labels: labels)
        XCTAssertFalse(t.contains("【総評】"))
        XCTAssertFalse(t.contains("【直すべし】"))
        XCTAssertFalse(t.contains("【話した内容】"))
    }
}
