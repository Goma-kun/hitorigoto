import XCTest
@testable import HitorigotoCore

/// 移植そのものの突き合わせは ../test/parity_swift_test.mjs（JS 版と実際に比べる）が担う。
/// ここには「Swift 側だけで壊れうるところ」を置く
final class CoreTests: XCTestCase {

    func testDayArithmetic() {
        XCTAssertEqual(PhraseLogic.addDays("2026-09-27", 7), "2026-10-04")
        XCTAssertEqual(PhraseLogic.addDays("2026-12-31", 1), "2027-01-01")
        XCTAssertEqual(PhraseLogic.addDays("2028-02-28", 1), "2028-02-29", "うるう年")
        XCTAssertEqual(PhraseLogic.daysBetween("2026-09-27", "2026-10-04"), 7)
        XCTAssertEqual(PhraseLogic.daysBetween("2026-10-04", "2026-09-27"), -7)
    }

    func testPromptsDerived() {
        XCTAssertTrue(Prompts.system.contains("音声は届いていません"))
        XCTAssertTrue(Prompts.audio.contains("## 重要な前提（音声モード）"))
        XCTAssertFalse(Prompts.audio.contains("音声は届いていません"))
        XCTAssertTrue(Prompts.audio.contains("\"transcript\""))
        XCTAssertTrue(Prompts.audio.contains("\"targets\""))
        XCTAssertEqual(Prompts.audio.components(separatedBy: "## 出力").count - 1, 1)
        XCTAssertEqual(Prompts.audio.components(separatedBy: "## 重要な前提").count - 1, 1)
    }

    /// 拡張機能の書き出しファイル（実物と同じ形）が読める
    func testImportExtensionExport() throws {
        let json = """
        {"format":"hitorigoto-english-v1","exported_at":"2026-09-27T00:00:00.000Z",
         "sessions":[{"id":"2026-09-26T12:00:00.000Z","transcript":"I go to park.","corrected_text":"I went to the park.",
                      "issues":[{"type":"grammar","original":"I go to park","suggestion":"I went to the park","reason":"r"}],
                      "good":"g","asr_transcript":"I go to bark.","pronunciation":[{"said":"park","heard_as":"bark","note":"n"}]},
                     {"id":"2026-08-01T00:00:00.000Z","folded":true,"issues":[{"type":"grammar","suggestion":"went"}]}],
         "recurring":[{"text":"a → b","count":2,"last_seen":"2026-09-01"}],
         "phrases":[{"id":"p1","phrase":"under the hood","meaning":"裏側","kind":"phrase","source":"manual","added":"2026-09-12",
                     "due":"2026-09-13","hits":0,"status":"active","history":[{"d":"2026-09-12","r":"miss"}]}]}
        """
        let r = try Merge.importJson(Data(json.utf8), into: Snapshot())
        XCTAssertEqual(r.addedSessions, 2)
        XCTAssertEqual(r.snapshot.sessions.first?.pronunciation?.first?.heardAs, "bark")
        XCTAssertEqual(r.snapshot.sessions.last?.folded, true)
        XCTAssertEqual(r.snapshot.phrases.first?.due, "2026-09-13")
        // 同じファイルをもう一度読んでも増えない
        let again = try Merge.importJson(Data(json.utf8), into: r.snapshot)
        XCTAssertEqual(again.addedSessions, 0)
        XCTAssertEqual(again.snapshot.phrases.count, 1)
        // 書き出して読み直せる（キー名が JS と同じ）
        let out = try JSONEncoder().encode(ExportFile(snapshot: r.snapshot))
        let s = String(decoding: out, as: UTF8.self)
        XCTAssertTrue(s.contains("\"corrected_text\"") && s.contains("\"heard_as\"") && s.contains("\"last_seen\""))
        XCTAssertThrowsError(try Merge.importJson(Data("{\"format\":\"x\"}".utf8), into: Snapshot()))
    }

