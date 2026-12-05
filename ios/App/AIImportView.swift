import SwiftUI

/// 自分の AI（ChatGPT・Claude など）との会話で直された表現を、表現集に入れる。
/// 頼み文をコピー → AI に貼る → 返事をコピー → ここに貼り付ける、の 3 手順（こちらの AI は使わない）
struct AIImportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var pasted = UserDefaults.standard.string(forKey: "HGImportDemo") ?? ""
    @State private var off: Set<String> = []
    @State private var copied = false
    @State private var status = ""

    /// AI に渡す頼み文
    static func request(language: TargetLanguage) -> String {
        String(localized: "この会話で、私の\(language.name)を直してくれた表現と、覚えておくとよい言い回しを、多くて \(AIImport.maxItems) 個選んでください。\n1 行に 1 つ、下の形だけで書いてください。前置き・番号・記号・説明は付けないでください。\n\n正しい言い方 ｜ 日本語の意味 ｜ 私が言ってしまった形（無ければ空）\n\n例：\nfor a split second ｜ ほんの一瞬 ｜ for a short second")
    }

    private var items: [AIImport.Item] { AIImport.parse(pasted) }
    private func isNew(_ i: AIImport.Item) -> Bool { !model.hasPhrase(i.phrase) }
    private var chosen: [AIImport.Item] { items.filter { isNew($0) && !off.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("ChatGPT や Claude などで\(model.targetLanguage.name)を練習したあと、そこで直された表現をここに入れられます。")
                        .font(.callout).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    step(1, String(localized: "頼み文をコピーして、AI との会話に貼る")) {
                        Button {
                            Platform.copy(Self.request(language: model.targetLanguage)); copied = true
                        } label: {
                            Label(copied ? String(localized: "コピーしました") : String(localized: "頼み文をコピー"),
                                  systemImage: copied ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                    }

                    step(2, String(localized: "AI の返事をコピーして、ここに貼り付ける")) {
                        PasteButton(payloadType: String.self) { strings in
                            if let s = strings.first { pasted = s; off = []; status = "" }
                        }
                        .tint(Theme.accent)
                        TextEditor(text: $pasted)
                            .font(.footnote)
                            .frame(minHeight: 90, maxHeight: 160)
                            .padding(6)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                    }

                    if !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        step(3, String(localized: "入れる表現を選ぶ")) {
                            if items.isEmpty {
                                Text("表現が見つかりませんでした。「正しい言い方 ｜ 意味」の形の行が要ります。頼み文をもう一度 AI に貼ってみてください。")
                                    .font(.callout).foregroundStyle(Theme.warn)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(items) { item in
                                        row(item)
                                        if item.id != items.last?.id { Divider() }
                                    }
                                }
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                                Button {
                                    let n = model.addImported(chosen)
                                    status = String(localized: "\(n) 件入れました"); pasted = ""; off = []
                                } label: {
                                    Text(String(localized: "\(chosen.count) 件を表現集に入れる")).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent).tint(Theme.accent)
                                .disabled(chosen.isEmpty)
                            }
                        }
                    }
                    if !status.isEmpty { Text(status).font(.callout.weight(.bold)).foregroundStyle(Theme.good) }
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("AI の会話から入れる").compactNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 600)
        #endif
    }

    private func step<Content: View>(_ n: Int, _ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(n)").font(.footnote.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22).background(Theme.accent, in: Circle())
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            content()
        }
    }

    private func row(_ item: AIImport.Item) -> some View {
        let new = isNew(item)
        let on = new && !off.contains(item.id)
        return Button {
            guard new else { return }
            if on { off.insert(item.id) } else { off.remove(item.id) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(on ? Theme.accent : Theme.faint).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.phrase).font(.callout.weight(.bold)).foregroundStyle(Theme.text)
                    Text(item.meaning).font(.footnote).foregroundStyle(Theme.muted)
                    if !item.said.isEmpty {
                        Text(String(localized: "言ってしまった形：\(item.said)")).font(.footnote).foregroundStyle(Theme.warn)
                    }
                    if !new { Text("もう入っています").font(.caption.weight(.bold)).foregroundStyle(Theme.faint) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(10)
            .contentShape(Rectangle())
            .opacity(new ? 1 : 0.55)
        }
        .buttonStyle(.plain)
    }
}
