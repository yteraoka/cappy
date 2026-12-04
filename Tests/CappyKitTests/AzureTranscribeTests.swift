import Foundation
import Testing
@testable import CappyKit

@Suite struct AzureConfigTests {
    func parse(_ toml: String) throws -> Profile {
        try CappyConfig.parse(toml, path: URL(fileURLWithPath: "/tmp/c.toml")).profile(named: "default")
    }

    @Test func defaults() throws {
        let p = try parse("""
        [profiles.default.azure]
        endpoint = "https://myres.cognitiveservices.azure.com/"

        [profiles.default.transcribe]
        provider = "azure"
        """)
        #expect(p.transcriptionService == .azure)
        #expect(p.azureTranscribe.model == "MAI-Transcribe-2.5")
        #expect(p.azureTranscribe.chunkMinutes == 30)
        #expect(p.azureTranscribe.diarization)
        #expect(p.azureTranscribe.style == nil)
        // azure は要約に使えないため、要約は指定がなければ none
        #expect(p.summaryProvider == "none")
        #expect(!p.supportsLive)
        #expect(try p.azure?.resolvedEndpoint(profile: "default").absoluteString == "https://myres.cognitiveservices.azure.com")
    }

    @Test func transcribeSection() throws {
        let p = try parse("""
        [profiles.default.azure]
        region = "eastus"

        [profiles.default.transcribe]
        provider = "azure"
        model = "MAI-Transcribe-2"
        chunk_minutes = 60
        diarization = false
        word_timestamps = false
        max_speakers = 6
        custom_vocabulary = ["cappy", "Foundry"]
        transcribe_style = "clean"

        [profiles.default.summary]
        provider = "google"
        """)
        let t = p.azureTranscribe
        #expect(t.model == "MAI-Transcribe-2")
        #expect(t.chunkSeconds == 3600)
        #expect(!t.diarization)
        #expect(!t.wordTimestamps)
        #expect(t.maxSpeakers == 6)
        #expect(t.phrases == ["cappy", "Foundry"])
        #expect(t.style == "clean")
        #expect(p.summaryProvider == "google")
        #expect(try p.azure?.resolvedEndpoint(profile: "default").absoluteString == "https://eastus.api.cognitive.microsoft.com")

        let azure = "[profiles.default.transcribe]\nprovider = \"azure\"\n"
        #expect(throws: CappyError.self) { _ = try parse(azure + "chunk_minutes = 121") }
        #expect(throws: CappyError.self) { _ = try parse(azure + "location = \"eastus\"") }
        #expect(throws: CappyError.self) { _ = try parse(azure + "transcribe_style = \"pretty\"") }
        // Amazon Transcribe にはモデルの選択がない
        #expect(throws: CappyError.self) { _ = try parse("[profiles.default.transcribe]\nprovider = \"aws\"\nmodel = \"x\"") }
    }

    @Test func endpointResolution() throws {
        // Foundry のプロジェクトのエンドポイントを貼ってもホストだけを使う
        let foundry = AzureSettings(endpoint: "https://myres.services.ai.azure.com/api/projects/p1")
        #expect(try foundry.resolvedEndpoint(profile: "x").absoluteString == "https://myres.services.ai.azure.com")
        #expect(throws: CappyError.self) { _ = try AzureSettings(endpoint: "http://myres.cognitiveservices.azure.com").resolvedEndpoint(profile: "x") }
        #expect(throws: CappyError.self) { _ = try AzureSettings(region: "East US").resolvedEndpoint(profile: "x") }
        #expect(throws: CappyError.self) { _ = try AzureSettings().resolvedEndpoint(profile: "x") }
        // ProviderFactory もエンドポイントがなければ設定の誤りにする
        var p = Profile(name: "x")
        p.provider = "azure"
        #expect(throws: CappyError.self) { _ = try ProviderFactory.make(service: .azure, profile: p) }
    }
}

@Suite struct AzureCredentialsTests {
    let endpoint = URL(string: "https://myres.cognitiveservices.azure.com")!

    @Test func environmentKeyComesFirst() async throws {
        let runner = StubRunner { _ in CommandResult(status: 0, stdout: Data("keychain-key\n".utf8)) }
        let c = await AzureCredentials.resolve(endpoint: endpoint, variables: ["AZURE_SPEECH_KEY": "env-key"], runner: runner)
        #expect(try await c.headers() == ["Ocp-Apim-Subscription-Key": "env-key"])
        #expect(runner.calls.isEmpty)
    }

