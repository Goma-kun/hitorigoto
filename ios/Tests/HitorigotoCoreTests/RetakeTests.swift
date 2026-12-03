import XCTest
@testable import HitorigotoCore

/// 同じテーマで話し直す（履歴 →「同じテーマでもう一度話す」）
final class RetakeTests: XCTestCase {
    private var previous: Session {
        var s = Session(id: "2026-12-01T08:00:00.000Z", transcript: "I go to the park yesterday.",
                        correctedText: "I went to the park yesterday.",
                        issues: [Issue(type: "grammar", original: "I go to the park", suggestion: "I went to the park", reason: "")])
        s.moreFixes = [Fix(original: "very fun", suggestion: "a lot of fun"), Fix(original: "i go", suggestion: "I went to the park")]
        s.asks = [Ask(said: "ひなたぼっこ", ways: ["bask in the sun", "sunbathe"], ipa: [], note: "")]
        return s
    }

    func testPointsAreOrderedAndDeduped() {
        let p = Retake.points(of: previous)
        XCTAssertEqual(p.map(\.to), ["I went to the park", "a lot of fun", "bask in the sun"], "同じ直しは 1 回だけ")
        XCTAssertEqual(p[2].from, "ひなたぼっこ")
    }

    func testCompareMarksWhatWasSaidThisTime() {
        let c = Retake.compare(previous: previous, text: "Yesterday I went to the park and my cat was basking in the sun.")
        XCTAssertEqual(c.map(\.said), [true, false, true])
    }

    func testSameMistakeAgainIsNotCountedAsSaid() {
        let prev = Session(id: "a", issues: [Issue(type: "grammar", original: "in next week", suggestion: "next week"),
                                             Issue(type: "grammar", original: "I go to the park", suggestion: "I went to the park")])
        XCTAssertEqual(Retake.compare(previous: prev, text: "I went to the park. I will go again in next week.").map(\.said), [false, true])
        XCTAssertEqual(Retake.compare(previous: prev, text: "I went to the park. I will go again next week.").map(\.said), [true, true])
    }

    func testRetakeOfSurvivesRoundTrip() throws {
        var s = Session(id: "2026-12-03T08:00:00.000Z")
        s.retakeOf = "2026-12-01T08:00:00.000Z"
        let back = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.retakeOf, "2026-12-01T08:00:00.000Z")
        let old = try JSONDecoder().decode(Session.self, from: Data(#"{"id":"x","issues":[]}"#.utf8))
        XCTAssertNil(old.retakeOf)
    }
}
