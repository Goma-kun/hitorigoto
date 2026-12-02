import Foundation

/// 「覚えてますか？」の問題文を、どの表現でも「先に母語、答えは対になった文」にそろえる。あわせて答えの言い換えを付ける。
/// それまでの問題文は意味の欄をそのまま出していたので、表現の入れ方でばらばらだった（2026-12-02 本人の指摘）:
/// - 問いかけ（asks）から入れた表現 … 「相手の対応状況を確認したり手助けを申し出たりする時の自然な言い方」のような場面の説明。幅が広すぎて答えが決まらない
/// - スクショや手で入れた表現 … 英語の言い換えメモがそのまま問題文になる
/// - 直しから入れた表現 … 前に言った形（✗ took a lot of intake）だけで、母語の文が無い
public enum Cues {
    /// 1 回に頼む数（多すぎると返事が長くなる）
    public static let batch = 25

    public struct Fixed: Equatable, Sendable {
        public var cue: String
        public var alts: [String]
    }

    /// 問題文がまだ付いていない表現。skip は、この起動で頼んで返ってこなかったもの（何度も頼まない）
    public static func targets(_ list: [PhraseCard], skip: Set<String> = []) -> [PhraseCard] {
        list.filter { c in c.status != "archived" && (c.cue ?? "").isEmpty && !skip.contains(c.id) && !c.phrase.isEmpty }
    }

    public static func system(language: TargetLanguage, explanation: TargetLanguage.Explanation = TargetLanguage.explanation) -> String {
        let lang = language.promptName
        let mother = explanation == .ja ? "日本語" : "英語"
        return """
あなたは\(lang)の暗記カードを整える係です。カードは「\(mother)の問題文を見て、\(lang)の答えを声に出して言う」ためのものです。
各カードについて、答えが 1 つに決まる問題文（"cue"）を\(mother)で書き、答えの言い換え（"alts"）を\(lang)で付けてください。

"cue" の決まり:
- 答えの\(lang)を自然な\(mother)に訳した文にする。話し言葉で、短く。答えが文なら文で、語句なら語句で書く
- "meaning_now" が、すでに答えとほぼ同じ意味の\(mother)なら、それをそのまま使う（学習者が自分で言った言葉なので、変えないほうが思い出しやすい）
- "meaning_now" が、場面の説明（「〜する時の言い方」）・迷った点（「A か B か」「〜で合っているか」）・答えより広い意味・\(lang)まじりの文・\(lang)で書いたメモのときは使わず、答えの訳を書く
- "said_before" は学習者が前に言ってしまった形。何を言いたかったかの手がかりにだけ使う
- 問題文に答えの\(lang)の語を入れない。説明・かっこ書き・引用符を足さない

"alts" の決まり:
- 同じ場面でそのまま使える別の言い方を 1〜2 個。\(lang)の文や語句だけを入れ、説明を混ぜない
- "notes" に言い換えが書いてあれば、そこから自然なものを選ぶ（避けたほうがいいと書かれたものは入れない）
- ネイティブが日常で本当に使う自然な言い方だけを入れる。表記だけの違い（短縮形を開く・数字を書き換える）や、硬い語・不自然な直訳は入れない
- 自信が持てる言い換えが無いとき（固有の言い回し・単語 1 つなど）は空配列。無理に 2 個そろえない

出力は JSON だけ: {"cards":[{"id":"カードの id","cue":"問題文","alts":["言い換え"]}]}
"""
    }

    public static func userMessage(_ cards: [PhraseCard]) -> String {
        let rows: [[String: String]] = cards.map { c in
            var r = ["id": c.id, "answer": c.phrase]
            let m = PhraseLogic.cleanMeaning(c.meaning)
            if !m.isEmpty { r["meaning_now"] = String(m.prefix(300)) }
            if !c.note.isEmpty { r["said_before"] = String(c.note.prefix(200)) }
            if let ex = c.example, !ex.isEmpty { r["notes"] = String(ex.prefix(400)) }
            return r
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["cards": rows], options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// 返事から id → 問題文と言い換え。空や長すぎるものは捨てる
    public static func parse(_ raw: String) -> [String: Fixed] {
        guard let json = Logic.extractJsonObject(raw), let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["cards"] as? [[String: Any]] else { return [:] }
        var out: [String: Fixed] = [:]
        for row in list {
            guard let id = row["id"] as? String, let cue = (row["cue"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            if cue.isEmpty || cue.count > 80 { continue }
            let alts = ((row["alts"] as? [String]) ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.count <= 120 }
            out[id] = Fixed(cue: cue, alts: Array(alts.prefix(2)))
        }
        return out
    }

    /// 問題文と言い換えを付ける（意味の欄は変えない）。答えと同じ文が返ってきたもの（訳になっていない）は付けない
    public static func apply(_ list: [PhraseCard], fixed: [String: Fixed]) -> [PhraseCard] {
        list.map { c in
            guard let f = fixed[c.id], f.cue.lowercased() != c.phrase.lowercased() else { return c }
            var c = c
            c.cue = f.cue
            let alts = f.alts.filter { $0.lowercased() != c.phrase.lowercased() }
            if !alts.isEmpty { c.alts = alts.joined(separator: "\n") }
            return c
        }
    }

    /// 言い換えを 1 行ずつ
    public static func altLines(_ c: PhraseCard) -> [String] {
        (c.alts ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
}
