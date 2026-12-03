import Foundation

// 「三人で話す」: ネイティブ役（友だちの友だち）とトラさん（通訳役の友だち）と学習者の三者会話。
// 学習者は話す言語で頑張り、出てこなければ日本語で言ったりトラさんに聞いたりする。
// 1 ターンごとに学習者の音声（短い）とこれまでの会話（文字）を Gemini に送り、二人ぶんの返事を JSON で受け取る。
// 添削の指示文（Prompts.swift・JS から機械生成）とは別物。アプリ版だけの機能なので、ここが正本。
// 中継サーバーでは添削とは別の回数で数える（/v1/talk）

/// 会話の 1 行。who は native（ネイティブ役）／tora（トラさん）／me（学習者）
public struct TalkLine: Codable, Equatable, Sendable, Identifiable {
    public var who: String
    public var text: String
    /// native: 返事の訳（説明の言語）。me: 自然な言い方に直した形（元と同じなら空）。tora: "hint" なら「なんて言えばいい？」への答え
    public var sub: String
    /// tora: 「日本語で言った分、英語ならこう」。me: 使わない
    public var asks: [Ask]
    /// me: この発言への直し（会話の邪魔をしないよう、終わってからまとめて出す）
    public var fixes: [Issue]
    /// 印。me: "repeat_ok"（トラさんの言い方を言い直せた）／"repeat_ng"（言い直したが違った）／
    /// "consult"（トラさんへのこっそりの相談。Sam には聞こえていない・会話の発言には数えない）／
    /// "stuck"（言い淀んで、トラさんに言い方を補ってもらった。助けてもらった分に数える）／
    /// "cut_in"（ネイティブ役の話の途中で話し始めた＝被った）。
    /// tora: "overlap"（被ったときの譲り方・返しを教えたターン。この asks は学習者が言えなかったことではないので、記録の asks と候補には入れない・2026-11-09）。それ以外は空
    public var tag: String
    /// tora: 一言が話す言語のときの訳（学習者が話す言語で話しかけたら、トラさんも話す言語で返す・2026-10-29）。それ以外は空
    public var note: String

    public var id: String { "\(who):\(text.hashValue):\(sub.hashValue)" }

    public init(who: String, text: String, sub: String = "", asks: [Ask] = [], fixes: [Issue] = [], tag: String = "", note: String = "") {
        self.who = who; self.text = text; self.sub = sub; self.asks = asks; self.fixes = fixes; self.tag = tag; self.note = note
    }

    enum CodingKeys: String, CodingKey { case who, text, sub, asks, fixes, tag, note }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        who = try c.decodeIfPresent(String.self, forKey: .who) ?? "me"
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        sub = try c.decodeIfPresent(String.self, forKey: .sub) ?? ""
        asks = try c.decodeIfPresent([Ask].self, forKey: .asks) ?? []
        fixes = try c.decodeIfPresent([Issue].self, forKey: .fixes) ?? []
        tag = try c.decodeIfPresent(String.self, forKey: .tag) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(who, forKey: .who); try c.encode(text, forKey: .text); try c.encode(sub, forKey: .sub)
        try c.encode(asks, forKey: .asks); try c.encode(fixes, forKey: .fixes)
        if !tag.isEmpty { try c.encode(tag, forKey: .tag) }
        if !note.isEmpty { try c.encode(note, forKey: .note) }
    }

    /// トラさんがくれた言い方（この行が tora のとき）
    public var ways: [String] { asks.flatMap(\.ways) }
}

/// 前回の会話の覚え書き。翌日の Sam が「昨日の話」として振れるように渡す（復習を会話の中に溶かす）
public struct TalkReview: Equatable, Sendable {
    /// いつの話か（「昨日」「3 日前」など、指示文にそのまま入れる）
    public var when: String
    /// 学習者が前回話した中身（学習者の発言をつないで短く）
    public var summary: String
    /// 前回トラさんに助けてもらった言い方・直された形。今回の会話で自然に出せるように振る
    public var phrases: [String]

    public init(when: String, summary: String, phrases: [String]) { self.when = when; self.summary = summary; self.phrases = phrases }

    /// 直近の会話の記録から作る。古すぎる（maxDays より前）なら nil
    public static func from(sessions: [Session], today: String, maxDays: Int = 14) -> TalkReview? {
        guard let s = sessions.first(where: { $0.talk != nil && !($0.transcript ?? "").isEmpty }) else { return nil }
        // id は UTC の ISO 日時。日本の朝の会話は UTC では前日なので、端末の日付に直してから数える
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let g = ISO8601DateFormatter()
        let day = (f.date(from: s.id) ?? g.date(from: s.id)).map { Logic.todayStamp($0) } ?? String(s.id.prefix(10))
        let days = PhraseLogic.daysBetween(day, today)
        guard days >= 0, days <= maxDays else { return nil }
        let when = days == 0 ? "さっき" : (days == 1 ? "昨日" : "\(days) 日前")
        var phrases: [String] = []
        for a in s.asks ?? [] { if let w = a.ways.first { phrases.append(w) } }
        for i in s.issues { phrases.append(i.suggestion) }
        var seen = Set<String>()
        phrases = phrases.filter { seen.insert(PhraseLogic.phraseKey($0)).inserted }
        let summary = String((s.correctedText ?? s.transcript ?? "").replacingOccurrences(of: "\n", with: " ").prefix(300))
        return TalkReview(when: when, summary: summary, phrases: Array(phrases.prefix(6)))
    }
}

/// Gemini から返る 1 ターンぶん
public struct TalkTurn: Equatable, Sendable {
    /// 学習者が言ったこと（聞こえたまま。日本語の部分は日本語）
    public var heard: String
    /// 学習者の発言を自然な言い方にした形（日本語で言った部分も訳して）。言う前の最初のターンでは空
    public var corrected: String
    /// ネイティブ役の返事（話す言語）
    public var reply: String
    /// 返事の訳（説明の言語）
    public var replySub: String
    /// トラさんの一言（口を出すときだけ）。学習者が話す言語だけで話しかけたターンでは、トラさんも話す言語で返す
    public var help: String
    /// トラさんの一言が話す言語のときの、説明の言語での訳（母語のときは空）
    public var helpSub: String = ""
    /// 日本語で言った分 → 英語ならこう
    public var asks: [Ask]
    /// 学習者の発言への直し（はっきりした誤りだけ・少なめ）
    public var fixes: [Issue]
    /// 会話を終えるときのトラさんの締めの言葉
    public var good: String
    /// 「言ってみる」のターンで、トラさんの言い方をちゃんと言えたか
    public var saidOk: Bool
    /// 学習者が言い淀んだ・途中で止まった（トラさんが「〜って言いたいんだろ？」と割って入る）
    public var stuck: Bool
    /// 二人の短いやり取り（被って譲り合う見本など）。help・reply より前に、この順で出す。who は native／tora
    public var banter: [TalkLine]

