import AVFoundation
import CryptoKit
import SwiftUI

/// 英語の文を端末の声で読み上げる。**端末の中だけで鳴る**ので、通信もお金もかからない
/// （本人の要望・2026-10-03「例文を読み上げてくれるとより良い」）。
///
/// 速さは既定で少しゆっくりにしてある。真似して口に出すのが目的で、聞き流すためではない。
/// **録音中は鳴らさない**（自分の声に混ざるため。呼ぶ側で止めている）
@MainActor
final class Speaker: NSObject, ObservableObject {
    static let shared = Speaker()

    private let synth = AVSpeechSynthesizer()
    /// AI の声（三人で話す）を鳴らす
    private var player: AVAudioPlayer?
    /// 端末の声で順に読む残り（三人で話すの代わりの声: トラさん → ネイティブ役）
    private var queue: [(String, String?)] = []
    /// 止めるたびに進む番号。声が遅れて届いたとき、もう止めた後（録音を始めた等）なら鳴らさないのに使う
    private(set) var epoch = 0
    /// いま読み上げている文。同じ文をもう一度押したら止める・ボタンの絵を変えるのに使う
    @Published private(set) var speaking: String?

    override init() {
        super.init()
        synth.delegate = self
    }

    /// 押すたびに「読む／止める」。別の文を押したら、前のを止めてそちらを読む
    func toggle(_ text: String, rate: Float = 0.42, language: String? = nil) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if speaking == t { stop(); return }
        guard let natural else { speak(t, rate: rate, language: language); return }
        // AI の自然な声で読む（端末の声は、上等な声を入れていない端末だと機械そのものに聞こえる・2026-11-30 本人の指摘）。
        // 一度作った声は端末に置いて、次からは通信なしですぐ鳴らす。取れなければ端末の声
        let epoch = begin()
        speaking = t
        let lang = language ?? self.language
        Task {
            var wav = SpokenCache.load(t, voice: natural.voice, language: lang)
            if wav == nil {
                loading = t
                wav = await natural.make(t, lang)
                if loading == t { loading = nil }
                if let wav { SpokenCache.save(wav, text: t, voice: natural.voice, language: lang) }
            }
            guard epoch == self.epoch else { return }   // 待っている間に止められた（録音を始めた・別の文を押した）
            if let wav, play(wav, epoch: epoch) { return }
            speak(t, rate: rate, language: language)
        }
    }

    /// 読み上げボタンを AI の声にする口（AppModel が設定に合わせて入れる。nil なら端末の声）。
    /// voice は置いておく声の見分けに使う名前
    var natural: (voice: String, make: (_ text: String, _ language: String) async -> Data?)?
    /// AI の声を取りに行っている文（ボタンをくるくるにする）
    @Published private(set) var loading: String?

    /// 読む（読み上げ中なら止めてから）。会話の返事を自動で読むときはこちら（押し直しで止まらないように）
    /// language を渡すと、その言語の声で読む（トラさんの日本語など）。省略すると設定の「話す言語」
    func speak(_ text: String, rate: Float = 0.42, language: String? = nil) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        stop()
        #if os(iOS)
        // 再生だけなので playback。マナーモードでも鳴らしたいが、録音の設定は壊さない
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let u = AVSpeechUtterance(string: t)
        u.voice = Self.voice(for: language ?? self.language)
        u.rate = rate
        u.postUtteranceDelay = 0.1
        speaking = t
        synth.speak(u)
    }

    /// 届いた端から鳴らす方（三人で話す・直接キーのとき）
    let stream = StreamPlayer()

    /// 会話の音声を残すときの受け口。鳴らした音（24kHz・16bit）と、実際に鳴った区間（秒）を受け取る。
    /// 鳴り終わったとき・止められたときに必ず 1 回だけ呼ぶ（鳴らなかったら空で呼ぶ）
    typealias Spoken = (_ pcm: [Int16], _ ranges: [(from: Double, to: Double)]) -> Void
    /// AVAudioPlayer で鳴らしている声の控え（鳴った区間は、飛ばすたびに区切って積む）
    private var capture: (wav: Data, ranges: [(from: Double, to: Double)], from: Double, sink: Spoken)?

    /// 鳴らしている声を「ここまで鳴った」で締めて渡す。player を止める前に呼ぶ
    private func flushCapture() {
        guard let c = capture else { return }
        capture = nil
        var ranges = c.ranges
        if let p = player {
            // 鳴り終わった直後（delegate が届く前）は isPlaying が false で currentTime が 0 に戻っている
            let end = p.isPlaying ? p.currentTime : p.duration
            if end > c.from { ranges.append((c.from, end)) }
        }
        c.sink(Voice.pcm(c.wav), ranges)
    }

    /// 流れで届く声を鳴らす。lead なら「飛ばせる前半（トラさん）」として leadPlaying を立てる。
    /// 鳴り切ったら true。epoch が古ければ鳴らさない
    func playStream(_ chunks: AsyncThrowingStream<Data, Error>, epoch: Int, lead: Bool, onFirst: @escaping () -> Void, spoken: Spoken? = nil) async -> Bool {
        guard epoch == self.epoch else { spoken?([], []); return false }
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        flushCapture()
        player?.stop(); player = nil
        leadPlaying = lead
        let ok = await stream.play(chunks, onFirst: onFirst, spoken: spoken)
        if lead { leadPlaying = false }
        return ok
    }

    func stop() {
        epoch += 1
        queue = []
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        stream.stop()
        flushCapture()
        player?.stop(); player = nil
        speaking = nil
        loading = nil
        playingFile = nil
        leadPlaying = false
        leadEnd = nil
        leadTimer?.invalidate(); leadTimer = nil
    }

    /// いま声が鳴っているか（AI の声か端末の声）
    var isPlaying: Bool { (player?.isPlaying ?? false) || synth.isSpeaking || stream.isPlaying }
    /// 鳴っている声のどこまで聞いたか（0〜1）。AI の声なら再生位置から、流れで鳴らしている間と端末の声は分からないので 0.5
    var progress: Double? {
        if let p = player, p.isPlaying, p.duration > 0 { return min(1, p.currentTime / p.duration) }
        if synth.isSpeaking || stream.isPlaying { return 0.5 }
        return nil
    }

    /// 復習の音声など、ファイルを鳴らす。鳴っている間は playingFile にその URL が入る
    @Published private(set) var playingFile: URL?
    func playFile(_ url: URL) {
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        p.delegate = self
        player = p
        playingFile = url
        p.play()
    }

    /// 止めて、新しい番号を返す。この番号を play に渡すと、その間に止められていたら鳴らさない
    func begin() -> Int { stop(); return epoch }

    /// AI の声（WAV）を鳴らす。epoch が古ければ（その後に止められていれば）何もしない。鳴らせたら true。
    /// leadEnd は「飛ばせる前半（トラさんの説明）」が終わる秒。渡すと、その間は leadPlaying が true になり、skip() でそこまで飛ぶ。
    /// spoken は会話の音声を残すとき（true を返したときだけ、あとで 1 回呼ぶ）
    @discardableResult
    func play(_ wav: Data, epoch: Int, leadEnd: TimeInterval? = nil, spoken: Spoken? = nil) -> Bool {
        guard epoch == self.epoch, let p = try? AVAudioPlayer(data: wav) else { return false }
        flushCapture()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        p.delegate = self
        player = p
        self.leadEnd = leadEnd
        p.play()
        if let spoken { capture = (wav, [], 0, spoken) }
        if leadEnd != nil { watchLead() }
        return true
    }

    /// 飛ばせる前半（トラさんの説明）が鳴っている間 true（吹き出しの「飛ばす」を出すのに使う）
    @Published private(set) var leadPlaying = false
    private var leadEnd: TimeInterval?
    private var leadTimer: Timer?

    private func watchLead() {
        leadTimer?.invalidate()
        leadPlaying = true
        leadTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self else { t.invalidate(); return }
                let still = (self.player?.isPlaying ?? false) && (self.player?.currentTime ?? 0) < (self.leadEnd ?? 0)
                if !still { self.leadPlaying = false; t.invalidate(); self.leadTimer = nil }
            }
        }
    }

    /// 前半（トラさんの説明）を飛ばして、続き（ネイティブ役）から鳴らす。続きが無ければ止める。
    /// 端末の声で読んでいるときは、いま読んでいる文を止めて次の文へ
    func skip() {
        if stream.isPlaying {
            // 流れで鳴らしている前半を止めるだけ。続き（ネイティブ役）は呼び出し側の順送りで鳴る
            stream.stop()
            leadPlaying = false
            return
        }
        if let p = player, p.isPlaying {
            if let end = leadEnd, end < p.duration - 0.05 {
                // 飛ばした分は鳴っていないので、鳴った区間をここで区切る
                if var c = capture { c.ranges.append((c.from, p.currentTime)); c.from = end; capture = c }
                p.currentTime = end
            } else { stop() }
            leadPlaying = false
            return
        }
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
            leadPlaying = false
            if !queue.isEmpty { sayNext(rate: nextRate) }
        }
    }

    /// 端末の声で、いくつかの文を順に読む（言語は文ごと）。epoch が古ければ読まない。
    /// leadFirst なら最初の文は「飛ばせる前半」（トラさん）として leadPlaying を立てる
    func speakInOrder(_ items: [(text: String, language: String?)], rate: Float = 0.46, epoch: Int, leadFirst: Bool = false) {
        guard epoch == self.epoch else { return }
        queue = items.map { ($0.text, $0.language) }
        leadPlaying = leadFirst && !queue.isEmpty
        sayNext(rate: rate)
    }

    private func sayNext(rate: Float) {
        guard !queue.isEmpty else { return }
        let (text, lang) = queue.removeFirst()
        let u = AVSpeechUtterance(string: text)
        u.voice = Self.voice(for: lang ?? language)
        u.rate = rate
        u.postUtteranceDelay = 0.25
        nextRate = rate
        synth.speak(u)
    }
    private var nextRate: Float = 0.46

    /// 読み上げる言語（設定「話す言語」に合わせて AppModel が入れる）
    var language = TargetLanguage.default.locale
    private static var cache: [String: AVSpeechSynthesisVoice?] = [:]

    /// その言語でいちばん良い声を選ぶ。**端末に入っている声は機種と設定で違う**ので、
    /// 上等なものから順に探して、無ければ既定の声に落とす
    private static func voice(for lang: String) -> AVSpeechSynthesisVoice? {
        if let v = cache[lang] { return v }
        let vs = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(lang) }
        let v = vs.first(where: { $0.quality == .premium }) ?? vs.first(where: { $0.quality == .enhanced }) ?? AVSpeechSynthesisVoice(language: lang)
        cache[lang] = v
        return v
    }
}

