import SwiftUI

/// 表現タブ。覚えたい表現・単語の一覧と、追加・「覚えてますか？」クイズ
struct PhrasesView: View {
    @EnvironmentObject var model: AppModel
    @State private var filter = "all"
    @State private var adding = false
    @State private var flashing = false
    @State private var confirmDelete: PhraseCard?
    @State private var opened: PhraseCard?
    @State private var scanning = false
    @State private var importing = UserDefaults.standard.string(forKey: "HGImportDemo") != nil

    private let filters: [(String, String)] = [("all", String(localized: "すべて")), ("today", String(localized: "今日")), ("active", String(localized: "稽古中")), ("fresh", String(localized: "未挑戦")), ("graduated", String(localized: "卒業")), ("word", String(localized: "単語"))]

    var body: some View {
        let today = model.today
        let todayIds = Set(model.todayCards().map { $0.id })
        let st = PhraseLogic.stats(model.snapshot.phrases)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    stat(String(localized: "稽古中"), st.active); stat(String(localized: "まだ試していない"), st.fresh); stat(String(localized: "卒業"), st.graduated)
                }
                // 共有シートで受け取ったスクショ。開くたびに目に入る場所に出す
                if model.inboxCount > 0 {
                    Button { scanning = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "tray.and.arrow.down.fill")
                            Text(String(localized: "共有で受け取ったスクショが \(model.inboxCount) 枚あります")).font(.callout.weight(.bold))
                            Spacer(minLength: 0)
                            Text("表現にする").font(.callout.weight(.bold))
                            Image(systemName: "chevron.right").font(.caption.weight(.bold))
                        }
                        .padding(10)
                        .foregroundStyle(Theme.accent)
                        .background(Theme.accentBg, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent.opacity(0.5)))
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 8) {
                    Button("＋ 追加") { adding = true }.buttonStyle(.borderedProminent).tint(Theme.accent)
                    Button("📷 スクショから") { scanning = true }.buttonStyle(.bordered).tint(Theme.accent)
                }
                Button("💬 AI の会話から入れる") { importing = true }.buttonStyle(.bordered).tint(Theme.accent)
                Button(String(localized: "🃏 覚えてますか？（今日 \(Quiz.dueToday(model.snapshot.phrases, today: model.today).count) 問）")) { flashing = true }.buttonStyle(.bordered).tint(Theme.accent)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(filters, id: \.0) { key, label in
                            Button(label) { filter = key }
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(filter == key ? Theme.accentBg : Color.clear, in: Capsule())
                                .overlay(Capsule().stroke(filter == key ? Theme.accent : Theme.line))
                                .foregroundStyle(filter == key ? Theme.accent : Theme.muted)
                                .buttonStyle(.plain)
                        }
                    }
                }
                let shown = shownCards(todayIds: todayIds)
                if model.snapshot.phrases.isEmpty {
                    Note(text: String(localized: "まだ表現がありません。「＋ 追加」で入れるか、添削の「直すべし」から 1 タップで入れてください。"))
                } else if shown.isEmpty {
                    Note(text: String(localized: "この絞り込みに当てはまる表現はありません"))
                }
                LazyVStack(spacing: 6) {
                    ForEach(shown) { p in
                        PhraseRow(card: p, today: today, isToday: todayIds.contains(p.id),
                                  onOpen: { opened = p },
                                  onToggle: { model.toggleGraduate(p.id) }, onDelete: { confirmDelete = p })
                    }
                }
                Note(text: String(localized: "独り言の中で形のまま使えたら ◎。◎ 1 回目のあとは 1 週間後、2 回目のあとは 3 週間後に戻り、3 回で卒業です。△ と ✗ は翌日、見送りは 2 日あけて戻ります。"))
            }
            .padding(12)
            .textSelection(.enabled)
        }
        .background(Theme.bg)
        .sheet(isPresented: $adding) { AddPhraseSheet().environmentObject(model) }
        .sheet(isPresented: $scanning) { ScanSheet().environmentObject(model) }
        .sheet(isPresented: $importing) { AIImportSheet().environmentObject(model) }
        .onAppear { model.refreshInbox(); if DevHooks.openScan { scanning = true }; if DevHooks.openFlash { flashing = true } }
        .sheet(isPresented: $flashing) { FlashSheet().environmentObject(model) }
        .sheet(item: $opened) { p in PhraseDetailSheet(card: p).environmentObject(model) }
        .confirmationDialog("「\(confirmDelete?.phrase ?? "")」を削除しますか？", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
            Button("削除", role: .destructive) { if let c = confirmDelete { model.deletePhrase(c.id) }; confirmDelete = nil }
            Button("やめる", role: .cancel) { confirmDelete = nil }
        }
    }

    private func stat(_ label: String, _ n: Int) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption.weight(.bold)).foregroundStyle(Theme.muted)
            Text(String(n)).font(.caption.weight(.bold)).foregroundStyle(Theme.text)
        }
    }

    private func shownCards(todayIds: Set<String>) -> [PhraseCard] {
        model.snapshot.phrases.filter { p in
            switch filter {
            case "today": return todayIds.contains(p.id)
            case "active": return p.status == "active" && !PhraseLogic.isNew(p)
            case "fresh": return p.status == "active" && PhraseLogic.isNew(p)
            case "graduated": return p.status == "graduated"
            case "word": return p.kind == "word"
            default: return true
            }
        }.sorted { a, b in
            let ga = a.status == "graduated", gb = b.status == "graduated"
            if ga != gb { return !ga }
            if ga { return a.added > b.added }
            let da = a.due ?? "", db = b.due ?? ""
            if da != db { return da < db }
            return a.added > b.added
        }
    }
}