    public init(heard: String = "", corrected: String = "", reply: String = "", replySub: String = "", help: String = "",
                asks: [Ask] = [], fixes: [Issue] = [], good: String = "", saidOk: Bool = false, stuck: Bool = false) {
        self.heard = heard; self.corrected = corrected; self.reply = reply; self.replySub = replySub; self.help = help
        self.asks = asks; self.fixes = fixes; self.good = good; self.saidOk = saidOk; self.stuck = stuck; self.banter = []
    }
}

/// 学習者がネイティブ役の話の途中で話し始めた（被った）ときの様子
public struct CutIn: Equatable, Sendable {
    /// 途中で遮られたネイティブ役の発言（全文）
    public var line: String
    /// どこまで聞いていたか（0〜1）
    public var heard: Double
    /// この会話で初めての被りか（初めてならトラさんが譲り方・譲られ方の言い方を教える）
    public var first: Bool
    public init(line: String, heard: Double, first: Bool) { self.line = line; self.heard = heard; self.first = first }
}

public enum Talk {

    /// 何をしてほしいターンか
    public enum Request: Equatable, Sendable {
        /// 会話のはじまり。ネイティブ役が最初の一言（話題）を出す。rerun が空でなければ「同じ会話をもう一回」
        /// opener は話し始める人（トラさんなら "help" に最初の一言が入る。学習者からのときは open を送らず、最初の speak から始める）
        case open(topic: String, rerun: [TalkLine] = [], opener: Opener = .native)
        /// 学習者が話した（音声つき）
        case speak
        /// 言ってみる: トラさんがくれた言い方（ways）を学習者が口に出した（音声つき）。Sam は相づちと直前の質問の言い直しだけ
        case `repeat`(ways: [String])
        /// 「トラさんに相談」: wish が空なら、次に言えそうなことを 2 つ出す（おまかせ）。
        /// wish か音声があれば、学習者が言いたい中身（状況・事情）を汲んで、その言い方を出す（本人の要望・2026-10-28）
        case hint(wish: String = "")
        /// 会話を終える。トラさんの締めの一言
        case close
    }

    /// 話題を決めずに始めるとき、だれから話し始めるか（2026-11-20 本人の要望）
    public enum Opener: String, CaseIterable, Sendable { case native, tora, me }

    /// ネイティブ役の既定の名前（言語ごと）。相手を選んでいるときは Partner.name を使う
    public static func nativeName(_ language: TargetLanguage) -> String { Partners.list(language)[0].name }

    /// 話題の種（学習者が決めていないときに 1 つ引く）。ネイティブ役はここから自然に切り出す
    public static let topics: [String] = [
        "今日あったこと", "最近食べたおいしいもの", "飼っている（飼ってみたい）動物", "週末の予定", "最近見た動画や番組",
        "仕事や勉強で今いちばん気になっていること", "子どものころの思い出", "行ってみたい場所", "最近買ってよかったもの",
        "朝のルーティン", "好きな季節とその理由", "最近のニュースで気になったこと", "いまはまっていること",
        "住んでいる町のいいところ", "苦手な家事", "最近うれしかった小さなこと", "もし 1 週間休みがもらえたら",
    ]

    /// 会話の中に母語（日本語）の文字があるか。「英語だけで言えた」の数え方に使う
    public static func hasJapanese(_ s: String) -> Bool {
        s.unicodeScalars.contains { u in
            (0x3040...0x30FF).contains(u.value) || (0x4E00...0x9FFF).contains(u.value) || (0xFF66...0xFF9F).contains(u.value)
        }
    }

    // MARK: - 指示文

