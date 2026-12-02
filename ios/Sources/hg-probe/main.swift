import Foundation
import HitorigotoCore

// JS 版と答えを突き合わせるための入口。標準入力に {"cases":[...]} を受け取り、
// 1 件ずつ Core を呼んで結果を JSON で返す。../test/parity_swift_test.mjs が使う。
//
// `hg-probe review --text "..."` / `hg-probe review --audio file.m4a [--asr "..."]` で
// 本物の Gemini に投げる（キーは ~/.config/nishira/gemini_api_key）。実 API の確認用

func decode<T: Decodable>(_ t: T.Type, _ v: Any?) -> T? {
    guard let v, let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
    return try? JSONDecoder().decode(t, from: d)
}

func encode<T: Encodable>(_ v: T) -> Any {
    let d = try! JSONEncoder().encode(v)
    return try! JSONSerialization.jsonObject(with: d)
}

func run(_ c: [String: Any]) -> Any {
    let fn = c["fn"] as? String ?? ""
    switch fn {
    case "prompts":
        return ["system": Prompts.system, "audio": Prompts.audio]
    case "parseFeedback":
        if let fb = Logic.parseFeedback(c["raw"] as? String) { return encode(fb) }
        return NSNull()
    case "promoteRecurring":
        let prev = decode([Recurring].self, c["prev"]) ?? []
        let issues = decode([Issue].self, c["issues"]) ?? []
        return encode(Logic.promoteRecurring(prev, issues: issues, today: c["today"] as? String ?? ""))
    case "topRecurring":
        let list = decode([Recurring].self, c["list"]) ?? []
        return encode(Logic.topRecurring(list, limit: c["limit"] as? Int ?? Logic.recurringSend, min: c["min"] as? Int ?? Logic.recurringMin))
    case "foldSessions":
        let list = decode([Session].self, c["sessions"]) ?? []
        return encode(Logic.foldSessions(list, keepFull: c["keepFull"] as? Int ?? Logic.keepFull, keepTotal: c["keepTotal"] as? Int ?? Logic.keepTotal))
    case "userMessage":
        let rec = decode([Recurring].self, c["recurring"]) ?? []
        let extra = c["extra"] as? String ?? ""
        if c["audio"] as? Bool == true { return Logic.buildEnglishAudioUserMessage(c["text"] as? String ?? "", recurring: rec, extra: extra) }
        return Logic.buildEnglishUserMessage(c["text"] as? String ?? "", recurring: rec, extra: extra)
    case "sessionText":
        let s = decode(Session.self, c["session"])!
        let L = c["labels"] as? [String: Any] ?? [:]
        let labels = Logic.Labels(corrected: L["corrected"] as? String ?? "", issues: L["issues"] as? String ?? "",
                                  good: L["good"] as? String ?? "", said: L["said"] as? String ?? "", pron: L["pron"] as? String ?? "",
                                  asks: L["asks"] as? String ?? "", more: L["more"] as? String ?? "",
                                  types: L["types"] as? [String: String] ?? [:])
        return Logic.buildSessionText(s, labels: labels)
    case "addDays":
        return PhraseLogic.addDays(c["date"] as? String ?? "", c["n"] as? Int ?? 0)
    case "daysBetween":
        return PhraseLogic.daysBetween(c["from"] as? String ?? "", c["to"] as? String ?? "")
    case "parsePhraseLine":
        if let r = PhraseLogic.parsePhraseLine(c["line"] as? String ?? "") { return ["phrase": r.phrase, "meaning": r.meaning] }
        return NSNull()
    case "detect":
        let d = PhraseLogic.detect(c["phrase"] as? String ?? "", in: c["text"] as? String ?? "")
        return ["used": d.used, "exact": d.exact, "asSaid": d.asSaid]
    case "rebuild":
        return encode(PhraseLogic.rebuild(decode(PhraseCard.self, c["card"])!))
    case "setSpeechResult":
        return encode(PhraseLogic.setSpeechResult(decode(PhraseCard.self, c["card"])!, today: c["today"] as? String ?? "",
                                                  result: c["result"] as? String ?? "", asSaid: c["asSaid"] as? String ?? ""))
    case "setRecallResult":
        return encode(PhraseLogic.setRecallResult(decode(PhraseCard.self, c["card"])!, today: c["today"] as? String ?? "", ok: c["ok"] as? Bool ?? false))
    case "setManualStatus":
        return encode(PhraseLogic.setManualStatus(decode(PhraseCard.self, c["card"])!, c["status"] as? String ?? "", today: c["today"] as? String ?? ""))
    case "pickToday":
        let list = decode([PhraseCard].self, c["list"]) ?? []
        let picked = PhraseLogic.pickToday(list, today: c["today"] as? String ?? "", total: c["total"] as? Int ?? PhraseLogic.defaultTotal,
                                           maxNew: c["maxNew"] as? Int ?? PhraseLogic.defaultNew, fixedIds: c["fixedIds"] as? [String] ?? [])
        return picked.map { $0.id }
    case "mergeAiTargets":
        let cards = decode([PhraseCard].self, c["cards"]) ?? []
        let ai = decode([Target].self, c["ai"]) ?? []
        let judged = PhraseLogic.mergeAiTargets(PhraseLogic.judge(cards, text: c["text"] as? String ?? ""), cards: cards, aiTargets: ai)
        // JS の judgePhrases は note を持たない（AI が触れたものだけ note が付く）
        return judged.map { j -> [String: Any] in
            var d: [String: Any] = ["id": j.id, "result": j.result, "asSaid": j.asSaid, "judge": j.judge]
            if j.judge == "ai" { d["note"] = j.note }
            return d
        }
    case "targetsSection":
        return PhraseLogic.targetsSection(decode([PhraseCard].self, c["cards"]) ?? [])
    case "dropEchoedAsks":
        return PhraseLogic.dropEchoedAsks(decode([Ask].self, c["asks"]) ?? [], cards: decode([PhraseCard].self, c["cards"]) ?? []).map(\.said)
    case "stats":
        let s = PhraseLogic.stats(decode([PhraseCard].self, c["list"]) ?? [])
        return ["total": s.total, "active": s.active, "fresh": s.fresh, "graduated": s.graduated]
    case "marks":
        return PhraseLogic.marks(decode(PhraseCard.self, c["card"])!)
    case "importJson":
        let data = (c["json"] as? String ?? "").data(using: .utf8)!
        let snap = decode(Snapshot.self, c["snapshot"]) ?? Snapshot()
        do {
            let r = try Merge.importJson(data, into: snap)
            return ["sessions": r.addedSessions, "recurring": r.snapshot.recurring.count, "phrases": r.snapshot.phrases.count]
        } catch { return ["error": "\(error)"] }
    default:
        return ["error": "unknown fn \(fn)"]
    }
}