    @Test func keychainByEndpointHost() async throws {
        let runner = StubRunner { _ in CommandResult(status: 0, stdout: Data("keychain-key\n".utf8)) }
        let c = await AzureCredentials.resolve(endpoint: endpoint, variables: [:], runner: runner)
        #expect(try await c.headers() == ["Ocp-Apim-Subscription-Key": "keychain-key"])
        #expect(runner.calls == [["/usr/bin/security", "find-generic-password", "-s", "cappy-azure-speech",
                                  "-a", "myres.cognitiveservices.azure.com", "-w"]])
    }

    @Test func azureCLIWhenNoKey() async throws {
        let runner = StubRunner { args in
            if args.first == "/usr/bin/security" { return CommandResult(status: 44, stdout: Data()) }
            return CommandResult(status: 0, stdout: Data(#"{"accessToken": "entra-token", "expires_on": 4102444800, "tokenType": "Bearer"}"#.utf8))
        }
        let c = await AzureCredentials.resolve(endpoint: endpoint, variables: [:], runner: runner)
        #expect(try await c.headers() == ["Authorization": "Bearer entra-token"])
        // トークンは期限まで使い回す
        _ = try await c.headers()
        #expect(runner.calls.filter { $0.contains("get-access-token") }.count == 1)
        #expect(runner.calls.last == ["/usr/bin/env", "az", "account", "get-access-token",
                                      "--resource", "https://cognitiveservices.azure.com", "--output", "json"])
    }

    @Test func noCredentialsIsAnError() async {
        let runner = StubRunner { _ in CommandResult(status: 1, stdout: Data(), stderr: Data("Please run 'az login'".utf8)) }
        let c = AzureDefaultCredential(endpoint: endpoint, variables: [:], runner: runner)
        await #expect(throws: CappyError.self) { _ = try await c.headers() }
    }

    @Test func errorResponse() {
        let nested = AzureAPIError.from(.json(["error": ["code": "InvalidRequest", "message": "bad locale"]], status: 400))
        #expect(nested.code == "InvalidRequest")
        #expect(nested.message == "bad locale")
        #expect(!nested.isTransient)
        let flat = AzureAPIError.from(.json(["code": "429", "message": "Too many requests"], status: 429))
        #expect(flat.message == "Too many requests")
        #expect(flat.isTransient)
        #expect(AzureAPIError.from(HTTPResponse(status: 503, body: Data("oops".utf8))).message == "oops")
    }
}

@Suite struct AzureTranscriptParserTests {
    @Test func phrasesWithSpeakers() {
        let response: [String: Any] = [
            "durationMilliseconds": 10_000,
            "combinedPhrases": [["text": "こんにちは。よろしくお願いします。"]],
            "phrases": [
                ["speaker": 0, "offsetMilliseconds": 1_000, "durationMilliseconds": 1_500, "text": "こんにちは。",
                 "locale": "ja-JP", "confidence": 0],
                ["speaker": 1, "offsetMilliseconds": 3_000, "durationMilliseconds": 2_000, "text": "よろしくお願いします。",
                 "confidence": 0.9],
            ],
        ]
        let segs = AzureTranscriptParser.segments(response: response, track: .remote, offsetMs: 60_000,
                                                  chunkDurationMs: 10_000, language: "ja-JP", diarization: true)
        #expect(segs == [
            Segment(track: .remote, speaker: "0", startMs: 61_000, endMs: 62_500, text: "こんにちは。", confidence: nil),
            Segment(track: .remote, speaker: "1", startMs: 63_000, endMs: 65_000, text: "よろしくお願いします。", confidence: 0.9),
        ])
        // 話者分離をしていないトラックでは話者を付けない
        let mic = AzureTranscriptParser.segments(response: response, track: .mic, offsetMs: 0,
                                                 chunkDurationMs: 10_000, language: "ja-JP", diarization: false)
        #expect(mic.allSatisfy { $0.speaker == nil })
    }

    @Test func longPhraseIsSplitByWordsAndSpeakers() {
        // 40 秒の 1 つの発言（MAI-Transcribe は長い発言をまとめて返すことがある）
        var words: [[String: Any]] = []
        for i in 0..<20 {
            let text = i == 9 ? "end." : "w\(i)"
            words.append(["text": text, "offsetMilliseconds": i * 2_000, "durationMilliseconds": 1_500,
                          "speaker": i < 15 ? 0 : 1])
        }
        let response: [String: Any] = ["phrases": [[
            "speaker": 0, "offsetMilliseconds": 0, "durationMilliseconds": 40_000, "text": "long", "words": words,
        ]]]
        let segs = AzureTranscriptParser.segments(response: response, track: .remote, offsetMs: 0,
                                                  chunkDurationMs: 40_000, language: "en-US", diarization: true)
        #expect(segs.count == 3)
        #expect(segs[0].text.hasPrefix("w0 w1") && segs[0].text.hasSuffix("end."))
        #expect(segs[0].endMs == 19_500)
        #expect(segs[1].text == "w10 w11 w12 w13 w14")
        #expect(segs[2].speaker == "1")
        #expect(segs[2].startMs == 30_000)
        #expect(segs.allSatisfy { $0.endMs - $0.startMs <= 30_000 })
    }

    @Test func combinedPhrasesWithoutTiming() {
        let response: [String: Any] = ["combinedPhrases": [["text": "abc"]], "phrases": [[String: Any]]()]
        let segs = AzureTranscriptParser.segments(response: response, track: .remote, offsetMs: 5_000,
                                                  chunkDurationMs: 3_000, language: "en-US", diarization: true)
        #expect(segs == [Segment(track: .remote, speaker: nil, startMs: 5_000, endMs: 8_000, text: "abc", confidence: nil)])
    }
}