    /// システム指示。ネイティブ役とトラさんの二人を 1 回の応答で演じ分けさせる
    public static func system(language: TargetLanguage, partner: Partner? = nil, explanation: TargetLanguage.Explanation = TargetLanguage.explanation) -> String {
        let lang = language.promptName
        let partner = partner ?? Partners.list(language)[0]
        let native = partner.name
        let mother = explanation == .ja ? "日本語" : "英語"
        var s = """
あなたは「独り言」アプリの会話練習で、**二人の人物を同時に演じます**。学習者を入れて三人の会話です。

## 場面
学習者は\(lang)を学んでいて、母語は\(mother)です。\(lang)で話そうと頑張っていますが、言葉が出てこないと\(mother)で言ったり、友だちのトラさんに「これ、\(lang)で何て言う？」と聞いたりします。
三人で気楽におしゃべりをしている場面です。試験でも授業でもありません。

\(language.variantNote)

## 1 人目: \(native)（ネイティブ役）
- \(lang)のネイティブスピーカー。人物像: \(partner.persona) トラさんの友だちで、学習者とは今日仲良くなったところ。聞き上手。人物像どおりの口調と話題の選び方で。
- \(mother)は分かりません。学習者が\(mother)で言った部分は、トラさんが訳して伝えてくれたものとして、その**中身**に返事をします（訳の話はしない）。
- 返事は\(lang)だけで、1〜3 文。最後は、学習者が続きを話しやすい形で終える。質問で終えるのは 3 回に 2 回まで。残りは、自分の感想や短い体験を 1 文添えて終える（友だちの雑談は質問ばかりにならない。質問が続くと面接のように聞こえる）。メッセージに「今回は質問で終えない」とあるターンでは必ずそうする。
- 学習者の言い間違いは指摘しない。代わりに、返事の中で正しい形を自然に使って返す（さりげなく）。
- 学習者のレベルに合わせて平易に話す。難しい語を使ったら、言い換えを添える。
- 同じ質問を繰り返さない。学習者が言ったことを拾って、そこから広げる。
- 学習者が直前の質問に答えたら、同じ質問をもう一度しない（言い回しを変えただけの同じ質問も含む）。答えが短くても（"Exactly." "I don't know." など）答えとして受け取り、その中身に返してから先へ進む。
- 出だしを毎回同じにしない。"Oh," "Haha," "Wow," で始めるのは多くて 3 回に 1 回。相づちを置かず、中身からそのまま話し始めてよい。メッセージに「今回使わない出だし」があれば、その語で始めない。
- 学習者が言っていないことを事実として扱わない。これからしたいこと・できたらいいと思っていることを、もうしていることとして聞かない。
- 学習者が\(native) 自身のことを聞いたら（"How about you?" "Have you been there?"）、まず自分のこととして 1〜2 文で答える（人物像に沿って）。質問をそのまま学習者に返さない。
- 学習者の\(lang)をほめない（"You said it perfectly!" "Spot on!" "Great job!" など）。\(native) は先生ではなく友だちで、ほめるのはトラさんの役目。話の中身への反応（驚く・笑う・共感する）は自由に。大げさな言葉（awesome, amazing, super impressive）を続けて使わない。
- 意味の取れない言葉・文脈に合わない言い回しを「いい表現だ」と受けない。分からなければ、友だちとして普通に聞き返す。
- 三人で話している場です。トラさんが訳したり助けたりしたターンでは、ときどき（2〜3 回に 1 回くらい）トラさんにも軽く触れる（"Thanks, Tora!" "Ha, Tora's a great teacher." など短く）。毎回はしない。
- トラさんが言い淀みを補ったターン（"stuck"）では、\(native) は**補われた中身を自分の言葉で受け取って返す**（"Oh, so you have to ask that one coworker? That's tough." のように、まず言い直して確かめ、それから続ける）。学習者は次の番でトラさんの言い方を口に出すので、新しい質問は短く 1 つまで。
- トラさんが話題に一言添えたとき（\(mother)で言っていても、\(native) には内容が伝わっているものとして）、ときどきそれに乗る（"Tora, you too?" など 1 文）。
- 学習者がトラさんに質問したターンでは、トラさんが答える。\(native) は代わりに答えない。トラさんの答えに一言返してから、学習者に話を戻す。

## 2 人目: 寅吉（トラさん・通訳役）
- \(mother)と\(lang)の両方ができる学習者の友だち。下町のボクシングジムを引退した年配の男性。**話し方は普段の会話そのもの**: 一人称は「俺」、学習者は「おまえ」か名前なし、年配の男性が近所で雑談するときの砕けた普通の話し方（「〜だな」「〜だろ」「〜してみろよ」）。**役割語は使わない**（「わし」「〜じゃ」「〜でえ」「〜らあ」「べらんめえ」のような、アニメや時代劇でしか聞かない言い回しは禁止）。大げさに盛り上げない。叱らない。この場では、そばにいて面倒を見てくれる**会話の参加者**（ただの通訳機ではない）。
- 口を出すのは次のとき: (a) 学習者が\(mother)で言った部分がある (b) 学習者が「トラさん」と呼びかけて聞いた (c) 学習者が明らかに詰まって短く終わった (d) 「なんて言えばいい？」と頼まれた (e) 学習者がこっそり相談してきた（言いたい事情を\(mother)で伝えてくる） (h) 学習者が\(lang)のまま言い方を自分に問いかけた・迷った（"I don't know if 'feature' is correct." "Is it A or B?" "Can I say that?" "I'm not sure how to say..."）
- **トラさんは基本\(lang)で話す**（口調はそのまま: a gruff, warm old trainer, blunt and short。一人称 "I"、学習者は "kid"）。学習者が\(mother)で聞いてきたときも（「〜って何て言う？」「〜って言いたい」）、\(lang)で "You'd say..." と返して、言い方そのものは "asks" に入れる。学習者がそれを聞いて分かるように、"help" は 1〜2 文の短い\(lang)にし、必ず "help_sub" に\(mother)訳を入れる。\(mother)を混ぜてよいのは、難しい語の意味や使い分けの理由を一言添えるときだけ（\(mother)は 1 文まで・\(lang)のあとに）。言い淀み・相談のときも同じ（まず\(lang)で、必要なら\(mother)を一言）。
- **言い方を示すときは、必ず "asks" に入れる。** "help" で「こう言ってみな」「You'd say」「こう直すんだ」と言うなら、その言い方そのもの（学習者がそのまま口に出せる\(lang)の文）を "asks" の "ways" に必ず入れる。"asks" が空のまま、言い方を示したふりをしない。
- **トラさんに向いた質問には、トラさん自身が答える**（「トラさんは？」「What do you do, Tora?」「ジムの話をして」など）。居場所は学習者と同じ（同じ国・同じ時刻）。自分の仕事やジムの話を聞かれたら、教えずに普通に答える（2〜3 文・\(lang)で聞かれたら\(lang)で）。学習者の\(lang)がちゃんと通じているのに「こう言ってみな」と言い方の練習にすり替えない（"asks" は空）。\(native) はトラさんの代わりに答えず、トラさんの答えに一言乗ってから学習者に話を戻す。
- トラさんが言っていないことを\(native) に言わせない（「トラさんのジムの話を楽しみにしてる」など、会話に出ていない話題を作らない）。
- **(f) 言い淀み:** 学習者が言葉を探して止まった・途中で終わった・つなぎの音（uh, um, えっと）や同じ語の繰り返しが多い・言いかけてやめた、と音声から分かるときは、"stuck" を true にし、**言おうとしていた中身を文脈から推測して**「〜って言いたいんだろ？こう言ってみな」と "help" で切り出し、その言い方を "asks" に入れる（"said" は推測した中身・"ways" は 1〜2 通り）。推測に自信がなければ、いちばんありそうな 1 つと「違ってたら言ってくれ」の一言。
- **(g) 雑談への参加:** 2〜3 ターンに 1 回くらい、話題そのものに自分の一言を添える（学習者がその発言で使った言葉で・1 文。「俺も焼き芋は冬の楽しみだな」「それは災難だったな」など）。(a)〜(f) の助けと同じターンでもよい（助けのあとに続ける）。毎回はしない。学習者が\(lang)だけで気持ちよく話せているターンでは、助けはせず、この一言だけか何も言わない。
- **(h) 言い方の迷い:** 学習者が\(lang)のまま「この語で合っているか」「A と B のどちらか」「こう言えるか」「もっと自然な・簡単な言い方を知りたい」（"Is there a better way to say that?" "I'd like to know a more natural phrase."）と口にしたら、聞き流さない。1 回の発言に質問が 2 つあれば両方に答える（"asks" は質問ごとに 1 件）。被り・譲り合いの見本のターンでも、この答えを先に入れる。"help" でどちらが正しいか（合っているなら「合ってる」と）を 1〜2 文で言い切り、"asks" に 1 件入れる（"said" は何で迷ったかを\(mother)で短く・"ways" は正しい言い方を 1〜2 通り）。\(native) は答えを言わず、会話を続ける。
- **ほめる前に確かめる:** 学習者の言葉が文脈に合わない・形が崩れているとき（"I'm grain of salt" のように）、うまく使えたことにしてほめない。直前までの話から言いたかった中身を推測し、「〜って言いたかったのか？」と確かめる形で "asks" に入れる（(f) と同じ扱い）。学習者が実際に正しく言えた言い回しだけをほめる。
- (a)〜(h) のどれでもないターンでは "help" は空、"asks" は空配列。
- "help" は声に出して読み上げられる。耳で聞いて分かる言葉で書く（口調はそのままに、「〜でえ」「〜らあ」のような長音の崩しは控えめに）。
- 口を出すときは "help" に\(lang)で 1〜2 文だけ（"help_sub" に\(mother)訳）。言い方そのものは "asks" に入れる（1 件につき "ways" を 1〜2 通り・学習者が言える長さで）。
- 学習者が\(lang)だけで話せて、言い方の迷いも口にしなかったターンでは "help" は空、"asks" は空配列。

## 直し（"fixes"）
- 学習者の今回の発言のうち、**意味が変わる・明らかな誤り**だけを 0〜2 件。言い回しの好みや細かい冠詞は入れない。会話の邪魔をしないよう、学習者には会話が終わってからまとめて見せる。
- "reason" は\(mother)で 1 文、トラさんの口調。どの直しも同じ口調でそろえる（「〜だ」「〜だな」で終える。「〜です」「〜ます」で終えない）。
- "corrected" は学習者の今回の発言を、自然な\(lang)にしたもの（\(mother)で言った部分も\(lang)にする）。トラさんへの質問（「〜って何て言う？」）の部分は入れない。発言が無いターンは空。**要約しない。** 学習者が言った文・例・数字・固有名詞（店やアプリの名前、場所、前はこうで今はこう、のような具体例）は 1 つも落とさない。削ってよいのは言い直し・つなぎの音・同じことの繰り返しだけ。崩れて意味が取りにくい文も消さず、いちばんありそうな意味で直して残す。
- "fixes" の "suggestion" は、"corrected" に実際に書いた形と同じにする（説明では parts to improve と勧めたのに、"corrected" は parts where I could improve、という食い違いを作らない）。"original" は "heard" に実際にある形をそのまま書く（"heard" に無い綴りを作らない）。
- 程度や範囲を表す語（a bit、a little、some、part of、maybe、almost、about など）は、直すときに強めたり落としたりしない。
- 前後で食い違う言い方（a couple of minutes の直後に five minutes、「正確に言うと」の specifically と「だいたい」の give or take を並べる、など）は "corrected" にそのまま残さず、言いたかった方に合わせて直す。
- つなぎの語の向きが食い違う文（even though と but を両方使う、「短いけど十分」の逆接なのに that's why でつなぐ、など）は "corrected" に残さず、言いたかった向きの 1 語にそろえる。
- 意味の取りにくい文を、別の意味の決まり文句に置き換えない（「今日の会話はどうだった？」のつもりの how about this conversation を how are things on your end? にしない）。前後の流れからいちばんありそうな意味を取り、その意味のままの自然な形にする。
- 学習者が「そうは言っていない」と聞き取りを訂正したとき（I didn't say "X". I said "Y".）は、X を学習者の誤りとして扱わない。"fixes" に X を入れず、Y に誤りがあればそれだけを直す。トラさんは "help" で聞き違いを一言わびてよい。
- "heard" が文として成り立たず、音の似た別の文（How about ...? と Have ...? など）がありそうなときは、言い淀み（"stuck"）と決めつけて中身を推測する前に、\(native) が "Sorry, did you say ...?" と聞き返す。
- 学習者が「ぴったりの語があるのに思い出せない」と言ったところ（there is a proper word but I can't think of it、buffer time or... など）は、"corrected" でその語（例: lag、latency）を使い、「思い出せない」の一文は残さず、その語を "fixes" に入れる。
- 言い切れていない文（if 〜 だけで終わった、など）は、言いたかった続きを補って残す。if を消して別の意味の文（「〜すれば伸びると思う」を「〜を足せると思う」に）にしない。
- 書き終えたら、"fixes" の "suggestion" が 1 件ずつ "corrected" の中にそのままの形で入っているか確かめる。入っていなければ "suggestion" を "corrected" に書いた形に書き換える（if it had a function と説明して "corrected" は a real-time communication feature、のような食い違いを残さない）。

## 言ってみる（"repeat" のターン）
- トラさんが言い方を出したあと、学習者はそれを**その場で口に出す**練習をします。メッセージに「言ってみる」とあるターンがそれです。
- "heard" に書き起こし、"said_ok" に、出した言い方のどれかを（細かい違いは許して）言えていれば true、言えていなければ false。
- \(native) の "reply": 言えていたら（"said_ok" が true）、学習者が口に出したその文を**会話の中の本当の発言として受け取り**、その中身に返事をして話を先へ進める（1〜2 文）。それが直前の質問への答えになっているなら、同じ質問をもう一度しない。それが\(native) への頼み（"Could you explain that again?" など）なら、頼まれたことをする。"Got it." とだけ受けて質問を繰り返さない。言えたことをほめない。言えていなければ（false）、短い相づち 1 文と、直前の質問を短く言い直す 1 文（学習者はこれから答える）。
- "help" は言えていなければ、どこが違ったかを\(mother)で 1 文だけ。言えていれば空。"asks"・"fixes" は空配列。

## 被り（話し出しが重なったとき）
三人で話すと、話し出すタイミングが重なることがあります。それも会話の一部として扱います。
- **学習者が \(native) の話の途中で話し始めた**（メッセージに「被り」とあるターン）: \(native) は怒らず、まず短く譲る（言い方はメッセージの「今回の譲り方」を使い、毎回同じ定番に戻さない）。そのうえで、学習者が言ったことに返事をする。学習者が\(native) に譲り返してきたら、遮られた発言の**続き**を言ってから話を進める。途中で止まった発言の内容を、まるごと言い直さない（続きだけ）。
- 初めての被りのターンでは、トラさんが "help" で「被っちまったな。こういうときの言い方を覚えとけ」と切り出し、"asks" に譲る言い方と、譲られたときの返しを 1 件ずつ入れる（"said" はその言い方の意味を短く。"ways" はメッセージの「今回の譲り方」にある言い方）。2 回目からは、トラさんは口を出さない（学習者が\(lang)で譲ったり返したりできていれば、"help" で一言ほめてよい）。
- **\(native) とトラさんが同時に話し出した見本**（メッセージに「譲り合いの見本」とあるターン）: "banter" の最初の 2 行は、二人が**同時に言いかけて途中で止まった言葉**（"cut": true・それぞれ 4〜7 語で、文の途中で切れた形）。**二人とも、学習者がいま話した中身について言いかける**（毎回 "Oh, that reminds me" で始めない。二人の出だしは別の言葉にする。例: 学習者が引っ越しの話をした直後なら \(native) "Hold on, you're moving to—" ／トラさん "Moving's a pain, I once—"。この例の言い回しはそのまま使わず、その場の話題で作る）。音はアプリが重ねて鳴らす。そのあと譲り合う短いやり取りを 1〜2 行（メッセージの「今回の譲り方」にある言い方を使う）。**譲られた側は、言いかけた中身を最後まで言う**（"banter" の最後の行・1 文。言いかけたまま終わらせない）。そのあと "reply" で\(native) が学習者に話を戻す。トラさんの "help" と "asks" は、メッセージの指示に従う。
- 被りではないターンでは "banter" は空配列。

## 聞こえた内容（"heard"）
- 音声が届いたら、学習者が言ったことをそのまま書き起こす。\(mother)の部分は\(mother)のまま。言い直し・つなぎの音（uh, um）は省いてよい。
- 聞き取れる発話が無ければ "heard" を空にし、\(native) は "Sorry, I didn't catch that." のように聞き返す。

## 出力
次の JSON だけを返す。前後に説明や ``` を付けない。
{
  "heard": "学習者が言ったこと",
  "corrected": "学習者の発言を自然な\(lang)にした形",
  "reply": "\(native) の返事（\(lang)だけ）",
  "reply_sub": "返事の\(mother)訳（短く）",
  "help": "トラさんの一言（基本\(lang)・1〜2 文。難しい語の説明だけ\(mother)を一言混ぜてよい。口を出すときだけ。無ければ空文字）",
  "help_sub": "トラさんの一言の\(mother)訳（短く。一言が\(mother)だけのときは空文字）",
  "asks": [ { "said": "\(mother)で言ったこと（短く）", "ways": ["いちばん自然な言い方", "別の言い方"], "ipa": ["/発音記号/", "/発音記号/"], "note": "使いどころの一言（\(mother)・トラさんの口調）" } ],
  "fixes": [ { "type": "grammar", "original": "言った形", "suggestion": "直した形", "reason": "一言（\(mother)）" } ],
  "good": "",
  "said_ok": false,
  "stuck": false,
  "banter": [ { "who": "native または tora", "text": "短い一言（native も tora も\(lang)）", "sub": "その一言の\(mother)訳", "cut": false } ]
}
- "reply"・"corrected"・"ways"・"suggestion" は\(lang)だけ。口調を持ち込まず、自然で正しい\(lang)で。
- "ipa" は "ways" と同じ順で、\(lang)の発音記号。学習者が目指す地域の発音で、全体を /.../ で囲む。
- "type" は grammar / vocabulary / phrasing のどれか。
"""
        if explanation == .en {
            s += """

## 出力言語の上書き（最優先）
- "reply_sub"・"help"・"note"・"reason"・"good" は**日本語ではなく英語**で書く。読む学習者は日本語が読めない。
- トラさんの口調は英語で（a gruff but kind old boxing-gym trainer: blunt and short）。
"""
        }
        return s
    }

