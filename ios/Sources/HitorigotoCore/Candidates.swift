import Foundation

/// 「前に言えなかった表現」の候補（アプリ版だけ。拡張の phrase-core.js には無いので突き合わせの対象外）。
///
/// 考え方（2026-10-15 本人要望・定石は Duolingo の「自分のミスから毎日の復習を組む」）:
///   - 過去の「直すべし」と「英語ならこう」は、表現集に入れなければ二度と出てこなかった。
///     そこで話す画面の最初に、まだ表現集に入っていない直しを数個だけ出し、
///     「今日使ってみる」を選んだものだけ表現集＋今日の表現に入れる（あとは表現集の間隔反復に任せる）
///   - 出す順: 何度も直された（recurring）＞ ちょうど 1・3・7・14・30・60 日前の話（「以前こういう話をしました」）＞ 新しい順
///   - 「今日は使わない」は責めずにしばらく寝かせる（1 回目 3 日・2 回目 7 日・以降 21 日）。
///     「もう出さない」を押したものだけ二度と出さない
public enum Candidates {

    public static let defaultLimit = 4
    public static let lookbackDays = [1, 3, 7, 14, 30, 60]
    public static let snoozeDays = [3, 7, 21]
    /// 長すぎる直し（段落ごと書き直したもの）は、独り言に混ぜる表現にならないので出さない
    public static let maxLength = 90

    public struct Item: Equatable, Sendable, Identifiable {
        public var id: String { key }
        /// phraseKey(phrase)。寝かせた記録のキー
        public var key: String
        /// 表現集に入れる形（直した後の英語）
        public var phrase: String
        /// 言ってしまった形（日本語で言ったときはその日本語）
        public var said: String
        public var reason: String
        /// issue（直すべし）| ask（日本語で言った分）
        public var origin: String
        public var kind: String
        /// その直しが出た日（YYYY-MM-DD）
        public var date: String
        /// 何回直されたか（同じ表現が別の日にも出たら数える）
        public var count: Int
    }

    /// セッション id（ISO 日時）→ 端末の暦の日付
    public static func sessionDay(_ id: String) -> String? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d = f.date(from: id) ?? ISO8601DateFormatter().date(from: id) else { return nil }
        return Logic.todayStamp(d)
    }

    static func clean(_ s: String) -> String { Logic.collapseSpaces(s).trimmingCharacters(in: CharacterSet(charactersIn: " .")) }

    /// 記録全体から候補を集める（同じ表現は 1 つにまとめ、いちばん新しい日の文脈を残す）
    public static func collect(_ sessions: [Session], phrases: [PhraseCard]) -> [Item] {
        var map: [String: Item] = [:]
        func put(_ phrase: String, said: String, reason: String, origin: String, kind: String, date: String) {
            let p = clean(phrase)
            guard !p.isEmpty, p.count <= maxLength else { return }
            guard PhraseLogic.phraseKey(p) != PhraseLogic.phraseKey(clean(said)) else { return }
            guard PhraseLogic.findPhrase(phrases, p) == nil else { return }
            let k = PhraseLogic.phraseKey(p)
            if var cur = map[k] {
                cur.count += 1
                if date > cur.date { cur.date = date; cur.said = said; cur.reason = reason }
                map[k] = cur
            } else {
                map[k] = Item(key: k, phrase: p, said: clean(said), reason: reason, origin: origin, kind: kind, date: date, count: 1)
            }
        }
        for s in sessions where s.folded != true {
            guard let day = sessionDay(s.id) else { continue }
            for it in s.issues {
                guard let orig = it.original, !orig.isEmpty else { continue }
                put(it.suggestion, said: orig, reason: it.reason ?? "", origin: "issue",
                    kind: it.type == "vocabulary" ? "word" : "phrase", date: day)
            }
            // 会話の記録は、被りで教わった言い方を外した asks を会話から取り直す（印の無い昔の記録のため）
            let asks = s.talk.map { Talk.learnerAsks($0) } ?? (s.asks ?? [])
            for a in asks {
                guard let way = a.ways.first else { continue }
                put(way, said: a.said, reason: a.note, origin: "ask", kind: "phrase", date: day)
            }
        }
        return Array(map.values)
    }

    /// 今日出す候補を選ぶ。今日の分の直しは結果画面で見たばかりなので出さない
    public static func pick(_ items: [Item], today: String, states: [String: CandidateState],
                            limit: Int = defaultLimit) -> [Item] {
        let open = items.filter { it in
            guard it.date < today else { return false }
            guard let st = states[it.key] else { return true }
            if st.dismissed { return false }
            if let until = st.until, until > today { return false }
            return true
        }
        func score(_ it: Item) -> Int {
            let ago = PhraseLogic.daysBetween(it.date, today)
            var s = 0
            if it.count >= 2 { s += 100 + it.count }
            if lookbackDays.contains(ago) { s += 50 }
            return s
        }
        return open.sorted { a, b in
            let sa = score(a), sb = score(b)
            if sa != sb { return sa > sb }
            if a.date != b.date { return a.date > b.date }
            return a.key < b.key
        }.prefix(limit).map { $0 }
    }

    /// 「今日は使わない」: 寝かせる回数が増えるほど長く寝かせる
    public static func snooze(_ state: CandidateState?, today: String) -> CandidateState {
        var st = state ?? CandidateState()
        let days = snoozeDays[min(st.snoozes, snoozeDays.count - 1)]
        st.snoozes += 1
        st.until = PhraseLogic.addDays(today, days)
        return st
    }

    public static func dismiss(_ state: CandidateState?) -> CandidateState {
        var st = state ?? CandidateState()
        st.dismissed = true
        return st
    }
}