@Suite struct AzureTranscribeProviderTests {
    /// 送信用ファイル（16 kHz・モノラル）を作る
    func makeTrack(seconds: Double) throws -> AudioTrack {
        let dir = try TestSupport.tempDir()
        let caf = dir.appendingPathComponent("remote.caf")
        try TestSupport.writeSineCAF(caf, seconds: seconds, sampleRate: 16_000, channels: 1)
        let r = try SendFileConverter.convert(input: caf, outputBase: dir.appendingPathComponent("remote"))
        return AudioTrack(id: .remote, url: r.url, offsetMs: 0, durationMs: r.durationMs, sessionID: "sid")
    }

    static func phrase(_ text: String, at ms: Int) -> HTTPResponse {
        .json(["durationMilliseconds": 2_000, "phrases": [
            ["speaker": 1, "offsetMilliseconds": ms, "durationMilliseconds": 1_000, "text": text],
        ]])
    }

    func provider(_ stub: StubTransport, chunkMinutes: Int = 30) -> AzureTranscribeProvider {
        var s = AzureTranscribeSettings()
        s.chunkMinutes = chunkMinutes
        s.phrases = ["cappy"]
        s.style = "clean"
        return AzureTranscribeProvider(settings: s, endpoint: URL(string: "https://myres.cognitiveservices.azure.com")!,
                                       credential: AzureKeyCredential(key: "k1", source: "test"),
                                       transport: stub, retry: .none, concurrency: 1)
    }

    /// multipart の本文から definition（JSON）を取り出す
    static func definition(_ call: StubTransport.Call) -> [String: Any]? {
        call.uploadedFile.flatMap { try? Data(contentsOf: $0) }.flatMap(multipartDefinition)
    }