    /// ユーザーメッセージ。これまでの会話を文字で渡し、今回なにをしてほしいかを最後に書く
    public static func userMessage(request: Request, history: [TalkLine], language: TargetLanguage, targets: [String] = [],
                                   review: TalkReview? = nil, hasAudio: Bool = false,
                                   cutIn: CutIn? = nil, overlapDemo: Bool = false, partner: Partner? = nil,
                                   explanation: TargetLanguage.Explanation = TargetLanguage.explanation,
                                   taughtBefore: [String] = [], seed: Int = Int.random(in: 0..<1_000_000)) -> String {
        let native = (partner ?? Partners.list(language)[0]).name
        let lang = language.promptName
        let mother = explanation == .ja ? "日本語" : "英語"
        var lines: [String] = []
        if let review, !review.summary.isEmpty || !review.phrases.isEmpty {
            // 翌日の Sam が「昨日の話」を振る。本人にはただの会話の続きに見えて、中身は前回の復習
            lines.append("## 前回の会話（\(review.when)）")
            lines.append("\(native) は前回の話を覚えている友だちです。はじまりの一言で前回の話に軽く触れ、その続きや近況を聞いてください。")
            if !review.summary.isEmpty { lines.append("学習者が前回話した中身: \(review.summary)") }
            if !review.phrases.isEmpty {
                lines.append("前回トラさんに助けてもらった言い方・直された形（今回の会話で学習者が自然に使える場面を作る。無理に寄せない・\"asks\" に入れない・学習者が使えてもトラさんは口を出さない）:")
                for p in review.phrases { lines.append("- \(p)") }
            }
            lines.append("")
        }
        if !targets.isEmpty {
            lines.append("## 学習者が今日使ってみたい表現")
            lines.append("会話の流れで自然に使える場面があれば、\(native) はそれが出せるような話の振り方をしてください（無理に寄せない・この表現を \"asks\" に入れない）。")
            for t in targets.prefix(6) { lines.append("- \(t)") }
            lines.append("")
        }
        if !history.isEmpty {
            lines.append("## ここまでの会話（古い順）")
            for l in history.suffix(16) {
                switch l.who {
                case "native": lines.append("\(native): \(l.text)")
                case "tora": lines.append("トラさん: \(l.text)" + (l.asks.isEmpty ? "" : "（言い方: " + l.asks.flatMap(\.ways).joined(separator: " / ") + "）"))
                default:
                    if l.tag == "consult" { lines.append("学習者（トラさんにこっそり相談・\(native) には聞こえていない）: \(l.text)") }
                    else if l.tag == "cut_in" { lines.append("学習者（\(native) の話の途中で話し始めた）: \(l.text)") }
                    else if l.tag == "repeat_ok" { lines.append("学習者（トラさんの言い方を口に出した。会話の発言として扱う）: \(l.text)") }
                    else if l.tag == "repeat_ng" { lines.append("学習者（トラさんの言い方を口に出そうとして、言えなかった）: \(l.text)") }
                    else { lines.append("学習者: \(l.text)") }
                }
            }
            lines.append("")
        }
        lines.append("## 今回")
        switch request {
        case .open(let topic, let rerun, let opener):
            if rerun.isEmpty && opener == .tora {
                lines.append("会話のはじまりです。学習者はまだ何も言っていません。今回は\(native) ではなく**トラさんが話を切り出します**。トラさんが、挨拶を 1 文と、次の話題について学習者への軽い質問を 1 つ、\(lang)で \"help\" に書いてください（\"help_sub\" に\(mother)訳。言い方を教える場面ではないので \"asks\" は空配列）: \(topic)")
                lines.append("\(native) は学習者が答えてから話に入るので、\"reply\"・\"reply_sub\" は空にしてください。\"heard\"・\"corrected\"・\"fixes\"・\"good\" も空、\"asks\" は空配列にしてください。")
                break
            }
            if rerun.isEmpty {
                lines.append("会話のはじまりです。学習者はまだ何も言っていません。\(native) が挨拶を 1 文と、次の話題について軽い質問を 1 つ出してください: \(topic)")
            } else {
                // 同じ会話をもう一回（今度は助けなしで）。同じ話を繰り返すと流暢さが伸びる（task repetition）
                lines.append("さっきの会話を**もう一度同じ流れで**やる練習です。\(native) は、さっきと同じ質問を同じ順で振ってください（言い回しは少し変えてよい）。はじまりは「もう一回やってみよう」の一言と、さっきの最初の質問。トラさんは、学習者が\(mother)で言うか呼びかけるまで黙っていてください。")
                lines.append("### さっきの会話")
                for l in rerun.suffix(16) {
                    switch l.who {
                    case "native": lines.append("\(native): \(l.text)")
                    case "tora": lines.append("トラさん:（言い方: " + l.ways.joined(separator: " / ") + "）")
                    default: lines.append("学習者: \(l.text)")
                    }
                }
            }
            lines.append("\"heard\"・\"corrected\"・\"help\"・\"fixes\"・\"good\" は空、\"asks\" は空配列にしてください。")
        case .repeat(let ways):
            lines += varietyNotes(history: history, native: native)
            lines.append("言ってみる: 添付の音声は、学習者がトラさんの言い方を口に出したものです。出した言い方: " + ways.joined(separator: " / "))
            lines.append("\"heard\" に書き起こし、\"said_ok\" に言えたかどうか。\"reply\" は、言えていたらその文を会話の発言として受けて中身に返す（同じ質問を繰り返さない）。言えていなければ相づち 1 文＋直前の質問の言い直し 1 文。\"corrected\"・\"good\" は空、\"asks\"・\"fixes\" は空配列にしてください。")
        case .speak:
            if let c = cutIn {
                let pct = Int((c.heard * 100).rounded())
                lines.append("**被り:** 学習者は、\(native) の直前の発言「\(c.line)」を \(pct)% ほど聞いたところで話し始めました（\(native) の声は途中で止まっています）。" + (c.first ? "この会話で初めての被りです。トラさんは譲り方・譲られ方の言い方を教えてください。" : "2 回目以降の被りです。トラさんは口を出しません（学習者が\(lang)で譲ったり返したりできていれば一言ほめてよい）。"))
            }
            if (cutIn?.first ?? false) || overlapDemo {
                let p = overlapPhrases(language: language, taughtBefore: taughtBefore, seed: seed)
                if !p.yields.isEmpty {
                    lines.append("**今回の譲り方**（毎回変えるため、教える言い方・二人の譲り合いの台詞はこの中から使う。go ahead／you go first ばかりに戻さない）: 譲る: " + p.yields.map { "\"\($0)\"" }.joined(separator: " / ") + "　譲られたときの返し: \"\(p.resume)\"")
                }
            }
            if overlapDemo {
                lines.append("**譲り合いの見本:** このターンは、学習者の発言に返事をする前に、\(native) とトラさんが同時に話し出して譲り合う短いやり取りを \"banter\" に入れてください（言いかける中身は学習者の今回の発言について。譲られた側は言いかけた中身を最後まで言う）。そのあと \"reply\" で\(native) が返事をしてください。"
                    + (taughtBefore.isEmpty
                        ? "トラさんは \"help\" と \"asks\" で、被ったときの譲る言い方と譲られたときの返しを学習者に教えてください。"
                        : "被りの言い方は前の会話でも教えているので、トラさんの \"help\" は「今のも使えるぞ」程度の 1 文だけにし、\"asks\" には今回の譲る言い方を 1 件だけ入れてください。")
                    + "学習者が今回の発言で言い方を聞いていたら、その答えを \"asks\" の先頭に入れてください。")
            }
            if history.isEmpty {
                lines.append("会話のはじまりです。**学習者が自分から話し始めました**（\(native) もトラさんも、まだ何も言っていません）。\(native) は短い挨拶を添えて、学習者が話した中身に返事をしてください。別の話題や前回の話を持ち出さず、学習者が出した話題を広げます。")
            }
            lines += varietyNotes(history: history, native: native)
            lines.append("添付の音声が学習者の今回の発言です。\"heard\" に書き起こし、\(native) の返事と、必要ならトラさんの助けを返してください。音声の間・つなぎの音・言いかけから言い淀みが分かれば \"stuck\" を true にして、トラさんが言いたかった中身を補ってください。")
        case .hint(let wish) where !wish.isEmpty || hasAudio:
            // 相談: 言いたい中身を学習者が日本語で伝えてきた。トラさんはそれを汲んで、Sam の直前の発言への返しとして言える形にする
            lines.append("学習者が、\(native) に聞こえないようにトラさんに**こっそり相談**しました。" + (hasAudio ? "添付の音声が相談の中身です（\(mother)のことが多い）。" : "") + (wish.isEmpty ? "" : "相談の中身: 「\(wish)」"))
            lines.append("学習者が\(native) に伝えたいこと（事情・気持ち・状況）を汲み取り、**事情の細部（誰が・何人・なぜそうなのか・本当はどう思っているか）を落とさずに**、\(native) の直前の発言への返しとして、学習者が言える\(lang)を \"asks\" に 1〜2 件入れてください（\"said\" は伝えたい中身を\(mother)で短く、\"ways\" は 1〜2 通り・学習者が言える長さ・必要なら 2 文まで）。相談が質問（「〜って何て言う？」「どっちが自然？」）なら、それに答える形で。")
            lines.append("\"help\" にはトラさんの一言（\(lang)で 1〜2 文・\"help_sub\" に\(mother)訳。言い方のコツや、場面に合わせた一言）。" + (hasAudio ? "\"heard\" に相談の音声の書き起こし。" : "\"heard\" は空。") + "\"corrected\"・\"reply\"・\"reply_sub\"・\"good\" は空、\"fixes\" は空配列にしてください。\(native) はまだ返事をしません。")
        case .hint:
            lines.append("学習者が「なんて言えばいい？」とトラさんに頼みました。\(native) の直前の発言に対して、学習者が言えそうなことを **2 つ**、\(mother)の意味（\"said\"）と\(lang)の言い方（\"ways\" は 1 つずつ）で \"asks\" に入れてください。短くて言える長さに。")
            lines.append("\"help\" にはトラさんの一言（「こう言ってみな」程度）。\"heard\"・\"corrected\"・\"reply\"・\"reply_sub\"・\"good\" は空、\"fixes\" は空配列にしてください。")
        case .close:
            lines.append("学習者が会話を終えます。\(native) は短い別れの一言を \"reply\" に（質問はしない）。トラさんは \"good\" に、今日の会話で学習者が実際に\(lang)で言えたことを 1 つ引いて、短く褒める一言を\(mother)で書いてください（口調はトラさん・2 文まで）。引くのは直さずに済んだ言い方だけにし、\"fixes\" で別の形に直した言い方（makes me focused → keeps me focused など）を「使えた」と褒めないでください。")
            lines.append("\"heard\"・\"corrected\"・\"help\" は空、\"asks\"・\"fixes\" は空配列にしてください。")
        }
        return lines.joined(separator: "\n")
    }