/// 候補 1 件の扱い（寝かせた日・もう出さない）。キーは phraseKey
public struct CandidateState: Codable, Equatable, Sendable {
    public var until: String?
    public var snoozes: Int
    public var dismissed: Bool

    public init(until: String? = nil, snoozes: Int = 0, dismissed: Bool = false) {
        self.until = until; self.snoozes = snoozes; self.dismissed = dismissed
    }
}

/// 「覚えてますか？」クイズの出題日（アプリ版だけ。2026-10-15 本人要望「暗記アプリのように何日か後にまた出す」）。
/// 表現集の間隔（独り言で使えたか）とは別に、カードで言えたか（rok / rng）だけで決める。
/// rebuild（拡張と突き合わせる層）には手を入れず、履歴から読み取るだけ
public enum Quiz {

    /// 続けて言えた回数ごとの間隔（日）
    public static let ladder = [1, 3, 7, 14, 30, 60]

    /// 問題文。意味があれば意味、無ければ言ってしまった形。どちらも無い表現は出題しない
    public static func cue(_ c: PhraseCard) -> String? {
        // 答えに合う訳が付いていれば、それを問題文にする（意味の欄が場面の説明のままだと、答えが 1 つに決まらない・2026-12-02）
        if let q = c.cue, !q.isEmpty { return q }
        let m = PhraseLogic.cleanMeaning(c.meaning)
        if !m.isEmpty { return m }
        if !c.note.isEmpty { return "✗ \(c.note)" }
        return nil
    }

    /// 出だしの手がかり。同じ問題文の表現がほかにもあるときだけ、答えの最初の 2 語を返す
    /// （「英語ならこう」の 2 通りを両方入れると意味の文が同じになり、どちらを答えるのか分からない・2026-11-30 本人の指摘）
    public static func opening(_ c: PhraseCard, among list: [PhraseCard]) -> String? {
        guard let mine = cue(c) else { return nil }
        guard pool(list).contains(where: { $0.id != c.id && cue($0) == mine }) else { return nil }
        let words = c.phrase.split(separator: " ")
        guard words.count > 2 else { return nil }
        return words.prefix(2).joined(separator: " ") + " …"
    }

