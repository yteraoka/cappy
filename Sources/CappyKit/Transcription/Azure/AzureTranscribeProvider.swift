import Foundation

/// Azure Speech の MAI-Transcribe（LLM Speech API）による文字起こしの設定（[profiles.<name>.transcribe]）
public struct AzureTranscribeSettings: Sendable, Equatable {
    public static let defaultModel = "MAI-Transcribe-2.5"
    public static let styles: Set<String> = ["verbatim", "clean"]

    /// enhancedMode.model に渡すモデル名
    public var model: String = AzureTranscribeSettings.defaultModel
    /// 1 リクエストあたりの長さ（分）。プレビュー中の話者分離は短い音声向けのため、長い録音は分割して送る
    public var chunkMinutes: Int = 30
    /// remote トラックで話者分離を行うか
    public var diarization: Bool = true
    /// 話者分離の最大人数（nil ならサービスに任せる）
    public var maxSpeakers: Int?
    /// 単語タイムスタンプ（長い発言を分けるのに使う）
    public var wordTimestamps: Bool = true
    /// 認識を寄せたい語句（phraseList）
    public var phrases: [String] = []
    /// verbatim（言いよどみも残す）/ clean（読みやすく整える）。nil ならサービスの既定（verbatim）
    public var style: String?

    public init() {}

    public var chunkSeconds: TimeInterval { TimeInterval(max(1, chunkMinutes) * 60) }
}

/// Azure Speech の MAI-Transcribe（transcriptions:transcribe、enhancedMode）による録音済みファイルの文字起こし。
/// 同期 API なので、投入（submit）の中で分割・送信・認識まで行い、結果をジョブ情報（session.json）に保存する。
/// 音声はリクエストに直接入れて送るため、バケットは使わない。分割ごとの結果はセッションディレクトリに一時保存し、
/// 途中で中断しても完了済みの分割は送り直さない。
public struct AzureTranscribeProvider: TranscriptionProvider {
    public let name = "azure"
    public var model: String? { settings.model }

    public static let apiVersion = "2025-10-15"
    /// 1 リクエストの音声の上限（300 MB）
    public static let maxRequestBytes: Int64 = 300 * 1024 * 1024

    public let settings: AzureTranscribeSettings
    public let endpoint: URL
    let credential: AzureCredential
    let transport: HTTPTransport
    let retry: RetryPolicy
    /// 同時に認識する分割の数
    let concurrency: Int

    public init(settings: AzureTranscribeSettings, endpoint: URL, credential: AzureCredential,
                transport: HTTPTransport = URLSessionTransport(), retry: RetryPolicy = RetryPolicy(),
                concurrency: Int = 2) {
        self.settings = settings
        self.endpoint = endpoint
        self.credential = credential
        self.transport = transport
        self.retry = retry
        self.concurrency = max(1, concurrency)
    }

    public var transcribeURL: URL {
        // appendingPathComponent はパスの「:」の扱いが環境によって違うため、文字列で組み立てる
        URL(string: endpoint.absoluteString + "/speechtotext/transcriptions:transcribe?api-version=\(Self.apiVersion)")!
    }

    // MARK: submit（認識まで行う）

    struct ChunkResult: Codable {
        var offsetMs: Int64
        var segments: [Segment]
        var diarization: Bool
    }