// ---- 実 API（assess）----
// `hg-probe assess --snapshot snapshot.json --n 12 --runs 1 [--audio a.m4a --seconds 90]` 話す力の推定の点検（2026-11-12）。
// 記録の新しい順に、英語で 100 語以上の回を文字だけで採点する。--runs で同じ回を何度も採点し、ぶれを見る
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "assess" {
    var args = Array(CommandLine.arguments.dropFirst(2))
    func take(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
    }
    let n = Int(take("--n") ?? "") ?? 10
    let runs = Int(take("--runs") ?? "") ?? 1
    let skip = Int(take("--skip") ?? "") ?? 0
    let snap = take("--snapshot").flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
    let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let client = GeminiClient(key: key)
    let picked = (snap?.sessions ?? []).filter { s in
        guard s.talk == nil, let t = s.transcript else { return false }
        return Assess.metrics(transcript: t, seconds: nil, fixes: 0).words >= Assess.minWords
    }.dropFirst(skip).prefix(n)
    let sem = DispatchSemaphore(value: 0)
    Task {
        for s in picked {
            let t = s.transcript ?? ""
            let fixes = s.issues.count + (s.moreFixes?.count ?? 0)
            let m = Assess.metrics(transcript: t, seconds: nil, fixes: fixes)
            var line: [String] = []
            for _ in 0..<runs {
                do {
                    let axes = try await client.assess(audio: nil, mimeType: "", transcript: t, seconds: nil, fixes: fixes)
                    let a = Assess.make(axes: axes, metrics: m, audio: false)
                    let o = a.overall.map { CEFRScale.label($0) + "(\(CEFRScale.cse($0)))" } ?? "-"
                    line.append(o + " [" + a.axes.map { "\($0.key.prefix(3))=\($0.level)" }.joined(separator: " ") + "]" + (a.unstable.map { " !\($0)" } ?? ""))
                } catch { line.append("ERR \(error)") }
            }
            print("\(s.id.prefix(10)) words=\(m.words) fix/100=\(m.fixesPer100) mattr=\(m.mattr)")
            for l in line { print("   " + l) }
        }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// ---- 実 API（voice）----
// `hg-probe voice --lines lines.json --out out.wav` 三人で話すの 1 ターンぶんの行（TalkLine の JSON 配列）を AI の声にする。
// 読み上げる片（Voice.parts）と、かかった秒を出す。HG_RELAY=1 なら中継サーバーの /v1/voice を通る
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "voice" {
    var args = Array(CommandLine.arguments.dropFirst(2))
    func take(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
    }
    let env = ProcessInfo.processInfo.environment
    let lines: [TalkLine] = take("--lines").flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? JSONDecoder().decode([TalkLine].self, from: $0) } ?? []
    let out = take("--out") ?? "voice.wav"
    let lang = TargetLanguage(rawValue: env["HG_LANG"] ?? "en-US") ?? .enUS
    let client: GeminiClient
    if env["HG_RELAY"] == "1" {
        client = GeminiClient(transport: .relay(url: URL(string: env["HG_RELAY_URL"] ?? "https://hitorigoto-relay.jsphdn.workers.dev")!, deviceId: env["HG_DEVICE_ID"] ?? "0A1B2C3D-0000-4000-8000-0000000000AA", appKey: env["HG_RELAY_APPKEY"] ?? ""))
    } else {
        let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        client = GeminiClient(key: key)
    }
    let partner = Partners.find(env["HG_PARTNER"] ?? "", language: lang)
    let clarity = Voice.Clarity(rawValue: ProcessInfo.processInfo.environment["HG_CLARITY"] ?? "") ?? .natural
    let parts = Voice.parts(for: lines, partner: partner, clarity: clarity)
    for p in parts { print("[\(p.speaker)] \(p.text)") }
    let sem = DispatchSemaphore(value: 0)
    Task {
        let t0 = Date()
        do {
            let voices = Voice.voices(partner: partner, tora: env["HG_TORA"] ?? Voice.defaultToraVoice)
            let collide = Voice.collideParts(for: lines, partner: partner, clarity: clarity)
            var pieces: [Data] = []
            if collide.count >= 2 {
                // アプリと同じ: 言いかけを別々に作って重ねる
                async let a = client.speech([collide[0]], voices: voices)
                async let b = client.speech([collide[1]], voices: voices)
                pieces.append(Voice.collide(try await a, try await b))
                print("collide: [\(collide[0].speaker)] \(collide[0].text) × [\(collide[1].speaker)] \(collide[1].text)")
            }
            if env["HG_STREAM"] == "1" {
                // アプリの「届いた端から鳴らす」と同じ入口。最初の断片までの秒と、全体の秒を出す
                var pcm = Data(); var n = 0; var first: Double?
                for try await chunk in client.speechStream(parts, voices: voices) {
                    if first == nil { first = Date().timeIntervalSince(t0) }
                    n += 1; pcm += chunk
                }
                print(String(format: "stream: first chunk %.2fs  chunks %d  audio %.1fs", first ?? -1, n, Double(pcm.count) / 48000))
                pieces.append(Voice.wav(pcm: pcm, sampleRate: 24000))
            } else if env["HG_SPLIT"] == "1", parts.count >= 2, parts[0].speaker == Voice.tora {
                // アプリと同じ: トラさん先行のターンはトラさんの分を別に作ってつなぐ（飛ばせるように）
                async let a = client.speech([parts[0]], voices: voices)
                async let b = client.speech(Array(parts.dropFirst()), voices: voices)
                let (ta, tb) = (try await a, try await b)
                print(String(format: "split: tora %.2fs / rest %.2fs", Voice.duration(ta), Voice.duration(tb)))
                pieces.append(ta); pieces.append(tb)
            } else if !parts.isEmpty { pieces.append(try await client.speech(parts, voices: voices)) }
            let wav = pieces.count == 1 ? pieces[0] : Voice.join(pieces)
            try wav.write(to: URL(fileURLWithPath: out))
            print(String(format: "ok %.1fs %d bytes → %@", Date().timeIntervalSince(t0), wav.count, out))
        } catch { print("error: \(error)") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// ---- 実 API（clone）----
// `hg-probe clone --source talk.wav --consent consent.wav [--say "Hello"] [--out out.wav]`
// 自分の声を複製して鍵（voicekey_…）を出す。--say を付けると、その鍵で一言しゃべらせて WAV に書く。
// WAV は何 Hz でもよい（24kHz・モノラル・16bit に直してから送る: afconvert -f WAVE -d LEI16@24000 -c 1 in.wav out.wav）。
// 同意の文は Voice.consentStatement（--lang ja / en）を本人がそのまま読んだもの。HG_RELAY=1 なら中継の /v1/voice-clone・/v1/speak を通る
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "clone" {
    var args = Array(CommandLine.arguments.dropFirst(2))
    func take(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
    }
    let env = ProcessInfo.processInfo.environment
    if args.contains("--statement") { print(Voice.consentStatement(take("--lang") ?? "ja")); exit(0) }
    guard let sp = take("--source"), let cp = take("--consent"),
          let source = FileManager.default.contents(atPath: sp), let consent = FileManager.default.contents(atPath: cp) else {
        print("--source と --consent（どちらも WAV）が要ります。--statement で同意の文を出します"); exit(1)
    }
    let say = take("--say")
    let out = take("--out") ?? "clone.wav"
    let client: GeminiClient
    if env["HG_RELAY"] == "1" {
        client = GeminiClient(transport: .relay(url: URL(string: env["HG_RELAY_URL"] ?? "https://hitorigoto-relay.jsphdn.workers.dev")!, deviceId: env["HG_DEVICE_ID"] ?? "0A1B2C3D-0000-4000-8000-0000000000AA", appKey: env["HG_RELAY_APPKEY"] ?? ""))
    } else {
        let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        client = GeminiClient(key: key)
    }
    let sem = DispatchSemaphore(value: 0)
    Task {
        do {
            let t0 = Date()
            let key: String
            if let k = env["HG_VOICEKEY"] { key = k } else { key = try await client.createVoice(source: source, consent: consent) }
            print(String(format: "voicekey (%d chars) %.1fs: %@", key.count, Date().timeIntervalSince(t0), key))
            if let say {
                let t1 = Date()
                let partner = Voice.customPartner(id: "probe", name: env["HG_NAME"] ?? "Me", female: env["HG_FEMALE"] == "1", blurb: "", voice: key)
                let part = VoicePart(speaker: Voice.native, text: say, style: Voice.nativeStyle(partner, clarity: .natural))
                let wav = try await client.speech([part], voices: Voice.voices(partner: partner))
                try wav.write(to: URL(fileURLWithPath: out))
                print(String(format: "ok %.1fs  %.1fs of audio → %@", Date().timeIntervalSince(t1), Double(Voice.pcm(wav).count) / Double(Voice.sampleRate), out))
            }
        } catch { print("error: \(error)") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// ---- 実 API（recap）----
// `hg-probe recap --history h.json --out recap.wav` 会話の記録（TalkLine の JSON 配列）から復習の音声を作る。
// 台本だけ見たいときは --out を省く。HG_PARTNER / HG_TORA / HG_RELAY は voice と同じ
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "recap" {
    let args = Array(CommandLine.arguments.dropFirst(2))
    func take(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    let lines: [TalkLine] = take("--history").flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? JSONDecoder().decode([TalkLine].self, from: $0) } ?? []
    guard !lines.isEmpty else { print("--history が要ります"); exit(1) }
    let env = ProcessInfo.processInfo.environment
    let lang = TargetLanguage(rawValue: env["HG_LANG"] ?? "en-US") ?? .enUS
    let partner = Partners.find(env["HG_PARTNER"] ?? "", language: lang)
    let session = Talk.makeSession(id: "probe", lines: lines, good: env["HG_GOOD"] ?? "", engine: "probe")
    let client: GeminiClient
    if env["HG_RELAY"] == "1" {
        client = GeminiClient(transport: .relay(url: URL(string: env["HG_RELAY_URL"] ?? "https://hitorigoto-relay.jsphdn.workers.dev")!, deviceId: env["HG_DEVICE_ID"] ?? "0A1B2C3D-0000-4000-8000-0000000000AA", appKey: env["HG_RELAY_APPKEY"] ?? ""))
    } else {
        let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        client = GeminiClient(key: key)
    }
    let sem = DispatchSemaphore(value: 0)
    Task {
        do {
            let t0 = Date()
            let script = try await client.recapScript(message: Recap.userMessage(session: session, partner: partner, language: lang),
                                                      system: Recap.system(language: lang, partner: partner, explanation: .ja))
            for l in script { print("[\(l.who == "tora" ? "Tora" : partner.name)] \(l.text)") }
            let words = script.map(\.text).joined(separator: " ").split(separator: " ").count
            print("lines \(script.count)  words \(words)  script \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
            if let out = take("--out") {
                let voices = Voice.voices(partner: partner, tora: env["HG_TORA"] ?? Voice.defaultToraVoice)
                var pieces: [Data] = []
                for c in Recap.chunks(script, partner: partner) { pieces.append(try await client.speech(c, voices: voices)) }
                let wav = pieces.count == 1 ? pieces[0] : Voice.join(pieces, gap: 0.6)
                try wav.write(to: URL(fileURLWithPath: out))
                print("ok \(pieces.count) chunks  \(String(format: "%.1f", Double(Voice.pcm(wav).count) / Double(Voice.sampleRate)))s  \(String(format: "%.1f", Date().timeIntervalSince(t0)))s → \(out)")
            }
        } catch { print("error: \(error)") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// ---- 会話の音声（tape）----
// `hg-probe tape --out talk.m4a ai:open.wav me:turn1.wav ai:reply1.wav@0-1.2 me:turn2.wav ai:reply2.wav@0-0.6,1.5-3 ...`
// アプリと同じ道（TapeWriter → Tape.writeM4A）で、発言ごとの音声ファイルを話した順に 1 本の m4a にする。通信はしない。
// ai: は鳴らした声。@ のあとに実際に鳴った区間（秒）を書くと、その分だけ入る（被り・飛ばすの再現）。me: は学習者の録音
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "tape" {
    var args = Array(CommandLine.arguments.dropFirst(2))
    var out = "talk.m4a"
    if let i = args.firstIndex(of: "--out"), i + 1 < args.count { out = args[i + 1]; args.removeSubrange(i...(i + 1)) }
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hg-probe-tape-\(UUID().uuidString).pcm")
    guard !args.isEmpty, let w = TapeWriter(url: tmp) else { print("発言のファイルが要ります（ai:path か me:path）"); exit(1) }
    do {
        for a in args {
            guard let colon = a.firstIndex(of: ":") else { print("読めない引数: \(a)"); exit(1) }
            let who = String(a[..<colon])
            var path = String(a[a.index(after: colon)...])
            var ranges: [(from: Double, to: Double)]?
            if let at = path.lastIndex(of: "@") {
                ranges = path[path.index(after: at)...].split(separator: ",").compactMap { r in
                    let p = r.split(separator: "-").compactMap { Double($0) }
                    return p.count == 2 ? (p[0], p[1]) : nil
                }
                path = String(path[..<at])
            }
            let pcm = try Tape.readPCM(URL(fileURLWithPath: path))
            let full = Double(pcm.count) / Double(Tape.sampleRate)
            if who == "me" { w.appendMine(pcm) } else { w.appendSpoken(pcm, ranges: ranges ?? [(0, full)]) }
            if let m = w.marks.last { print(String(format: "%@  %6.2f → %6.2f  (%.2fs / 元 %.2fs)  %@", m.who, m.start, m.start + m.seconds, m.seconds, full, (path as NSString).lastPathComponent)) }
        }
        w.close()
        let url = URL(fileURLWithPath: out)
        try Tape.writeM4A(pcmFile: w.url, to: url)
        let back = try Tape.readPCM(url)
        let size = (try FileManager.default.attributesOfItem(atPath: out)[.size] as? Int) ?? 0
        print(String(format: "ok %d 発言  ためた長さ %.2fs  m4a の長さ %.2fs  %.0f KB（10 分なら約 %.1f MB）→ %@", w.marks.count, w.seconds, Double(back.count) / Double(Tape.sampleRate), Double(size) / 1000, Double(size) / max(1, w.seconds) * 600 / 1_000_000, out))
    } catch { print("error: \(error)") }
    w.discard()
    exit(0)
}

// ---- 実 API（exam）----
// `hg-probe exam --topic "..." --audio speech.m4a` スピーチ→最初の質問。`--answer a.m4a --history h.json [--last]` 回答→次の質問。
// `--score --history h.json` 採点。--notes は覚え書き（" | " 区切り）。結果は Gemini の JSON をそのまま出す
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "exam" {
    var args = Array(CommandLine.arguments.dropFirst(2))
    func take(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
    }
    let topic = take("--topic") ?? ExamTopics.all[0]
    let speech = take("--audio"), answer = take("--answer")
    let history: [TalkLine] = take("--history").flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? JSONDecoder().decode([TalkLine].self, from: $0) } ?? []
    let notes = take("--notes")?.components(separatedBy: " | ") ?? []
    let level = ExamLevel(rawValue: take("--level") ?? "g1") ?? .g1
    let request: Exam.Request = args.contains("--open") ? .open(topic: topic) : (speech != nil ? .speech(topic: topic) : (answer != nil ? .answer(topic: topic, last: args.contains("--last")) : .score(topic: topic)))
    let audio = (speech ?? answer).flatMap { FileManager.default.contents(atPath: $0) }
    let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let client = GeminiClient(key: key)
    let sem = DispatchSemaphore(value: 0)
    Task {
        do {
            let raw = try await client.exam(audio: audio, mimeType: "audio/mp4", message: Exam.userMessage(request, history: history, notes: notes, level: level), system: Exam.system(level: level))
            print(raw)
            if case .score = request { print(Exam.parseResult(raw, pronunciation: nil, level: level).map { "total=\($0.total) fixes=\($0.fixes.count) phrases=\($0.phrases.count) modelWords=\($0.model.split(separator: " ").count)" } ?? "PARSE FAILED") }
            else { print(Exam.parseTurn(raw).map { "parsed heard=\($0.heard.count) q=\($0.question) followUp=\($0.followUp) pron=\($0.pronunciation?.score ?? -1)" } ?? "PARSE FAILED") }
        } catch { print("ERROR \(error)") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// ---- 実 API（talk）----
// `hg-probe talk --open "話題"` / `hg-probe talk --audio turn.m4a [--history h.json]` 三人で話すの 1 ターンを本物の Gemini に投げる。
// --history は TalkLine の JSON 配列（省略可）。--hint / --close も可。結果は JSON で返す
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "talk" {
    var args = Array(CommandLine.arguments.dropFirst(2))
    func take(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
    }
    let audioPath = take("--audio")
    let topic = take("--open")
    let historyPath = take("--history")
    let repeatWays = take("--repeat")?.components(separatedBy: " / ") ?? []
    let rerunPath = take("--rerun")          // さっきの会話（TalkLine の JSON 配列）→「もう一回」のはじまり
    let reviewPath = take("--review")        // 前回の会話の記録（Session の JSON）→ 翌日の Sam が振る
    let isHint = args.contains("--hint"), isClose = args.contains("--close")
    let opener = Talk.Opener(rawValue: take("--opener") ?? "") ?? .native   // だれから話し始めるか（native / tora）。自分からは --open なしで --audio だけ
    let cutLine = take("--cutin")            // 被り: 途中で遮った Sam の発言（全文）
    let cutHeard = Double(take("--cutin-heard") ?? "0.3") ?? 0.3
    let isDemo = args.contains("--demo")     // 譲り合いの見本のターン
    let env = ProcessInfo.processInfo.environment
    let client: GeminiClient
    if env["HG_RELAY"] == "1" {
        client = GeminiClient(transport: .relay(url: URL(string: env["HG_RELAY_URL"] ?? "https://hitorigoto-relay.jsphdn.workers.dev")!, deviceId: env["HG_DEVICE_ID"] ?? "0A1B2C3D-0000-4000-8000-0000000000AA", appKey: env["HG_RELAY_APPKEY"] ?? ""))
    } else {
        let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        client = GeminiClient(key: key)
    }
    let history: [TalkLine] = historyPath.flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? JSONDecoder().decode([TalkLine].self, from: $0) } ?? []
    let rerun: [TalkLine] = rerunPath.flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? JSONDecoder().decode([TalkLine].self, from: $0) } ?? []
    let reviewSessions: [Session] = reviewPath.flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? JSONDecoder().decode([Session].self, from: $0) } ?? []
    let review = TalkReview.from(sessions: reviewSessions, today: Logic.todayStamp())
    let request: Talk.Request = topic.map { .open(topic: $0, rerun: rerun, opener: opener) } ?? (!repeatWays.isEmpty ? .repeat(ways: repeatWays) : (isHint ? .hint(wish: env["HG_WISH"] ?? "") : (isClose ? .close : .speak)))
    let audio = audioPath.flatMap { FileManager.default.contents(atPath: $0) }
    let lang = TargetLanguage(rawValue: env["HG_LANG"] ?? "en-US") ?? .enUS
    let message = Talk.userMessage(request: request, history: history, language: lang, targets: (env["HG_TARGETS"] ?? "").split(separator: ",").map(String.init), review: review, hasAudio: audio != nil,
                                   cutIn: cutLine.map { CutIn(line: $0, heard: cutHeard, first: !args.contains("--not-first")) }, overlapDemo: isDemo, explanation: .ja)
    let sem = DispatchSemaphore(value: 0)
    Task {
        do {
            let t = try await client.talk(audio: audio, mimeType: "audio/mp4", message: message, system: Talk.system(language: lang, explanation: .ja))
            let out: [String: Any] = ["heard": t.heard, "corrected": t.corrected, "reply": t.reply, "reply_sub": t.replySub, "help": t.help, "help_sub": t.helpSub,
                                      "asks": encode(t.asks), "fixes": encode(t.fixes), "good": t.good, "said_ok": t.saidOk, "stuck": t.stuck,
                                      "banter": t.banter.map { ["who": $0.who, "text": $0.text, "sub": $0.sub, "tag": $0.tag] }]
            let d = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .withoutEscapingSlashes])
            print(String(data: d, encoding: .utf8)!)
        } catch { print("{\"error\": \"\(error)\"}") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// ---- 実 API（scan）----
// `hg-probe scan --image shot.png [--image shot2.jpg]` スクショから表現の候補を取り出す（画像はそのまま送る。4MB まで）
// HG_RELAY=1 なら中継サーバーの /v1/scan を通る
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "scan" {
    var paths: [String] = []
    var args = Array(CommandLine.arguments.dropFirst(2))
    while let i = args.firstIndex(of: "--image"), i + 1 < args.count { paths.append(args[i + 1]); args.removeSubrange(i...(i + 1)) }
    let env = ProcessInfo.processInfo.environment
    let client: GeminiClient
    if env["HG_RELAY"] == "1" {
        client = GeminiClient(transport: .relay(url: URL(string: env["HG_RELAY_URL"] ?? "https://hitorigoto-relay.jsphdn.workers.dev")!, deviceId: env["HG_DEVICE_ID"] ?? "0A1B2C3D-0000-4000-8000-0000000000AA", appKey: env["HG_RELAY_APPKEY"] ?? ""))
    } else {
        let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        client = GeminiClient(key: key)
    }
    let sem = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0
    Task {
        for p in paths {
            guard let data = FileManager.default.contents(atPath: p) else { print("NG: 読めない \(p)"); exitCode = 1; continue }
            do {
                let started = Date()
                let items = try await client.scanImage(data, system: Scan.system(language: .enUS, explanation: .ja))
                print("== \(p)（\(data.count / 1024)KB・\(String(format: "%.1f", Date().timeIntervalSince(started)))秒）")
                for c in items { print("・[\(c.kind)] \(c.phrase)\n  意味: \(c.meaning)\n  例文: \(c.example.replacingOccurrences(of: "\n", with: " / "))") }
                if items.isEmpty { print("（候補なし）") }
            } catch { print("NG: \(p) \(error)"); exitCode = 1 }
        }
        sem.signal()
    }
    sem.wait()
    exit(exitCode)
}

// ---- 実 API（explain）----
// `hg-probe explain --original "..." --suggestion "..." [--reason "..."] [--question "..."] [--preset deeper|examples|grammar|compare]`
// HG_RELAY=1 なら中継サーバーの /v1/explain を通る
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "explain" {
    var args = Array(CommandLine.arguments.dropFirst(2))
    func opt(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
    }
    let topic = ExplainTopic(kind: opt("--kind") ?? "issue", original: opt("--original") ?? "", suggestion: opt("--suggestion") ?? "", reason: opt("--reason") ?? "")
    let preset = Explain.Preset(rawValue: opt("--preset") ?? "")
    let question = opt("--question") ?? preset?.label ?? Explain.Preset.deeper.label
    let context = opt("--context") ?? ""
    let env = ProcessInfo.processInfo.environment
    let client: GeminiClient
    if env["HG_RELAY"] == "1" {
        client = GeminiClient(transport: .relay(url: URL(string: "https://hitorigoto-relay.jsphdn.workers.dev")!, deviceId: env["HG_DEVICE_ID"] ?? "0A1B2C3D-0000-4000-8000-0000000000AA", appKey: env["HG_RELAY_APPKEY"] ?? ""))
    } else {
        let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        client = GeminiClient(key: key)
    }
    let sem = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0
    Task {
        do {
            let t = try await client.explain(topic: topic, context: context, history: [], question: question,
                                             request: preset?.request, system: Explain.system(language: .enUS, explanation: .ja))
            print("Q: \(t.q)\n\n\(t.a)\n")
            for e in t.examples { print("・\(e.text)\n  \(e.ja)") }
            if case .relay = client.transport { print("\nquota:", await client.explainQuota().map { "\($0.used)/\($0.limit)" } ?? "?") }
        } catch { print("NG: \(error)"); exitCode = 1 }
        sem.signal()
    }
    sem.wait()
    exit(exitCode)
}

// ---- 実 API（audit）: 保存してある添削に、直しの点検だけをかける ----
// hg-probe audit --said <言った文のファイル> --feedback <Feedback の JSON ファイル>
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "audit" {
    let args = Array(CommandLine.arguments.dropFirst(2))
    func opt(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    guard let said = opt("--said").flatMap({ try? String(contentsOfFile: $0, encoding: .utf8) }),
          let fb = opt("--feedback").flatMap({ try? Data(contentsOf: URL(fileURLWithPath: $0)) }).flatMap({ try? JSONDecoder().decode(Feedback.self, from: $0) }) else {
        FileHandle.standardError.write("NG: --said と --feedback が要ります\n".data(using: .utf8)!); exit(1)
    }
    let key = (try? String(contentsOfFile: NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let client = GeminiClient(key: key)
    let sem = DispatchSemaphore(value: 0)
    Task {
        let before = Audit.uncovered(said: said, feedback: fb)
        let t0 = Date()
        let tried = await client.auditTry(fb, said: said, language: .enUS, explanation: .ja)
        if tried == nil { print("NG: 点検の返事が取れなかった（通信か、返事の形）") }
        let out = tried ?? fb
        print(String(format: "%.1f 秒・説明の無い書き換え %d → %d・ほかの直し %d → %d 件", Date().timeIntervalSince(t0),
                     before.count, Audit.uncovered(said: said, feedback: out).count, fb.moreFixes.count, out.moreFixes.count))
        print("\n【修正版】\n\(out.correctedText)\n\n【足した直し】")
        for f in out.moreFixes { print("・\(f.original) → \(f.suggestion)\n   \(f.note)") }
        let gone = fb.issues.filter { i in !out.issues.contains(i) }
        if !gone.isEmpty { print("\n【取り消した直し（聞き違い）】"); for i in gone { print("・\(i.original ?? "") → \(i.suggestion)") } }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// ---- 実 API（review）----
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "review" {
    var args = Array(CommandLine.arguments.dropFirst(2))
    func opt(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
    }
    let text = opt("--text"), audio = opt("--audio"), asr = opt("--asr") ?? ""
    let doAudit = args.contains("--audit")
    let targets = (opt("--targets") ?? "").split(separator: "|").map(String.init)
    let lang = TargetLanguage(rawValue: opt("--lang") ?? "") ?? .default
    let explain: TargetLanguage.Explanation = opt("--explain") == "en" ? .en : .ja
    let keyPath = NSString(string: "~/.config/nishira/gemini_api_key").expandingTildeInPath
    guard let key = try? String(contentsOfFile: keyPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
        FileHandle.standardError.write("NG: キーが読めません\n".data(using: .utf8)!); exit(1)
    }
    let cards = targets.compactMap { PhraseLogic.makePhrase(phrase: $0, today: Logic.todayStamp()) }
    let extra = PhraseLogic.targetsSection(cards)
    // HG_RELAY=1 なら開発者の中継サーバー経由（キー不要）。HG_RELAY_APPKEY と HG_RELAY_URL を環境変数で
    let env = ProcessInfo.processInfo.environment
    let client: GeminiClient
    if env["HG_RELAY"] == "1", let u = URL(string: env["HG_RELAY_URL"] ?? "https://hitorigoto-relay.jsphdn.workers.dev") {
        client = GeminiClient(transport: .relay(url: u, deviceId: env["HG_DEVICE_ID"] ?? "0A1B2C3D-0000-4000-8000-0000000000AA", appKey: env["HG_RELAY_APPKEY"] ?? ""))
    } else {
        client = GeminiClient(key: key)
    }
    let sem = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0
    Task {
        do {
            let t0 = Date()
            var fb: Feedback
            if let audio {
                let data = try Data(contentsOf: URL(fileURLWithPath: audio))
                let mime = audio.hasSuffix(".wav") ? "audio/wav" : audio.hasSuffix(".webm") ? "audio/webm" : "audio/mp4"
                fb = try await client.reviewEnglishAudio(data, mimeType: mime, asrTranscript: asr, recurring: [], extra: extra, system: lang.localize(Prompts.audio, explanation: explain))
            } else {
                fb = try await client.reviewEnglish(text ?? "", recurring: [], extra: extra, system: lang.localize(Prompts.system, explanation: explain))
            }
            let secs = String(format: "%.1f", Date().timeIntervalSince(t0))
            // --audit: 直しの点検（説明の無い書き換えが多い回だけ聞き直す）を通す
            if doAudit {
                let said = fb.transcript.isEmpty ? (text ?? "") : fb.transcript
                let before = Audit.uncovered(said: said, feedback: fb)
                let t1 = Date()
                let fb2 = await client.audited(fb, said: said, language: lang, explanation: explain)
                let info = "audit: uncovered \(before.count) → \(Audit.uncovered(said: said, feedback: fb2).count)・more_fixes \(fb.moreFixes.count) → \(fb2.moreFixes.count)・"
                    + "corrected \(fb.correctedText == fb2.correctedText ? "same" : "changed")・" + String(format: "%.1fs\n", Date().timeIntervalSince(t1))
                FileHandle.standardError.write(info.data(using: .utf8)!)
                fb = fb2
            }
            let out = try JSONSerialization.data(withJSONObject: ["seconds": secs, "feedback": encode(fb),
                "judged": PhraseLogic.mergeAiTargets(PhraseLogic.judge(cards, text: fb.transcript.isEmpty ? (text ?? "") : fb.transcript), cards: cards, aiTargets: fb.targets)
                    .map { j in ["phrase": cards.first { $0.id == j.id }?.phrase ?? "", "result": j.result, "judge": j.judge, "asSaid": j.asSaid, "note": j.note] }],
                options: [.prettyPrinted, .withoutEscapingSlashes])
            print(String(data: out, encoding: .utf8)!)
        } catch {
            print("NG: \(error)"); exitCode = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(exitCode)
}

// ---- 突き合わせ（stdin → stdout）----
let input = FileHandle.standardInput.readDataToEndOfFile()
guard let obj = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
      let cases = obj["cases"] as? [[String: Any]] else {
    FileHandle.standardError.write("NG: 入力が読めません\n".data(using: .utf8)!); exit(1)
}
let results = cases.map(run)
let out = try! JSONSerialization.data(withJSONObject: ["results": results], options: [.withoutEscapingSlashes])
FileHandle.standardOutput.write(out)