struct PhraseRow: View {
    let card: PhraseCard
    let today: String
    let isToday: Bool
    var onOpen: () -> Void
    var onToggle: () -> Void
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(card.phrase).font(.callout.weight(.bold)).foregroundStyle(Theme.text)
                if card.kind == "word" { Tag(text: String(localized: "単語"), fg: Theme.info, bg: Theme.info.opacity(0.15)) }
                if card.image != nil { Image(systemName: "photo").font(.caption).foregroundStyle(Theme.faint) }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Theme.faint)
            }
            // 一覧では 2 行まで。全文はタップして開く（2026-10-21 本人指摘: 中身を見る場所が無い）
            if !card.meaning.isEmpty || !card.note.isEmpty {
                Text(card.meaning.isEmpty ? "✗ \(card.note)" : card.meaning).font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
            }
            HStack {
                let marks = PhraseLogic.marks(card)
                Text(marks.isEmpty ? String(localized: "まだ試していない") : marks).font(.caption.weight(.bold)).foregroundStyle(Theme.muted).kerning(marks.isEmpty ? 0 : 2)
                Spacer()
                let d = dueLabel
                Text(d.text).font(.caption.weight(.bold)).foregroundStyle(d.color)
            }
            HStack(spacing: 6) {
                Spacer()
                Button(card.status == "graduated" ? String(localized: "稽古に戻す") : String(localized: "卒業にする"), action: onToggle)
                    .buttonStyle(.bordered).controlSize(.small).tint(Theme.muted)
                Button("削除", action: onDelete).buttonStyle(.bordered).controlSize(.small).tint(Theme.muted)
            }
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(isToday ? Theme.accent.opacity(0.6) : Theme.line))
        .opacity(card.status == "graduated" ? 0.65 : 1)
        // 一覧の文字は選べなくする（Mac では文字の上のクリックが選択に取られて開かない）。コピーは開いた画面で
        .textSelection(.disabled)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture(perform: onOpen)
    }

    private var dueLabel: (text: String, color: Color) {
        if card.status == "graduated" { return (String(localized: "卒業"), Theme.good) }
        guard let due = card.due else { return ("", Theme.faint) }
        let n = PhraseLogic.daysBetween(today, due)
        if n < 0 { return (String(localized: "\(-n) 日遅れ"), Theme.warn) }
        if n == 0 { return (String(localized: "今日"), Theme.accent) }
        if n == 1 { return (String(localized: "明日"), Theme.faint) }
        return (String(localized: "\(n) 日後"), Theme.faint)
    }
}