    public func submit(_ track: AudioTrack, options: TranscriptionOptions) async throws -> JobHandle {
        let sessionDir = track.url.deletingLastPathComponent()
        let chunkDir = sessionDir.appendingPathComponent(".chunks-azure-\(track.id.rawValue)")
        let cacheDir = sessionDir.appendingPathComponent(".azure-\(track.id.rawValue)")
        let chunks = try SendFileConverter.split(track.url, maxSeconds: settings.chunkSeconds, into: chunkDir)
        defer { try? FileManager.default.removeItem(at: chunkDir) }
        try FileSecurity.createPrivateDirectory(cacheDir)

        // 設定が変わったら一時保存した結果は使わない
        let key = [settings.model, options.language, String(options.diarization), String(options.wordTimestamps),
                   String(chunks.count), String(settings.chunkMinutes), settings.maxSpeakers.map { String($0) } ?? "",
                   settings.style ?? "", settings.phrases.joined(separator: ",")]
            .joined(separator: "|")
        let keyFile = cacheDir.appendingPathComponent("key")
        if (try? String(contentsOf: keyFile, encoding: .utf8)) != key {
            try? FileManager.default.removeItem(at: cacheDir)
            try FileSecurity.createPrivateDirectory(cacheDir)
            try FileSecurity.writeAtomically(Data(key.utf8), to: keyFile)
        }

        let total = chunks.count
        let progress = ProgressCounter()
        let results: [ChunkResult] = try await withThrowingTaskGroup(of: (Int, ChunkResult).self) { group in
            var out = [ChunkResult?](repeating: nil, count: total)
            var next = 0
            func launch(_ i: Int) {
                let chunk = chunks[i]
                let cacheFile = cacheDir.appendingPathComponent(String(format: "%03d.json", i))
                group.addTask {
                    if let data = try? Data(contentsOf: cacheFile),
                       let cached = try? JSONDecoder().decode(ChunkResult.self, from: data) {
                        return (i, cached)
                    }
                    let r = try await recognize(chunk: chunk, track: track, options: options, workDir: chunkDir)
                    try FileSecurity.writeAtomically(try JSONEncoder().encode(r), to: cacheFile)
                    return (i, r)
                }
            }
            while next < min(concurrency, total) { launch(next); next += 1 }
            for try await (i, r) in group {
                out[i] = r
                let done = progress.increment()
                Console.status(tr("Recognizing \(track.id.displayName) (\(track.id.rawValue)) \(done)/\(total)", ja: "\(track.id.displayName)（\(track.id.rawValue)）を認識しています \(done)/\(total)"))
                if next < total { launch(next); next += 1 }
            }
            return out.compactMap { $0 }
        }
        Console.clearStatus()

        let diarization = options.diarization && results.allSatisfy(\.diarization)
        let segments = results.flatMap(\.segments).sorted { $0.startMs < $1.startMs }
        var info: [String: String] = [
            "segments": String(decoding: try JSONEncoder().encode(segments), as: UTF8.self),
            "diarization": diarization ? "true" : "false",
            "language": options.language,
            "endpoint": endpoint.absoluteString,
        ]
        if options.diarization && !diarization {
            info["diarization_note"] = tr("Ran without speaker diarization because the model rejected it", ja: "モデルが話者分離を受け付けなかったため、話者分離なしで実行しました")
        }
        try? FileManager.default.removeItem(at: cacheDir)
        CappyLog.shared.info(tr("Recognized with \(settings.model) track=\(track.id.rawValue) chunks=\(total) segments=\(segments.count)", ja: "\(settings.model) で認識しました track=\(track.id.rawValue) chunks=\(total) segments=\(segments.count)"))
        return JobHandle(provider: name, track: track.id, id: "azure:\(track.sessionID):\(track.id.rawValue)", info: info)
    }

    func recognize(chunk: SendFileConverter.Chunk, track: AudioTrack, options: TranscriptionOptions,
                   workDir: URL) async throws -> ChunkResult {
        func run(diarization: Bool) async throws -> ChunkResult {
            let definition = try self.definition(options: options, diarization: diarization)
            let resp = try await call(audio: chunk.url, definition: definition, workDir: workDir)
            guard let obj = try JSONSerialization.jsonObject(with: resp.body) as? [String: Any] else {
                throw CappyError.transcription(tr("Invalid response from Azure Speech", ja: "Azure Speech の応答が不正です"))
            }
            let segments = AzureTranscriptParser.segments(response: obj, track: track.id, offsetMs: track.offsetMs + chunk.offsetMs,
                                                          chunkDurationMs: chunk.durationMs, language: options.language,
                                                          diarization: diarization)
            return ChunkResult(offsetMs: chunk.offsetMs, segments: segments, diarization: diarization)
        }
        do {
            return try await run(diarization: options.diarization)
        } catch let e as AzureAPIError where options.diarization && Self.isDiarizationUnsupported(e) {
            CappyLog.shared.warning(tr("\(track.id.rawValue): disabled speaker diarization because it is not supported: \(e.message)", ja: "\(track.id.rawValue): 話者分離に対応していないため無効にしました: \(e.message)"))
            return try await run(diarization: false)
        }
    }

    static func isDiarizationUnsupported(_ e: AzureAPIError) -> Bool {
        guard e.httpStatus == 400 || e.httpStatus == 422 else { return false }
        let m = e.message.lowercased()
        return m.contains("diariz") || m.contains("speaker")
    }

    /// multipart の definition（JSON）
    func definition(options: TranscriptionOptions, diarization: Bool) throws -> Data {
        var enhanced: [String: Any] = ["enabled": true, "model": settings.model]
        var modelOptions: [String: Any] = [:]
        if options.wordTimestamps { modelOptions["timestamps"] = "word" }
        if let style = settings.style { modelOptions["transcribeStyle"] = style }
        if !modelOptions.isEmpty { enhanced["modelOptions"] = modelOptions }
        var def: [String: Any] = ["enhancedMode": enhanced]
        // 言語は 1 つだけ（強いヒントとして使われる）。auto なら自動判定に任せる
        if !options.language.isEmpty && options.language.lowercased() != "auto" { def["locales"] = [options.language] }
        if diarization {
            var d: [String: Any] = ["enabled": true]
            if let n = options.maxSpeakers ?? settings.maxSpeakers { d["maxSpeakers"] = n }
            def["diarization"] = d
        }
        if !settings.phrases.isEmpty { def["phraseList"] = ["phrases": settings.phrases] }
        return try JSONSerialization.data(withJSONObject: def, options: [.sortedKeys])
    }

