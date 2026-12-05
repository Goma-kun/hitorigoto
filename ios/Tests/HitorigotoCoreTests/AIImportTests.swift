import XCTest
@testable import HitorigotoCore

final class AIImportTests: XCTestCase {
    func testPlainLines() {
        let items = AIImport.parse("""
        for a split second ｜ ほんの一瞬 ｜ for a short second
        on the mend ｜ 快方に向かっている ｜
        it hit me that | ふと気づいた | none
        """)
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0], AIImport.Item(phrase: "for a split second", meaning: "ほんの一瞬", said: "for a short second"))
        XCTAssertEqual(items[1].said, "")
        XCTAssertEqual(items[2].said, "")
    }

    func testChatDecorations() {
        let items = AIImport.parse("""
        もちろんです。今日の会話から選びました：

        1. **I've drunk too much coffee** ｜ コーヒーを飲みすぎた ｜ I've drank too much coffee
        2) "social media" ｜ SNS ｜ SNS
        - `run errands` ｜ 用事を済ませる ｜ —
        ・ I don't mind ｜ 気にしません ｜ I don't care

        ほかにも知りたい表現があれば言ってください。
        """)
        XCTAssertEqual(items.map(\.phrase), ["I've drunk too much coffee", "social media", "run errands", "I don't mind"])
        XCTAssertEqual(items[0].said, "I've drank too much coffee")
        XCTAssertEqual(items[1].said, "SNS")
        XCTAssertEqual(items[2].said, "")
    }

    func testMarkdownTable() {
        let items = AIImport.parse("""
        | 正しい言い方 | 意味 | 言ってしまった形 |
        |---|---|---|
        | I'm looking forward to seeing you | 会えるのを楽しみにしている | I'm looking forward to see you |
        | by the way | ところで | |
        ```
        """)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].said, "I'm looking forward to see you")
        XCTAssertEqual(items[1], AIImport.Item(phrase: "by the way", meaning: "ところで"))
    }

    func testDropsProseAndDuplicates() {
        let items = AIImport.parse("""
        Here are the phrases - hope this helps!
        take a rain check ｜ また今度にする
        Take a rain check ｜ またの機会に
        意味だけの行
        ｜ 意味しかない
        """)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].meaning, "また今度にする")
    }

    func testSameSaidAsPhraseIsDropped() {
        XCTAssertEqual(AIImport.parseLine("call it a day ｜ 今日はここまでにする ｜ Call it a day")?.said, "")
    }
}