    /// 次に出す日。まだ一度も答えていなければ入れた翌日（入れたばかりで答えを見た直後には問わない）
    public static func due(_ c: PhraseCard) -> String {
        let answers = c.history.filter { $0.r == "rok" || $0.r == "rng" }.sorted { $0.d < $1.d }
        guard let last = answers.last else { return PhraseLogic.addDays(c.added, 1) }
        if last.r == "rng" { return PhraseLogic.addDays(last.d, 1) }
        var streak = 0
        for a in answers.reversed() { if a.r == "rok" { streak += 1 } else { break } }
        return PhraseLogic.addDays(last.d, ladder[min(streak - 1, ladder.count - 1)])
    }

    /// クイズの答えがどの独り言から来たか。答えは「その話の流れでの言い方」なので、流れを一緒に見せる
    public struct Source: Equatable, Sendable {
        public var sessionId: String
        public var topic: ExplainTopic
        /// 修正版のうち、その表現が出てくる文と、その 1 つ前の文
        public var context: String
    }

    /// 表現カードの元になった直し（または「英語ならこう」）と、その話の流れを探す。見つからなければ nil
    public static func source(_ c: PhraseCard, sessions: [Session]) -> Source? {
        let key = PhraseLogic.phraseKey(c.phrase)
        for s in sessions where s.folded != true {
            var topic: ExplainTopic?
            if let it = s.issues.first(where: { PhraseLogic.phraseKey($0.suggestion) == key }) { topic = ExplainTopic(issue: it) }
            else if let it = (s.moreFixes ?? []).first(where: { PhraseLogic.phraseKey($0.suggestion) == key }) {
                topic = ExplainTopic(kind: "issue", original: it.original, suggestion: it.suggestion, reason: it.note)
            } else if let a = (s.asks ?? []).first(where: { $0.ways.contains { PhraseLogic.phraseKey($0) == key } }) { topic = ExplainTopic(ask: a) }
            guard let topic else { continue }
            return Source(sessionId: s.id, topic: topic, context: context(of: c.phrase, in: s.correctedText ?? ""))
        }
        return nil
    }

    /// 文章から、表現にいちばん語が重なる文と、その 1 つ前の文を取り出す
    public static func context(of phrase: String, in text: String) -> String {
        let ranges = sentenceRanges(text)
        guard !ranges.isEmpty else { return "" }
        func words(_ t: String) -> Set<String> { Set(t.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)) }
        let want = words(phrase)
        guard !want.isEmpty else { return "" }
        var best = -1, bestScore = 0
        for (i, r) in ranges.enumerated() {
            let score = want.intersection(words(r)).count
            if score > bestScore { best = i; bestScore = score }
        }
        guard best >= 0, Double(bestScore) / Double(want.count) >= 0.5 else { return "" }
        return (best > 0 ? ranges[best - 1] + " " : "") + ranges[best]
    }

    /// 文ごとに切る（句点も残す）
    static func sentenceRanges(_ text: String) -> [String] {
        var out: [String] = [], cur = ""
        for ch in text.replacingOccurrences(of: "\n", with: " ") {
            cur.append(ch)
            if ".!?".contains(ch) { let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }; cur = "" }
        }
        let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }
        return out
    }

    /// 出題できる表現（しまったものは出さない）
    public static func pool(_ list: [PhraseCard]) -> [PhraseCard] {
        list.filter { $0.status != "archived" && cue($0) != nil }
    }

    /// 今日の問題（期日の古い順）
    public static func dueToday(_ list: [PhraseCard], today: String) -> [PhraseCard] {
        pool(list).filter { due($0) <= today }.sorted { a, b in
            let da = due(a), db = due(b)
            return da != db ? da < db : a.added < b.added
        }
    }

    /// 今日の分が無いとき、次に出る日
    public static func nextDue(_ list: [PhraseCard], today: String) -> String? {
        pool(list).map(due).filter { $0 > today }.min()
    }
}