extension Speaker: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in if self.player === p { self.flushCapture(); self.playingFile = nil; self.player = nil; self.leadPlaying = false; self.speaking = nil } }
    }
}

extension Speaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            self.speaking = nil
            self.leadPlaying = false   // 前半（トラさん）が読み終わった
            if !self.queue.isEmpty { self.sayNext(rate: self.nextRate) }
        }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = nil }
    }
}

/// 英語の文の横に置く、小さな読み上げボタン
struct SpeakButton: View {
    let text: String
    /// 読む言語。省略すると設定の「話す言語」
    var language: String? = nil
    @ObservedObject private var speaker = Speaker.shared

    private var isSpeaking: Bool { speaker.speaking == text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isLoading: Bool { speaker.loading == text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Button {
            speaker.toggle(text, language: language)
        } label: {
            Group {
                if isLoading { ProgressView().controlSize(.small) }
                else {
                    Image(systemName: isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2")
                        .font(.system(size: 15))
                        .foregroundStyle(isSpeaking ? Theme.accent : Theme.muted)
                }
            }
            .frame(width: 32, height: 32)       // 指で押せる大きさ
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("読み上げます")
    }
}

/// 読み上げボタンで作った AI の声の置き場（端末の中だけ）。同じ文は 2 回目から通信なしで鳴る。
/// キャッシュの場所なので、端末の空きが減れば OS が消すことがある（消えたら作り直すだけ）
enum SpokenCache {
    private static let keep = 300
    private static var dir: URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let d = base.appendingPathComponent("Spoken", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func url(_ text: String, voice: String, language: String) -> URL? {
        let digest = SHA256.hash(data: Data("\(voice)|\(language)|\(text)".utf8)).map { String(format: "%02x", $0) }.joined()
        return dir?.appendingPathComponent(digest + ".wav")
    }

    static func load(_ text: String, voice: String, language: String) -> Data? {
        guard let u = url(text, voice: voice, language: language), let d = try? Data(contentsOf: u), d.count > 44 else { return nil }
        return d
    }

    static func save(_ wav: Data, text: String, voice: String, language: String) {
        guard let u = url(text, voice: voice, language: language) else { return }
        try? wav.write(to: u, options: .atomic)
        prune()
    }

    /// 増えすぎたら古い順に消す
    private static func prune() {
        guard let dir, let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > keep else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (u, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - keep) { try? FileManager.default.removeItem(at: u) }
    }
}