    /// 音声と definition を multipart/form-data で送る（本文はファイルに組み立ててから送る）
    func call(audio: URL, definition: Data, workDir: URL) async throws -> HTTPResponse {
        let boundary = "cappy-\(UUID().uuidString)"
        // 1 本に収まるときは分割しないため、作業用のディレクトリはまだない
        try FileSecurity.createPrivateDirectory(workDir)
        let body = workDir.appendingPathComponent("request-\(UUID().uuidString.prefix(8)).multipart")
        try Self.writeMultipart(audio: audio, definition: definition, boundary: boundary, to: body)
        defer { try? FileManager.default.removeItem(at: body) }
        let size = (try? FileManager.default.attributesOfItem(atPath: body.path)[.size] as? NSNumber)?.int64Value ?? 0
        if size > Self.maxRequestBytes {
            throw CappyError.transcription(tr("The audio is too large for one request (\(size >> 20) MB, up to 300 MB)", ja: "1 回のリクエストに入る音声の大きさを超えています（\(size >> 20) MB、上限 300 MB）"),
                                           hint: tr("Lower transcribe.chunk_minutes", ja: "transcribe.chunk_minutes を小さくしてください"))
        }
        let url = transcribeURL
        return try await retry.run(tr("Transcription with \(settings.model)", ja: "\(settings.model) による文字起こし")) {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            // 長い音声の認識には時間がかかる
            req.timeoutInterval = 900
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            for (k, v) in try await credential.headers() { req.setValue(v, forHTTPHeaderField: k) }
            let r = try await transport.upload(req, fromFile: body)
            guard r.status == 200 else { throw AzureAPIError.from(r) }
            return r
        }
    }

    static func writeMultipart(audio: URL, definition: Data, boundary: String, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        let ext = audio.pathExtension.lowercased()
        let mime = ext == "flac" ? "audio/flac" : "audio/wav"
        try h.write(contentsOf: Data((
            "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"audio\"; filename=\"audio.\(ext.isEmpty ? "wav" : ext)\"\r\n"
            + "Content-Type: \(mime)\r\n\r\n").utf8))
        let r = try FileHandle(forReadingFrom: audio)
        defer { try? r.close() }
        while let data = try r.read(upToCount: 1 << 20), !data.isEmpty {
            try h.write(contentsOf: data)
        }
        try h.write(contentsOf: Data((
            "\r\n--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"definition\"\r\n"
            + "Content-Type: application/json\r\n\r\n").utf8))
        try h.write(contentsOf: definition)
        try h.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    // MARK: status / result / cleanup

    public func status(of job: JobHandle) async throws -> JobStatus {
        job.info["segments"] == nil ? .failed(tr("No recognition result (start over with --force)", ja: "認識結果がありません（--force でやり直してください）")) : .done
    }

    public func result(of job: JobHandle) async throws -> [Segment] {
        guard let s = job.info["segments"] else {
            throw CappyError.transcription(tr("No recognition result", ja: "認識結果がありません"), hint: tr("Start over with `cappy transcribe --force`", ja: "`cappy transcribe --force` でやり直してください"))
        }
        return try JSONDecoder().decode([Segment].self, from: Data(s.utf8))
    }

    /// クラウドに残るものはない
    public func cleanup(_ job: JobHandle) async throws {}

    // MARK: doctor

    /// 1 秒の無音を送って、エンドポイント・認証・モデルを確かめる
    public func checkAPI() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cappy-doctor-\(UUID().uuidString.prefix(8))")
        try FileSecurity.createPrivateDirectory(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appendingPathComponent("silence.wav")
        try Self.silenceWAV(seconds: 1).write(to: wav)
        let def = try definition(options: TranscriptionOptions(language: "en-US", diarization: false, wordTimestamps: false),
                                 diarization: false)
        _ = try await call(audio: wav, definition: def, workDir: dir)
    }

    /// 16 kHz・16 bit・モノラルの無音の WAV
    static func silenceWAV(seconds: Int) -> Data {
        let rate: UInt32 = 16_000
        let dataSize = rate * 2 * UInt32(seconds)
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataSize)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataSize)
        d.append(Data(count: Int(dataSize)))
        return d
    }
}

/// transcriptions:transcribe の応答（phrases）を Segment に変換する
public enum AzureTranscriptParser {
    struct Word {
        var text: String
        var startMs: Int64?
        var endMs: Int64?
        var speaker: String?
    }