    @Test func requestAndResult() async throws {
        let track = try makeTrack(seconds: 2)
        let captured = CapturedRequest()
        let stub = StubTransport { call in
            if let file = call.uploadedFile, let data = try? Data(contentsOf: file) { captured.set(call, data) }
            return Self.phrase("こんにちは", at: 1_000)
        }
        let p = provider(stub)
        let job = try await p.submit(track, options: TranscriptionOptions(language: "ja-JP", diarization: true, maxSpeakers: 4))
        #expect(job.provider == "azure")
        #expect(job.info["diarization"] == "true")
        #expect(try await p.status(of: job) == .done)
        #expect(try await p.result(of: job) == [
            Segment(track: .remote, speaker: "1", startMs: 1_000, endMs: 2_000, text: "こんにちは", confidence: nil),
        ])

        let (call, body) = try #require(captured.value)
        #expect(call.method == "POST")
        #expect(call.url == "https://myres.cognitiveservices.azure.com/speechtotext/transcriptions:transcribe?api-version=2025-10-15")
        #expect(call.headers["Ocp-Apim-Subscription-Key"] == "k1")
        let contentType = try #require(call.headers["Content-Type"])
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        #expect(body.starts(with: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"audio.flac\"\r\nContent-Type: audio/flac\r\n\r\n".utf8)))
        #expect(body.suffix(boundary.count + 8) == Data("\r\n--\(boundary)--\r\n".utf8))
        // 音声ファイルがそのまま入っている
        #expect(body.range(of: try Data(contentsOf: track.url)) != nil)

        let def = try #require(captured.definition)
        #expect(def["locales"] as? [String] == ["ja-JP"])
        let enhanced = def["enhancedMode"] as? [String: Any]
        #expect(enhanced?["enabled"] as? Bool == true)
        #expect(enhanced?["model"] as? String == "MAI-Transcribe-2.5")
        let options = enhanced?["modelOptions"] as? [String: Any]
        #expect(options?["timestamps"] as? String == "word")
        #expect(options?["transcribeStyle"] as? String == "clean")
        let diarization = def["diarization"] as? [String: Any]
        #expect(diarization?["enabled"] as? Bool == true)
        #expect(diarization?["maxSpeakers"] as? Int == 4)
        #expect((def["phraseList"] as? [String: Any])?["phrases"] as? [String] == ["cappy"])

        // クラウドには何も残らない。一時ファイルも残さない
        try await p.cleanup(job)
        let dir = track.url.deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".azure-remote").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".chunks-azure-remote").path))
    }

    @Test func diarizationRejectedFallsBack() async throws {
        let track = try makeTrack(seconds: 1)
        let stub = StubTransport { call in
            if (Self.definition(call)?["diarization"] as? [String: Any])?["enabled"] as? Bool == true {
                return .json(["error": ["code": "InvalidArgument", "message": "Diarization is not supported for this model"]], status: 400)
            }
            return Self.phrase("a", at: 0)
        }
        let job = try await provider(stub).submit(track, options: TranscriptionOptions(language: "ja-JP", diarization: true))
        #expect(job.info["diarization"] == "false")
        #expect(job.info["diarization_note"] != nil)
        #expect(stub.calls.count == 2)
    }

    @Test func authErrorIsNotRetriedAsDiarization() async throws {
        let track = try makeTrack(seconds: 1)
        let stub = StubTransport { _ in .json(["error": ["code": "401", "message": "Access denied due to invalid subscription key"]], status: 401) }
        await #expect(throws: AzureAPIError.self) {
            _ = try await provider(stub).submit(track, options: TranscriptionOptions(language: "ja-JP", diarization: true))
        }
        #expect(stub.calls.count == 1)
    }

    @Test func resumesCompletedChunks() async throws {
        // 1 分ごとに分割される 61 秒の音声（2 分割）。同時に 1 つずつ送るので、2 回目の呼び出しが後半
        let track = try makeTrack(seconds: 61)
        let attempt = AttemptFlag()
        let counter = CallCounter()
        let stub = StubTransport { _ in
            let n = counter.next()
            if n == 2 && !attempt.second {
                return .json(["error": ["code": "InvalidAudio", "message": "bad audio"]], status: 400)
            }
            return Self.phrase(n == 1 ? "前半" : "後半", at: 0)
        }
        let p = provider(stub, chunkMinutes: 1)
        await #expect(throws: (any Error).self) {
            _ = try await p.submit(track, options: TranscriptionOptions(language: "ja-JP", diarization: false))
        }
        #expect(stub.calls.count == 2)
        attempt.second = true
        let job = try await p.submit(track, options: TranscriptionOptions(language: "ja-JP", diarization: false))
        // 2 回目は失敗した分割だけを送る
        #expect(stub.calls.count == 3)
        let segs = try await p.result(of: job)
        #expect(segs.map(\.text) == ["前半", "後半"])
        #expect(segs[1].startMs == 60_000)
        // 話者分離をしないトラックには話者を付けない
        #expect(segs.allSatisfy { $0.speaker == nil })
    }

    @Test func silenceWAVIsValid() throws {
        let dir = try TestSupport.tempDir()
        let url = dir.appendingPathComponent("s.wav")
        try AzureTranscribeProvider.silenceWAV(seconds: 1).write(to: url)
        #expect(SendFileConverter.durationMs(of: url) == 1_000)
    }
}

final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

/// スタブが受け取ったリクエスト（multipart の本文は送信後に消されるため、受け取った時点で読む）
final class CapturedRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: (StubTransport.Call, Data)?
    var value: (StubTransport.Call, Data)? { lock.withLock { _value } }

    func set(_ call: StubTransport.Call, _ data: Data) { lock.withLock { _value = (call, data) } }

    var definition: [String: Any]? { value.flatMap { multipartDefinition($0.1) } }
}

/// multipart の本文から definition（JSON）を取り出す
func multipartDefinition(_ data: Data) -> [String: Any]? {
    guard let start = data.range(of: Data("name=\"definition\"".utf8)),
          let body = data.range(of: Data("\r\n\r\n".utf8), in: start.upperBound..<data.endIndex),
          let end = data.range(of: Data("\r\n--".utf8), in: body.upperBound..<data.endIndex) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data[body.upperBound..<end.lowerBound])) as? [String: Any]
}