    func testSnapshotStoreRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hg-test-\(UUID().uuidString).json")
        let store = SnapshotStore(url: url)
        var snap = Snapshot()
        snap.phrases = [PhraseLogic.makePhrase(phrase: "tweak", meaning: "少し直す", today: "2026-09-27")!]
        snap.today = Today(date: "2026-09-27", ids: [snap.phrases[0].id], results: [snap.phrases[0].id: TodayResult(r: "hit", judge: "ai")])
        try store.save(snap)
        let back = try store.load()
        XCTAssertEqual(back.phrases.first?.phrase, "tweak")
        XCTAssertEqual(back.today?.results.values.first?.r, "hit")
        try? FileManager.default.removeItem(at: url)
    }

    func testDetectRealExamples() {
        XCTAssertEqual(PhraseLogic.detect("hog someone's food", in: "the kitten was hogging his food").exact, true)
        XCTAssertEqual(PhraseLogic.detect("he's on the mend", in: "he is on the mat now").used, false)
        let d = PhraseLogic.detect("connect the dots", in: "and then it connected it's a dot")
        XCTAssertEqual([d.used, d.exact], [true, false])
    }

    // MARK: - 前に言えなかった表現の候補

    private func sess(_ id: String, _ issues: [Issue], asks: [Ask]? = nil) -> Session {
        Session(id: id, issues: issues, asks: asks)
    }

    func testCandidatesCollectAndPick() {
        let sessions = [
            sess("2026-10-15T00:30:00.000Z", [Issue(type: "grammar", original: "I drink a night", suggestion: "I drink at night")]),
            sess("2026-10-08T01:00:00.000Z", [Issue(type: "phrasing", original: "provide him that information", suggestion: "provided him with that information", reason: "r1"),
                                              Issue(type: "grammar", original: "him", suggestion: "him")]),
            sess("2026-10-12T01:00:00.000Z", [Issue(type: "vocabulary", original: "function", suggestion: "feature")],
                 asks: [Ask(said: "その気力がなかった", ways: ["I didn't have it in me", "x"])]),
            sess("2026-10-10T01:00:00.000Z", [Issue(type: "vocabulary", original: "function", suggestion: "feature.")]),
            sess("2026-09-01T01:00:00.000Z", [Issue(type: "grammar", suggestion: "went")]),   // original の無い古い記録
        ]
        let phrases = [PhraseCard(id: "p", phrase: "I drink at night", added: "2026-10-15", due: "2026-10-15")]
        let items = Candidates.collect(sessions, phrases: phrases)
        let keys = Set(items.map(\.key))
        XCTAssertFalse(keys.contains("i drink at night"), "表現集にあるものは出さない")
        XCTAssertFalse(keys.contains("him"), "直す前と同じものは出さない")
        XCTAssertFalse(keys.contains("went"), "original の無い記録は出さない")
        XCTAssertEqual(items.first { $0.key == "feature" }?.count, 2, "末尾の句点を無視してまとめる")
        XCTAssertEqual(items.first { $0.key == "feature" }?.date, "2026-10-12", "新しい日の文脈を残す")
        XCTAssertEqual(items.first { $0.origin == "ask" }?.said, "その気力がなかった")

        let picked = Candidates.pick(items, today: "2026-10-15", states: [:], limit: 2)
        XCTAssertEqual(picked.map(\.key), ["feature", "i didn't have it in me"],
                       "何度も直されたもの → ちょうど 3・7 日前の話（同点なら新しい順）")

        var states: [String: CandidateState] = [:]
        states["feature"] = Candidates.snooze(nil, today: "2026-10-15")
        XCTAssertEqual(states["feature"]?.until, "2026-10-18")
        XCTAssertEqual(Candidates.snooze(states["feature"], today: "2026-10-18").until, "2026-10-25", "2 回目は 7 日")
        states["provided him with that information"] = Candidates.dismiss(nil)
        let after = Candidates.pick(items, today: "2026-10-15", states: states, limit: 5).map(\.key)
        XCTAssertFalse(after.contains("feature"))
        XCTAssertFalse(after.contains("provided him with that information"))
        XCTAssertTrue(Candidates.pick(items, today: "2026-10-18", states: states, limit: 5).map(\.key).contains("feature"), "寝かせ明けで戻る")
    }

    func testSnapshotWithoutCandidatesDecodes() throws {
        let s = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"sessions":[],"recurring":[],"phrases":[]}"#.utf8))
        XCTAssertTrue(s.candidates.isEmpty)
    }

    func testQuizOpeningOnlyWhenCueIsShared() {
        let a = PhraseCard(id: "a", phrase: "Could you say that again?", meaning: "聞き返すときの言い方（英語で迷ったところ）", added: "2026-10-15", due: "2026-10-15")
        let b = PhraseCard(id: "b", phrase: "Sorry, I didn't catch that.", meaning: "聞き返すときの言い方", added: "2026-10-15", due: "2026-10-15")
        let c = PhraseCard(id: "c", phrase: "I didn't have it in me", meaning: "その気力がなかった", added: "2026-10-15", due: "2026-10-15")
        XCTAssertEqual(Quiz.cue(a), "聞き返すときの言い方", "asks の印は問題文に出さない")
        XCTAssertEqual(Quiz.opening(a, among: [a, b, c]), "Could you …")
        XCTAssertEqual(Quiz.opening(b, among: [a, b, c]), "Sorry, I …")
        XCTAssertNil(Quiz.opening(c, among: [a, b, c]), "問題文が 1 枚だけなら手がかりは出さない")
        XCTAssertNil(Quiz.opening(a, among: [a, c]))
    }

    func testQuizSchedule() {
        var c = PhraseCard(id: "q", phrase: "I didn't have it in me", meaning: "その気力がなかった", added: "2026-10-15", due: "2026-10-15")
        XCTAssertEqual(Quiz.due(c), "2026-10-16", "答えるまでは入れた翌日から出る")
        c = PhraseLogic.setRecallResult(c, today: "2026-10-15", ok: true)
        XCTAssertEqual(Quiz.due(c), "2026-10-16")
        c = PhraseLogic.setRecallResult(c, today: "2026-10-16", ok: true)
        XCTAssertEqual(Quiz.due(c), "2026-10-19", "2 回続けて言えたら 3 日後")
        c = PhraseLogic.setRecallResult(c, today: "2026-10-19", ok: false)
        XCTAssertEqual(Quiz.due(c), "2026-10-20", "言えなかったら翌日")
        c = PhraseLogic.setRecallResult(c, today: "2026-10-20", ok: true)
        XCTAssertEqual(Quiz.due(c), "2026-10-21", "言えなかったあとは数え直し")
        let noCue = PhraseCard(id: "n", phrase: "x", added: "2026-10-15", due: "2026-10-15")
        XCTAssertTrue(Quiz.dueToday([c, noCue], today: "2026-10-30").map(\.id) == ["q"], "手がかりの無い表現は出さない")
        XCTAssertEqual(Quiz.nextDue([c], today: "2026-10-20"), "2026-10-21")
    }

    /// クイズの答えの元と、その話の流れ（10/9 の If I were married の例）
    func testQuizSourceAndContext() {
        var s = Session(id: "2026-10-09T12:45:23.368Z", correctedText: "I haven't been there in about 15 years. You know, I'm single. If I were married, I might have gone, but since I'm alone, I didn't go. Recently, I went to a restaurant.",
                        issues: [Issue(type: "grammar", original: "If I was if I were married person, I went there", suggestion: "If I were married, I would have gone there", reason: "r")])
        s.asks = [Ask(said: "あくび", ways: ["yawn"], ipa: [], note: "")]
        let card = PhraseCard(id: "c", phrase: "If I were married, I would have gone there", added: "2026-10-09", due: nil)
        let src = Quiz.source(card, sessions: [s])
        XCTAssertEqual(src?.sessionId, s.id)
        XCTAssertEqual(src?.topic.kind, "issue")
        XCTAssertEqual(src?.context, "You know, I'm single. If I were married, I might have gone, but since I'm alone, I didn't go.")
        XCTAssertEqual(Quiz.source(PhraseCard(id: "y", phrase: "Yawn", added: "", due: nil), sessions: [s])?.topic.kind, "ask")
        XCTAssertNil(Quiz.source(PhraseCard(id: "z", phrase: "nothing", added: "", due: nil), sessions: [s]))
        XCTAssertEqual(Quiz.context(of: "zebra crossing", in: "I like cats. Dogs too."), "", "重ならなければ出さない")
    }
}