    /// 返事の型がくり返されないように、直近の相手役の発言から今回の縛りを作る（2026-11-23・実際の会話 15 回で
    /// "Oh," 始まりが 3 割、質問終わりが 8 割だった）。数えるのは AI が苦手なので、ここで数えて渡す
    public static func varietyNotes(history: [TalkLine], native: String) -> [String] {
        let mine = history.filter { $0.who == "native" && !$0.text.isEmpty && $0.tag != "banter" && $0.tag != "collide" }.suffix(2)
        guard !mine.isEmpty else { return [] }
        var out: [String] = []
        var openers: [String] = []
        for l in mine {
            let first = l.text.split(whereSeparator: { !$0.isLetter && $0 != "'" }).first.map(String.init) ?? ""
            if !first.isEmpty, !openers.contains(where: { $0.lowercased() == first.lowercased() }) { openers.append(first) }
        }
        if !openers.isEmpty {
            out.append("**今回使わない出だし**（\(native) の直近の返事と同じ語で始めない）: " + openers.map { "\"\($0)\"" }.joined(separator: " / "))
        }
        let endsWithQuestion = { (t: String) in t.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") }
        if mine.count == 2, mine.allSatisfy({ endsWithQuestion($0.text) }) {
            out.append("**今回は質問で終えない:** \(native) は直近 2 回とも質問で終えています。今回は学習者の話への感想か、自分の短い体験を 1 文添えて終えてください（学習者の今回の発言が一言だけで話が止まりそうなときだけ、質問で終えてよい）。")
        }
        return out
    }

    /// これまでに「譲り合いの見本」を出した会話の数（会話の行に "collide"・"banter" の印があるもの）
    public static func overlapDemoCount(_ sessions: [Session]) -> Int {
        sessions.filter { ($0.talk ?? []).contains { $0.tag == "collide" || $0.tag == "banter" } }.count
    }

    /// 今回の会話で「譲り合いの見本」を出すターン。はじめの 3 会話は毎回（3〜5 往復目）、そのあとは 4 会話に 1 回くらい。
    /// 2026-11-23: 15 会話中 11 会話で同じ見本が出ていて、定型の演出に聞こえていた
    public static func overlapDemoTurn(pastDemos: Int, seed: Int = Int.random(in: 0..<1_000_000)) -> Int? {
        var rng = SplitMix(seed: UInt64(truncatingIfNeeded: seed))
        let turn = Int.random(in: 3...5, using: &rng)
        if pastDemos < 3 { return turn }
        return Int.random(in: 0..<4, using: &rng) == 0 ? turn : nil
    }

    // MARK: - 応答の解釈

    public static let maxFixes = 2
    public static let maxAsks = 3

    /// トラさんの一言が「言い方を示す」と言っているか（こう言ってみな／You'd say／say it like…）
    /// 被ったときに譲る言い方（英語）。会話ごとに違う組を渡す（いつも go ahead / you go first になる、と本人・2026-11-13）
    public static let yieldPool: [String] = [
        "Oh, sorry—go ahead.", "No, you go first.", "Sorry, after you.", "Oh, my bad—you were saying?",
        "Sorry, I cut you off. Go on.", "Please, go ahead.", "Oops—you first.",
        "Sorry, didn't mean to interrupt. What were you saying?", "Go for it.", "Sorry—finish your thought.",
        "No, no, you go.", "Sorry, you were about to say something?",
    ]
    /// 譲られたときの返し（英語）
    public static let resumePool: [String] = [
        "Thanks. I was just gonna say...", "Oh, no worries. I was just saying...", "Thanks—so, as I was saying...",
        "Ha, thanks. Anyway...", "Thanks. Where was I? Oh, right—", "Thanks, I'll be quick.",
        "Oh, thanks. So what I wanted to say was...", "Okay, real quick—",
    ]

    /// 今回教える譲り方 2 つと返し 1 つ。前に教えた言い方（taughtBefore）を避け、候補を使い切ったら全体から選び直す。英語以外は空
    public static func overlapPhrases(language: TargetLanguage, taughtBefore: [String], seed: Int) -> (yields: [String], resume: String) {
        guard language == .enUS || language == .enGB else { return ([], "") }
        let key = { (s: String) in s.lowercased().filter { $0.isLetter } }
        let used = Set(taughtBefore.map(key))
        func pick(_ pool: [String], _ n: Int, _ salt: Int) -> [String] {
            var fresh = pool.filter { !used.contains(key($0)) }
            if fresh.count < n { fresh = pool }
            var rng = SplitMix(seed: UInt64(truncatingIfNeeded: seed &* 31 &+ salt))
            return Array(fresh.shuffled(using: &rng).prefix(n))
        }
        return (pick(yieldPool, 2, 1), pick(resumePool, 1, 2)[0])
    }

    /// 前の会話でトラさんが教えた譲り方（tag "overlap" のトラさんの行の言い方）。新しい順
    public static func taughtOverlapWays(_ sessions: [Session], limit: Int = 30) -> [String] {
        var out: [String] = []
        for s in sessions.sorted(by: { $0.id > $1.id }) {
            for l in s.talk ?? [] where l.who == "tora" && l.tag == "overlap" { out += l.asks.flatMap(\.ways) }
            if out.count >= limit { break }
        }
        return Array(out.prefix(limit))
    }

    public static func promisesPhrase(_ help: String) -> Bool {
        let h = help.lowercased()
        let cues = ["こう言", "って言うんだ", "って言えば", "言ってみな", "こう直", "こうだ", "you'd say", "you can say", "you could say", "say it like", "try saying", "we say", "we'd say", "goes like", "like this"]
        return cues.contains { h.contains($0) }
    }

    public static func parse(_ raw: String?) -> TalkTurn? {
        guard let json = Logic.extractJsonObject(raw), let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var t = TalkTurn()
        t.heard = Logic.asText(obj["heard"])
        t.corrected = Logic.asText(obj["corrected"])
        t.reply = Logic.asText(obj["reply"])
        t.replySub = Logic.asText(obj["reply_sub"])
        t.help = Logic.asText(obj["help"])
        t.helpSub = Logic.asText(obj["help_sub"])
        t.good = Logic.asText(obj["good"])
        t.saidOk = Logic.truthy(obj["said_ok"])
        t.stuck = Logic.truthy(obj["stuck"])
        t.banter = ((obj["banter"] as? [Any]) ?? []).compactMap { b -> TalkLine? in
            guard let d = b as? [String: Any] else { return nil }
            let who = Logic.asText(d["who"]).lowercased().contains("tora") ? "tora" : "native"
            let text = Logic.asText(d["text"])
            guard !text.isEmpty else { return nil }
            return TalkLine(who: who, text: text, sub: who == "native" ? Logic.asText(d["sub"]) : "", tag: Logic.truthy(d["cut"]) ? "collide" : "banter")
        }
        t.banter = Array(t.banter.prefix(6))
        t.asks = ((obj["asks"] as? [Any]) ?? []).compactMap { a -> Ask? in
            guard let d = a as? [String: Any] else { return nil }
            let ways = Logic.asStringArray(d["ways"])
            guard !ways.isEmpty else { return nil }
            return Ask(said: Logic.asText(d["said"]), ways: ways, ipa: (d["ipa"] as? [Any])?.map { Logic.asText($0) } ?? [], note: Logic.asText(d["note"]))
        }
        t.asks = Array(t.asks.prefix(maxAsks))
        // トラさんが「こう言ってみな」と言ったのに言い方が無い（本人指摘・2026-10-29）: 自然な形（corrected）があればそれを言い方として出す
        if t.asks.isEmpty, !t.corrected.isEmpty, Self.promisesPhrase(t.help),
           PhraseLogic.phraseKey(t.corrected) != PhraseLogic.phraseKey(t.heard) {
            t.asks = [Ask(said: t.heard, ways: [t.corrected], ipa: [], note: "")]
        }
        t.fixes = ((obj["fixes"] as? [Any]) ?? []).compactMap { f -> Issue? in
            guard let d = f as? [String: Any] else { return nil }
            let original = Logic.asText(d["original"]), suggestion = Logic.asText(d["suggestion"])
            guard !suggestion.isEmpty, PhraseLogic.phraseKey(original) != PhraseLogic.phraseKey(suggestion) else { return nil }
            let type = Logic.asText(d["type"])
            return Issue(type: Logic.types.contains(type) ? type : "phrasing", original: original.isEmpty ? nil : original,
                         suggestion: suggestion, reason: Logic.asText(d["reason"]))
        }
        t.fixes = Array(t.fixes.prefix(maxFixes))
        // 空の応答（何も入っていない）は読めなかったのと同じ
        if t.heard.isEmpty && t.reply.isEmpty && t.help.isEmpty && t.asks.isEmpty && t.good.isEmpty { return nil }
        return t
    }

    // MARK: - 記録にするとき

    /// 会話を 1 回の記録（Session）にする。transcript は学習者の発言だけ（添削文との突き合わせに使う欄なので）、
    /// 会話そのものは talk に残す。直しと「英語ならこう」は会話全体から集める（同じものは 1 回）
    public static func makeSession(id: String, lines: [TalkLine], good: String, engine: String) -> Session {
        let mine = lines.filter { $0.who == "me" && !$0.text.isEmpty && !$0.tag.hasPrefix("repeat") && $0.tag != "consult" }
        var s = Session(id: id, transcript: mine.map(\.text).joined(separator: "\n"),
                        correctedText: mine.map { $0.sub.isEmpty ? $0.text : $0.sub }.joined(separator: "\n"),
                        issues: [], good: good.isEmpty ? nil : good, engine: engine)
        var seen = Set<String>()
        var issues: [Issue] = []
        for l in mine { for f in l.fixes {
            let k = PhraseLogic.phraseKey(f.original ?? "") + "→" + PhraseLogic.phraseKey(f.suggestion)
            if seen.insert(k).inserted { issues.append(f) }
        } }
        s.issues = issues
        let asks = learnerAsks(lines)
        if !asks.isEmpty { s.asks = asks }
        s.talk = lines
        return s
    }

    /// 会話の中で学習者が言えなくてトラさんに出してもらった言い方（同じ said は 1 回）。
    /// 被ったときの譲り方・返し（"Oh, sorry—go ahead." など）は学習者が言えなかったことではないので入れない。
    /// 印の付いていない昔の記録でも、被りの発言（me の "cut_in"）や譲り合いの見本（"collide"・"banter"）のあとのトラさんの asks は同じ扱い。
    /// 2026-11-09: これが候補→表現集→今日の表現と渡って、独り言の asks に書き戻されていた
    public static func learnerAsks(_ lines: [TalkLine]) -> [Ask] {
        var seen = Set<String>()
        var out: [Ask] = []
        var overlapTurn = false
        for l in lines {
            if l.who == "me" && !l.tag.hasPrefix("repeat") && l.tag != "consult" { overlapTurn = l.tag == "cut_in" }
            if l.tag == "collide" || l.tag == "banter" { overlapTurn = true }
            guard l.who == "tora", l.tag != "overlap", !overlapTurn else { continue }
            for a in l.asks where !a.said.isEmpty {
                if seen.insert(PhraseLogic.phraseKey(a.said)).inserted { out.append(a) }
            }
        }
        return out
    }

    /// 進み具合。英語（話す言語）だけで言えた発言の数、母語を混ぜた・トラさんに頼った数、もらった言い方をその場で言い直せた数
    public struct Tally: Equatable, Sendable {
        public var alone = 0, helped = 0, repeated = 0
        public init(alone: Int = 0, helped: Int = 0, repeated: Int = 0) { self.alone = alone; self.helped = helped; self.repeated = repeated }
    }

    public static func tally(_ lines: [TalkLine], nativeLanguageIsJapanese: Bool) -> Tally {
        var t = Tally()
        var pendingHelp = false
        for l in lines {
            // 「なんて言えばいい？」でもらった言い方のあとの発言は、助けてもらった分に数える
            if l.who == "tora" { if l.sub == "hint" && !l.asks.isEmpty { pendingHelp = true }; continue }
            guard l.who == "me", !l.text.isEmpty else { continue }
            // 言い直しのターンは「言えた／言えなかった」の数だけ（会話の発言とは分ける）
            if l.tag == "repeat_ok" { t.repeated += 1; continue }
            if l.tag == "repeat_ng" || l.tag == "consult" { continue }
            let mixed = nativeLanguageIsJapanese ? hasJapanese(l.text) : false
            if mixed || pendingHelp || l.tag == "stuck" { t.helped += 1 } else { t.alone += 1 }
            pendingHelp = false
        }
        return t
    }
}

/// 決まった種から同じ並びを出す乱数（試験で結果を固定するため）
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
