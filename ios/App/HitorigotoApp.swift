import SwiftUI

@main
struct HitorigotoApp: App {
    @StateObject private var model: AppModel
    @State private var tab = 0
    @Environment(\.scenePhase) private var scenePhase

    init() {
        DevHooks.apply()
        _model = StateObject(wrappedValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            RootTabs(tab: $tab)
                #if DEBUG
                // スクショ用: -HGShotTab <0-3> で開くタブ、-HGShot result で結果画面、-HGShotSearch <語> で履歴の検索（HistoryView）
                .onAppear {
                    let d = UserDefaults.standard
                    if d.object(forKey: "HGShotTab") != nil { tab = d.integer(forKey: "HGShotTab") }
                    if d.string(forKey: "HGShot") == "result" { model.showLatestSessionAsResult() }
                    // -HGRetake 1 で、いちばん新しい記録を「同じテーマでもう一度話す」にした状態から開く
                    if d.bool(forKey: "HGRetake"), let s = model.snapshot.sessions.first(where: { $0.folded != true }) { model.beginRetake(s) }
                    // 字幕の検証用: -HGAutoStart 1 で起動と同時に録音を始める（Mac で合成音声を流して試すため）
                    if d.bool(forKey: "HGAutoStart") { Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await model.startRecording() } }
                }
                #endif
            .environmentObject(model)
            .tint(Theme.tint)
            // 起動したとき、直しの点検が通っていない会話があればやり直す
            .task { model.retryTalkAudits(); model.fixQuizCues() }
            // 前に出るたびに、もう一方の端末の変更を取りに行く
            .onChange(of: scenePhase) { _, phase in if phase == .active { model.syncNow(); model.refreshInbox(); model.retryTalkAudits(); model.fixQuizCues() } }
            #if os(macOS)
            .frame(minWidth: 400, minHeight: 600)
            #endif
        }
        #if os(macOS)
        // 拡張機能のサイドパネルと同じ縦長。横に広げても読みやすくならない
        .defaultSize(width: 440, height: 800)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        #endif
    }
}

/// タブの並び。iPhone は下のタブバー（絵つき）。
/// **Mac は標準の TabView だと文字だけの切り替えになるので、絵つきのタブを自前でタイトルバーに置く。**
/// 設定は「よくある歯車」だけにして右端に離す（2026-10-04 本人要望）
struct RootTabs: View {
    @Binding var tab: Int
    @EnvironmentObject private var model: AppModel

    var body: some View {
        #if os(macOS)
        // タイトルバーは隠して、信号機ボタンの右に自前のタブを並べる。
        // toolbar に置くと、窓が細いときに「>>」へ畳まれて見えなくなる（実測）
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                tabButton(0, String(localized: "話す"), "mic.fill")
                tabButton(1, String(localized: "表現"), "books.vertical.fill")
                tabButton(2, String(localized: "履歴"), "clock.fill")
                Spacer(minLength: 0)
                Button { tab = 3 } label: {
                    Image(systemName: "gearshape.fill").font(.title3)
                        .foregroundStyle(tab == 3 ? Theme.accent : Theme.muted)
                        .frame(width: 32, height: 28)
                        .background(tab == 3 ? Theme.accentBg : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("設定")
            }
            .padding(.leading, 78).padding(.trailing, 10)
            .frame(height: 40)
            Divider().overlay(Theme.line)
            Group {
                switch tab {
                case 1: PhrasesView()
                case 2: HistoryView(goSpeak: { tab = 0 })
                case 3: SettingsView()
                default: SpeakView(goPhrases: { tab = 1 })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
        .ignoresSafeArea(.container, edges: .top)
        #else
        TabView(selection: $tab) {
            SpeakView(goPhrases: { tab = 1 })
                .tabItem { Label("話す", systemImage: "mic.fill") }.tag(0)
            PhrasesView()
                .tabItem { Label("表現", systemImage: "books.vertical.fill") }.tag(1)
                // 共有シートで受け取ったスクショがあれば数を出す（開くと表現タブの上に「表現にする」が出る）
                .badge(model.inboxCount)
            HistoryView(goSpeak: { tab = 0 })
                .tabItem { Label("履歴", systemImage: "clock.fill") }.tag(2)
            SettingsView()
                .tabItem { Label("設定", systemImage: "gearshape.fill") }.tag(3)
        }
        #endif
    }

    #if os(macOS)
    private func tabButton(_ i: Int, _ title: String, _ icon: String) -> some View {
        Button { tab = i } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(tab == i ? Theme.accent : Theme.muted)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(tab == i ? Theme.accentBg : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
    #endif
}

/// 検証用のフック。**Release では何もしない。**
///   -HGKeyFile <path>   そのファイルの中身を Gemini キーとして Keychain に入れる（キーをチャットや引数に出さないため）
///   -HGSeed <path>      記録がまだ無ければ、その JSON（書き出しファイルと同じ形）を最初の記録にする
///   -HGNoSync 1         iCloud 同期を使わない。**-HGSeed を付けたときも使わない**（試しの記録を本人の iCloud に混ぜないため）
enum DevHooks {
    static var noSync: Bool {
        #if DEBUG
        let d = UserDefaults.standard
        return d.bool(forKey: "HGNoSync") || d.string(forKey: "HGSeed") != nil
        #else
        return false
        #endif
    }

    /// -HGFakeScan 1 スクショの読み取りを Gemini に送らず見本の候補を返す（画面の確かめ用）
    static var fakeScan: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "HGFakeScan")
        #else
        return false
        #endif
    }
    /// -HGFakeTalk 1 「三人で話す」を Gemini に送らず見本の返事で動かす（画面の確かめ用）
    static var fakeTalk: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "HGFakeTalk")
        #else
        return false
        #endif
    }
    /// -HGOpenTalk 1 話す画面を開いたら「三人で話す」のシートを開いておく（撮影用）
    static var openTalk: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "HGOpenTalk")
        #else
        return false
        #endif
    }
    /// -HGOpenExam 1 話す画面を開いたら「英検 1 級 2 次の練習」のシートを開いておく（撮影用）
    static var openExam: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "HGOpenExam")
        #else
        return false
        #endif
    }
    /// -HGOpenScan 1 表現タブを開いたらスクショの画面を開いておく（撮影用）
    static var openScan: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "HGOpenScan")
        #else
        return false
        #endif
    }

    /// -HGOpenFlash 1 表現タブを開いたら「覚えてますか？」を開き、答えも開いておく（画面の確かめ用）
    static var openFlash: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "HGOpenFlash")
        #else
        return false
        #endif
    }

    /// -HGQuizRun 1 話す画面の入口カードから「覚えてますか？」を開き、全問を自動で「言えた」にする
    /// （最後の 1 問のあとに「おしまい」の画面が残るかの確かめ用）
    static var quizRun: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "HGQuizRun")
        #else
        return false
        #endif
    }

    static func apply() {
        #if DEBUG
        let d = UserDefaults.standard
        if let path = d.string(forKey: "HGKeyFile"),
           let key = try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            KeychainStore.apiKey = key
        }
        if let path = d.string(forKey: "HGSeed"), let url = try? SnapshotStore.defaultURL(),
           !FileManager.default.fileExists(atPath: url.path),
           let data = FileManager.default.contents(atPath: path) {
            // copyItem（clonefile）は Mac 側のフォルダに対して止まることがあるので、読んで書く
            try? data.write(to: url)
        }
        #endif
    }
}
