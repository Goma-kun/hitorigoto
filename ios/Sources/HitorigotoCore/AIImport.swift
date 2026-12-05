import Foundation

/// 自分の AI（ChatGPT・Claude など）の返事を貼り付けて、表現集に入れるための読み取り。
/// AI には「正しい言い方 ｜ 意味 ｜ 言ってしまった形」を 1 行ずつ書いてもらう。
/// 返事には番号・記号・表・前置きが混ざるので、ゆるく読んで、形になっていない行は捨てる。
public enum AIImport {
    public struct Item: Equatable, Sendable, Identifiable {
        public var phrase: String
        public var meaning: String
        /// 言ってしまった形（無ければ空）
        public var said: String
        public var id: String { PhraseLogic.phraseKey(phrase) }

        public init(phrase: String, meaning: String, said: String = "") {
            self.phrase = phrase; self.meaning = meaning; self.said = said
        }
    }

    /// 1 回に頼む数の目安
    public static let maxItems = 15
    /// これより長い行は表現でなく文章とみなす
    static let maxPhraseLength = 120

    private static let headers: Set<String> = [
        "正しい言い方", "表現", "言い方", "phrase", "phrases", "expression", "correct phrase", "correct expression", "correct",
    ]
    private static let blanks: Set<String> = [
        "", "-", "—", "–", "―", "ー", "なし", "無し", "空", "（空）", "(空)", "（なし）", "(なし)", "none", "(none)", "n/a", "na", "null",
    ]

    private static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        t = t.trimmingCharacters(in: .whitespaces)
        // 前後を囲む引用符だけ外す（文中のアポストロフィは残す）
        for (a, b) in [("\"", "\""), ("“", "”"), ("「", "」")] where t.count >= 2 && t.hasPrefix(a) && t.hasSuffix(b) {
            t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return Logic.collapseSpaces(t)
    }

    public static func parseLine(_ line: String) -> Item? {
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("```") else { return nil }
        // 表の区切りの行（|---|---|）
        if s.allSatisfy({ "|｜-:— ".contains($0) }) { return nil }
        // 行頭の記号・番号
        s = s.replacingOccurrences(of: "^(?:[-*•・●▪︎]\\s+|\\d+[.)）]\\s*|[①-⑳]\\s*)", with: "", options: .regularExpression)
        let parts: [String]
        if s.contains("｜") || s.contains("|") {
            var cells = s.replacingOccurrences(of: "｜", with: "|").components(separatedBy: "|").map(clean)
            // 表の行は前後に空の欄ができる
            if cells.first == "" { cells.removeFirst() }
            if cells.last == "" { cells.removeLast() }
            parts = cells
        } else if s.contains("\t") {
            parts = s.components(separatedBy: "\t").map(clean).filter { !$0.isEmpty }
        } else {
            // 区切りの無い行は、前置きや説明の文とみなして読まない
            return nil
        }
        guard parts.count >= 2 else { return nil }
        let phrase = parts[0], meaning = parts[1]
        guard !phrase.isEmpty, !meaning.isEmpty, phrase.count <= maxPhraseLength else { return nil }
        if headers.contains(phrase.lowercased()) { return nil }
        var said = parts.count >= 3 ? parts[2] : ""
        if blanks.contains(said.lowercased()) || PhraseLogic.phraseKey(said) == PhraseLogic.phraseKey(phrase) { said = "" }
        return Item(phrase: phrase, meaning: meaning, said: said)
    }

    /// 貼り付けた文 → 表現の候補（同じ表現は 1 つに）
    public static func parse(_ text: String) -> [Item] {
        var seen = Set<String>()
        return text.components(separatedBy: .newlines).compactMap(parseLine).filter { seen.insert($0.id).inserted }
    }
}