final class CuesTests: XCTestCase {
    func testTargetsAndApply() {
        let a = PhraseCard(id: "a", phrase: "Feel free to reach out", meaning: "手助けを申し出る時の自然な言い方（英語で迷ったところ）", source: "issue", added: "2026-10-22", due: "2026-10-23")
        let b = PhraseCard(id: "b", phrase: "was high in calories", note: "took a lot of intake", source: "issue", added: "2026-10-22", due: "2026-10-23")
        let c = PhraseCard(id: "c", phrase: "old one", meaning: "古いもの", added: "2026-10-22", due: nil, status: "archived")
        let d = PhraseCard(id: "d", phrase: "done", meaning: "済み", added: "2026-10-22", due: "2026-10-23", cue: "済み")
        XCTAssertEqual(Cues.targets([a, b, c, d]).map(\.id), ["a", "b"])
        XCTAssertEqual(Cues.targets([a, b, c, d], skip: ["a"]).map(\.id), ["b"])
        let fixed = Cues.parse(#"{"cards":[{"id":"a","cue":"まだ困っていたら、遠慮なく連絡してください","alts":["Don't hesitate to get in touch","Feel free to reach out"]},{"id":"b","cue":"was high in calories","alts":[]},{"id":"x","cue":"","alts":[]}]}"#)
        XCTAssertEqual(fixed.count, 2)
        let out = Cues.apply([a, b], fixed: fixed)
        XCTAssertEqual(out[0].cue, "まだ困っていたら、遠慮なく連絡してください")
        XCTAssertEqual(out[0].meaning, a.meaning)                       // 意味の欄は変えない（同期で戻るため）
        XCTAssertEqual(Cues.altLines(out[0]), ["Don't hesitate to get in touch"])   // 答えと同じ文は言い換えに入れない
        XCTAssertNil(out[1].cue)                                        // 答えと同じ文が返ってきたら付けない
        XCTAssertEqual(Quiz.cue(out[0]), "まだ困っていたら、遠慮なく連絡してください")
        XCTAssertEqual(Quiz.cue(out[1]), "✗ took a lot of intake")
    }

    func testCueSurvivesSyncAndCoding() throws {
        var a = PhraseCard(id: "a", phrase: "Feel free to reach out", meaning: "長い長い説明の文", source: "issue", added: "2026-10-22", due: "2026-10-23")
        let old = a                                                     // 古い版の端末（問題文の欄を知らない）
        a.cue = "遠慮なく連絡してください"; a.alts = "Don't hesitate to get in touch"
        let m = Sync.mergePhrase(a, old)
        XCTAssertEqual(m.cue, a.cue); XCTAssertEqual(m.alts, a.alts); XCTAssertEqual(m.meaning, a.meaning)
        let back = try JSONDecoder().decode(PhraseCard.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back.cue, a.cue); XCTAssertEqual(back.alts, a.alts)
    }
}

/// 本物の Gemini に頼んで、問題文と言い換えの出来を目で見る（HG_LIVE_CUES=1 のときだけ。鍵は ~/.config/nishira/gemini_api_key）
final class CuesLiveTests: XCTestCase {
    func testLive() async throws {
        guard ProcessInfo.processInfo.environment["HG_LIVE_CUES"] == "1" else { throw XCTSkip("HG_LIVE_CUES=1 で実行") }
        let key = try String(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/nishira/gemini_api_key"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cards = [
            PhraseCard(id: "1", phrase: "Feel free to reach out if you're still running into any issues", meaning: "Feel free to reach out if you're still running into any issues.(相手の対応状況を確認したり手助けを申し出たりする時の自然な言い方（英語で迷ったところ）)", source: "issue", added: "2026-10-22", due: "2026-10-23"),
            PhraseCard(id: "2", phrase: "was high in calories", note: "took a lot of intake", source: "issue", added: "2026-10-22", due: "2026-10-23"),
            PhraseCard(id: "3", phrase: "take care of him attentively", meaning: "took good care of him: the simplest and most common way\nlooked after him closely: “watched over him closely”\ntook care of him with great care: here “care” repeats on purpose, so it’s best avoided", added: "2026-10-22", due: "2026-10-23", example: "言い換えのメモ\ntook good care of him: the simplest and most common way\nlooked after him closely: “watched over him closely”\ntook care of him with great care: here “care” repeats on purpose, so it’s best avoided"),
            PhraseCard(id: "4", phrase: "He jumped onto my lap", meaning: "膝に乗ってきた", source: "issue", added: "2026-10-22", due: "2026-10-23"),
            PhraseCard(id: "5", phrase: "it's been two days", meaning: "2 日ぶりは it's been two days で合っているか（英語で迷ったところ）", source: "issue", added: "2026-10-22", due: "2026-10-23"),
            PhraseCard(id: "6", phrase: "get the hang of", meaning: "〜のコツをつかむ・慣れる", kind: "phrase", added: "2026-10-22", due: "2026-10-23"),
        ]
        let fixed = try await GeminiClient(key: key).quizCues(cards, system: Cues.system(language: .default, explanation: .ja))
        for c in cards { print("LIVE", c.id, c.phrase, "=>", fixed[c.id]?.cue ?? "(なし)", "|", fixed[c.id]?.alts ?? []) }
        XCTAssertEqual(fixed.count, cards.count)
    }
}