    static func number(_ v: Any?) -> Int64? {
        if let n = v as? NSNumber { return n.int64Value }
        if let s = v as? String { return Int64(s) }
        return nil
    }

    static func label(_ v: Any?) -> String? {
        if let n = v as? NSNumber { return n.stringValue }
        if let s = v as? String, !s.isEmpty { return s }
        return nil
    }

    public static func segments(response obj: [String: Any], track: TrackID, offsetMs: Int64, chunkDurationMs: Int64,
                                language: String, diarization: Bool) -> [Segment] {
        let sep = GoogleResultParser.joiner(for: language)
        var out: [Segment] = []
        var untimed: [(text: String, speaker: String?)] = []
        let phrases = (obj["phrases"] as? [[String: Any]]) ?? []
        for p in phrases {
            let text = ((p["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let speaker = diarization ? label(p["speaker"]) : nil
            // 信頼度 0 は「値がない」ことが多い（MAI-Transcribe は 0 を返す）
            let confidence = (p["confidence"] as? NSNumber)?.doubleValue.nonZero
            let words: [Word] = ((p["words"] as? [[String: Any]]) ?? []).compactMap { w in
                let t = ((w["text"] as? String) ?? (w["word"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { return nil }
                let s = number(w["offsetMilliseconds"])
                let e = s.flatMap { s in number(w["durationMilliseconds"]).map { s + $0 } }
                return Word(text: t, startMs: s, endMs: e, speaker: diarization ? (label(w["speaker"]) ?? speaker) : nil)
            }
            if text.isEmpty && words.isEmpty { continue }
            guard let start = number(p["offsetMilliseconds"]) ?? words.compactMap(\.startMs).first else {
                untimed.append((text.isEmpty ? words.map(\.text).joined(separator: sep) : text, speaker))
                continue
            }
            let end = max(start, number(p["durationMilliseconds"]).map { start + $0 } ?? words.compactMap(\.endMs).last ?? start)
            let timed = words.count > 1 && words.allSatisfy { $0.startMs != nil && $0.endMs != nil }
            let mixedSpeakers = Set(words.map { $0.speaker ?? "" }).count > 1
            // 長い発言と、途中で話者が変わる発言は単語の区切りで分ける
            if timed && (end - start > GeminiTranscriptParser.maxSegmentMs || mixedSpeakers) {
                out += split(words: words, track: track, offsetMs: offsetMs, sep: sep, confidence: confidence)
            } else {
                out.append(Segment(track: track, speaker: speaker ?? words.first?.speaker, startMs: offsetMs + start,
                                   endMs: offsetMs + end, text: text.isEmpty ? words.map(\.text).joined(separator: sep) : text,
                                   confidence: confidence))
            }
        }
        // phrases がない場合は combinedPhrases の全文を使う
        if phrases.isEmpty {
            for c in (obj["combinedPhrases"] as? [[String: Any]]) ?? [] {
                let t = ((c["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { untimed.append((t, nil)) }
            }
        }
        // 時刻がない場合は、文字数の比で分割内に割り振る
        if !untimed.isEmpty {
            let totalChars = max(1, untimed.reduce(0) { $0 + $1.text.count })
            var cursor: Int64 = 0
            for u in untimed {
                let len = Int64(Double(chunkDurationMs) * Double(u.text.count) / Double(totalChars))
                out.append(Segment(track: track, speaker: u.speaker, startMs: offsetMs + cursor,
                                   endMs: offsetMs + cursor + len, text: u.text, confidence: nil))
                cursor += len
            }
        }
        return out.sorted { $0.startMs < $1.startMs }
    }

    /// 話者が変わるところと、GeminiTranscriptParser.groups の区切り（長さ・文の終わり・間）で分ける
    static func split(words: [Word], track: TrackID, offsetMs: Int64, sep: String, confidence: Double?) -> [Segment] {
        var runs: [ArraySlice<Word>] = []
        var begin = 0
        for i in words.indices where i > 0 && words[i].speaker != words[i - 1].speaker {
            runs.append(words[begin..<i])
            begin = i
        }
        runs.append(words[begin...])
        var out: [Segment] = []
        for run in runs {
            let timed = run.map { (startMs: $0.startMs!, endMs: $0.endMs!, text: $0.text) }
            for r in GeminiTranscriptParser.groups(timed) {
                let group = Array(run)[r]
                let text = group.map(\.text).joined(separator: sep).trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                out.append(Segment(track: track, speaker: group.first!.speaker, startMs: offsetMs + group.first!.startMs!,
                                   endMs: offsetMs + group.last!.endMs!, text: text, confidence: confidence))
            }
        }
        return out
    }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