/// 表現を開いた画面。意味・メモを全文で見て、その場で直せる
struct PhraseDetailSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let card: PhraseCard
    @State private var meaning: String
    @State private var note: String
    @State private var example: String
    @State private var zoom = false

    init(card: PhraseCard) {
        self.card = card
        _meaning = State(initialValue: card.meaning)
        _note = State(initialValue: card.note)
        _example = State(initialValue: card.example ?? "")
    }

    private var changed: Bool {
        meaning.trimmingCharacters(in: .whitespacesAndNewlines) != card.meaning || note.trimmingCharacters(in: .whitespacesAndNewlines) != card.note
            || example.trimmingCharacters(in: .whitespacesAndNewlines) != (card.example ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(card.phrase).font(.title3.weight(.bold)).foregroundStyle(Theme.text).textSelection(.enabled)
                    LabeledContent("種類", value: card.kind == "word" ? String(localized: "単語") : String(localized: "表現"))
                    LabeledContent("入れた日", value: card.added)
                    LabeledContent("次の出番", value: card.status == "graduated" ? String(localized: "卒業") : (card.due ?? "—"))
                }
                Section("意味・説明") {
                    TextField("意味", text: $meaning, prompt: Text("例: ほんの一瞬"), axis: .vertical)
                        .lineLimit(3...20)
                        .labelsHidden()
                }
                // 例文はスクショから入れたときに付く。手で足してもよい
                Section("例文") {
                    TextField("例文", text: $example, prompt: Text("無ければ空のままで"), axis: .vertical)
                        .lineLimit(1...12)
                        .labelsHidden()
                }
                if let name = card.image {
                    Section("元のスクショ") {
                        if let img = PhraseImages.image(name) {
                            img.resizable().scaledToFit()
                                .frame(maxHeight: 260)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                                .onTapGesture { zoom = true }
                            Text("押すと大きく見られます").font(.caption).foregroundStyle(Theme.faint)
                        } else {
                            Text("スクショがまだこの端末に届いていません（iCloud から届くと出ます）").font(.callout).foregroundStyle(Theme.muted)
                        }
                    }
                }
                Section("前に言ってしまった形") {
                    TextField("前に言ってしまった形", text: $note, prompt: Text("無ければ空のままで"), axis: .vertical)
                        .lineLimit(1...6)
                        .labelsHidden()
                }
                Section("これまでの記録") {
                    if card.history.isEmpty {
                        Text("まだ試していない").foregroundStyle(Theme.muted)
                    } else {
                        ForEach(Array(card.history.enumerated()), id: \.offset) { _, h in
                            LabeledContent(h.d, value: PhraseLogic.markOf[h.r] ?? h.r)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("表現の中身").compactNavigationTitle()
            .toolbar {
                if changed {
                    ToolbarItem(placement: .cancellationAction) { Button("やめる") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存して閉じる") { model.updatePhrase(card.id, meaning: meaning, note: note, example: example); dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(changed)
        .sheet(isPresented: $zoom) { if let name = card.image { ZoomedShot(name: name) } }
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 420, minHeight: 520)
        #endif
    }
}

/// 追加（1 件ずつ／まとめて）
struct AddPhraseSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var phrase = ""
    @State private var meaning = ""
    @State private var kind = "phrase"
    @State private var bulk = ""
    @State private var status = ""
    @State private var confirmDiscard = false

    /// 入れていない入力があるか（「閉じる」で消えた、の再発防止。2026-10-15 本人指摘）
    private var hasInput: Bool {
        !phrase.trimmingCharacters(in: .whitespaces).isEmpty || !bulk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 入力中の分を入れてから閉じる
    private func saveAndClose() {
        if !phrase.trimmingCharacters(in: .whitespaces).isEmpty { model.addPhrase(phrase, meaning: meaning, kind: kind) }
        if !bulk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { _ = model.addBulk(bulk, kind: kind) }
        dismiss()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("1 件ずつ") {
                    TextField("表現", text: $phrase, prompt: Text("例: for a split second"))
                        .autocorrectionDisabled()
                        .frame(maxWidth: .infinity)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    // 長い意味も全部見えるよう、内容に合わせて縦に伸ばす（1 行だと入ったか確かめられない。2026-10-21 本人指摘）
                    TextField("意味", text: $meaning, prompt: Text("例: ほんの一瞬"), axis: .vertical)
                        .lineLimit(3...12)
                        .frame(maxWidth: .infinity)
                    Picker("種類", selection: $kind) { Text("表現").tag("phrase"); Text("単語").tag("word") }
                    Button("入れる") {
                        if model.addPhrase(phrase, meaning: meaning, kind: kind) { status = String(localized: "入れました"); phrase = ""; meaning = "" }
                        else { status = phrase.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "表現を入力してください") : String(localized: "その表現はもう入っています") }
                    }
                    .disabled(phrase.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section("まとめて入れる") {
                    TextEditor(text: $bulk).frame(minHeight: 110).font(.callout)
                    Text("1 行に 1 つ。「表現 ｜ 意味」の形。区切りは ｜ か — かタブ。区切りが無い行は表現だけ入ります。同じ表現は増えません。")
                        .font(.caption).foregroundStyle(Theme.muted)
                    Button("まとめて入れる") {
                        let n = model.addBulk(bulk, kind: kind)
                        status = String(localized: "\(n) 件入れました"); bulk = ""
                    }
                    .disabled(bulk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !status.isEmpty { Text(status).font(.callout).foregroundStyle(Theme.accent) }
            }
            .navigationTitle("表現を追加").compactNavigationTitle()
            .toolbar {
                if hasInput {
                    ToolbarItem(placement: .cancellationAction) { Button("やめる") { confirmDiscard = true } }
                    ToolbarItem(placement: .confirmationAction) { Button("保存して閉じる", action: saveAndClose) }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
                }
            }
            .confirmationDialog("入力した表現を入れずに閉じますか？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("入れずに閉じる", role: .destructive) { dismiss() }
                Button("戻る", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(hasInput)
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 420, minHeight: 520)
        #endif
    }
}

/// 「覚えてますか？」クイズ（意味か、前に言ってしまった形を見て、英語で言えるか自分で確かめる）。
/// 言えたら 1 → 3 → 7 → 14 → 30 → 60 日と間をあけ、言えなかったら翌日にまた出す（Quiz.due）
struct FlashSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [PhraseCard] = []
    @State private var i = 0
    @State private var open = false
    @State private var ok = 0
    @State private var ng = 0
    @State private var started = false
    @State private var explainFor: Quiz.Source?

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                if cards.isEmpty {
                    face {
                        if Quiz.pool(model.snapshot.phrases).isEmpty {
                            Text("クイズにできる表現（意味か、前に言ってしまった形つき）がありません").font(.callout).foregroundStyle(Theme.muted)
                                .multilineTextAlignment(.center)
                        } else {
                            Text("今日の分はおしまいです").font(.headline).foregroundStyle(Theme.text)
                            if let next = Quiz.nextDue(model.snapshot.phrases, today: model.today) {
                                Text(String(localized: "次は \(CandidatesCard.dayLabel(next)) に出ます")).font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                    if !Quiz.pool(model.snapshot.phrases).isEmpty {
                        Button("全部をもう一度") { start(all: true) }.buttonStyle(.bordered).tint(Theme.accent)
                    }
                } else if i >= cards.count {
                    face {
                        Text("おしまい。言えた \(ok)・言えなかった \(ng)").font(.headline).foregroundStyle(Theme.text)
                        Text("言えなかったものは明日、言えたものは間をあけてまた出ます").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Button { dismiss() } label: { Text("閉じる").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accent)
                } else {
                    let c = cards[i]
                    Text("\(i + 1) / \(cards.count)").font(.caption.weight(.bold)).foregroundStyle(Theme.faint)
                    face {
                        // 問題文（答えの訳）が付いていれば、どの表現も「先に母語 → 答えは対になった文」にそろう（2026-12-02 本人の指摘）
                        let hasCue = !(c.cue ?? "").isEmpty
                        Text(c.meaning.isEmpty && !hasCue ? String(localized: "前はこう言っていました。自然な\(model.targetLanguage.name)では？")
                                               : String(localized: "\(model.targetLanguage.name)で何と言いますか？"))
                            .font(.caption.weight(.bold)).foregroundStyle(Theme.faint)
                        // 問題文は短く見せる。意味の欄に長いメモを入れた表現は、答えを開くまで 3 行で切る（2026-11-30 本人の指摘「文章が長すぎる」）
                        let cue = Quiz.cue(c) ?? ""
                        Text(cue).font(cue.count > 36 ? .headline : .title3.weight(.bold)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
                            .lineLimit(open ? nil : 3).fixedSize(horizontal: false, vertical: open)
                        // 前に言ってしまった形は、問題文の下に小さく添える（何を直す問題かの手がかり）
                        if hasCue, !c.note.isEmpty {
                            Text("✗ \(c.note)").font(.caption).foregroundStyle(Theme.muted).multilineTextAlignment(.center).lineLimit(2)
                        }
                        if !open, let head = Quiz.opening(c, among: model.snapshot.phrases) {
                            Text(String(localized: "出だし: \(head)")).font(.callout.weight(.semibold)).foregroundStyle(Theme.accent)
                        }
                        if open {
                            HStack(spacing: 4) {
                                // 答えは必ず全文を見せる。実機で 1 行に切れて「…」になり、読み上げと合っていないように見えた（2026-12-01 本人の指摘）
                                Text(c.phrase).font(.title2.weight(.heavy)).foregroundStyle(Theme.accent).multilineTextAlignment(.center)
                                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                SpeakButton(text: c.phrase)
                            }
                            // 言い換え（同じ場面で使える別の言い方）を、答えと同じ画面に出す（2026-12-02 本人の要望）
                            let alts = Cues.altLines(c)
                            if !alts.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("言い換え").font(.caption2.weight(.bold)).foregroundStyle(Theme.faint)
                                    ForEach(alts, id: \.self) { a in
                                        HStack(spacing: 4) {
                                            Text(a).font(.callout).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                                            Spacer(minLength: 0)
                                            SpeakButton(text: a)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
                            }
                            // スクショから入れた表現は例文を添える（覚えた場面を思い出す手がかり）
                            if let ex = c.example, !ex.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("例文").font(.caption2.weight(.bold)).foregroundStyle(Theme.faint)
                                    Text(ex).font(.caption).foregroundStyle(Theme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
                            }
                            // 答えは「その話の流れでの言い方」。この形だけが正解だと覚えないように、流れと一言を添える（2026-10-17 本人要望）
                            let src = Quiz.source(c, sessions: model.snapshot.sessions)
                            if let ctx = src?.context, !ctx.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("この形になった話の流れ").font(.caption2.weight(.bold)).foregroundStyle(Theme.faint)
                                    Text(ctx).font(.caption).foregroundStyle(Theme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
                            }
                            Text("答えは、この話の流れでの言い方です。場面が変われば、ほかの形も正解になります。")
                                .font(.caption).foregroundStyle(Theme.faint).multilineTextAlignment(.center)
                            if let src {
                                Button("💬 ほかの形も正解？ トラさんに聞く") { explainFor = src }
                                    .buttonStyle(.bordered).controlSize(.small).tint(Theme.info)
                            }
                        } else {
                            Text("声に出して言ってみてから、答えを見てください").font(.caption).foregroundStyle(Theme.faint)
                        }
                    }
                    // 問題のカードを押しても答えが開く（2026-12-02 本人の指摘「正確に押さないと進めない」）
                    .contentShape(Rectangle())
                    .onTapGesture { if !open { open = true } }
                    // ボタンは文字のまわりだけでなく、横いっぱいを押せる大きさにする
                    if open {
                        HStack(spacing: 8) {
                            Button { answer(true) } label: { Text("言えた").frame(maxWidth: .infinity) }
                                .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.good)
                            Button { answer(false) } label: { Text("言えなかった").frame(maxWidth: .infinity) }
                                .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.bad)
                        }
                    } else {
                        Button { open = true } label: { Text("答えを見る").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.accent)
                    }
                }
                Spacer()
            }
            .padding(16)
            .background(Theme.bg)
            .navigationTitle("覚えてますか？").compactNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("やめる") { dismiss() } } }
            .onAppear { if !started { start(all: false); if DevHooks.openFlash { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { open = true } }; if DevHooks.quizRun { autoRun() } } }
            .sheet(item: $explainFor) { src in
                ExplainSheet(sessionId: src.sessionId, topic: src.topic, firstAsk: .alternatives).environmentObject(model)
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 360)
        #endif
    }

    private func start(all: Bool) {
        started = true
        cards = all ? Quiz.pool(model.snapshot.phrases).shuffled() : Quiz.dueToday(model.snapshot.phrases, today: model.today)
        i = 0; ok = 0; ng = 0; open = false
    }

    private func face<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 10) { content() }
            .frame(maxWidth: .infinity, minHeight: 140)
            .padding(20)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
    }

    /// 確かめ用（-HGQuizRun）：1 問ずつ答えを開いて「言えた」を押していく
    private func autoRun() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard i < cards.count else { return }
            open = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard i < cards.count else { return }
                answer(true); autoRun()
            }
        }
    }

    private func answer(_ good: Bool) {
        model.recall(cards[i].id, ok: good)
        if good { ok += 1 } else { ng += 1 }
        i += 1; open = false
    }
}

extension Quiz.Source: Identifiable {
    public var id: String { sessionId + "|" + topic.key }
}
