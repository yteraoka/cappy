import Foundation

/// 設定の選択肢の 1 件
public struct ConfigChoice: Equatable, Sendable {
    /// 設定ファイルに書く値
    public var value: String
    /// 説明（表示名・リージョンなど）
    public var detail: String?

    public init(_ value: String, _ detail: String? = nil) {
        self.value = value
        self.detail = detail
    }
}

/// クラウドの API で取得する選択肢の一覧
public enum ConfigListRequest: Equatable, Sendable {
    /// ADC で見える Google Cloud のプロジェクト（Cloud Resource Manager）
    case googleProjects
    /// プロジェクトの Cloud Storage のバケット
    case gcsBuckets(project: String)
    /// Vertex AI の Gemini の文字起こしのモデル（live: リアルタイム用）
    case geminiTranscribeModels(project: String?, live: Bool)
    /// AWS のプロファイルで見える S3 のバケット
    case s3Buckets(profile: String?, region: String?)
    /// 要約に使えるモデル（SummaryModelCatalog）
    case summaryModels(Profile)
    /// OpenAI 互換の手元のサーバーにあるモデル
    case localModels(baseURL: String)

    /// 取得した一覧を使い回すためのキー
    public var key: String {
        switch self {
        case .googleProjects: return "google-projects"
        case .gcsBuckets(let p): return "gcs|\(p)"
        case .geminiTranscribeModels(let p, let live): return "gemini-transcribe|\(p ?? "")|\(live)"
        case .s3Buckets(let p, let r): return "s3|\(p ?? "")|\(r ?? "")"
        case .summaryModels(let profile): return "summary|" + SummaryModelCatalog.cacheKey(for: profile) + "|\(profile.summary.baseURL)"
        case .localModels(let url): return "local|\(url)"
        }
    }
}

/// `cappy config edit` の選択肢を API で取得する
public enum ConfigCatalog {
    public static func fetch(_ request: ConfigListRequest, transport: HTTPTransport = URLSessionTransport()) async throws -> [ConfigChoice] {
        switch request {
        case .googleProjects:
            let auth = try ApplicationDefaultCredentials.load(transport: transport)
            return try await googleProjects(auth: auth, transport: transport)
        case .gcsBuckets(let project):
            let auth = try ApplicationDefaultCredentials.load(transport: transport)
            return try await gcsBuckets(project: project, auth: auth, transport: transport)
        case .geminiTranscribeModels(let project, let live):
            let auth = try ApplicationDefaultCredentials.load(transport: transport)
            return try await geminiTranscribeModels(userProject: project, live: live, auth: auth, transport: transport)
        case .s3Buckets(let profile, let region):
            let credentials = try AWSCredentialsProvider.resolve(profile: profile, region: region, transport: transport)
            return try await s3Buckets(region: credentials.region ?? region ?? "us-east-1", credentials: credentials, transport: transport)
        case .summaryModels(let profile):
            if profile.summaryProvider == "local" {
                return try await LocalChatClient.make(baseURL: profile.summary.baseURL, transport: transport)
                    .availableModels().sorted().map { ConfigChoice($0) }
            }
            return try await SummaryModelCatalog.list(profile: profile, transport: transport).map { m in
                var detail = m.name
                if !m.verified { detail = [detail, tr("not verified", ja: "未確認")].compactMap { $0 }.joined(separator: ", ") }
                return ConfigChoice(m.id, detail)
            }
        case .localModels(let url):
            return try await LocalChatClient.make(baseURL: url, transport: transport).availableModels().sorted().map { ConfigChoice($0) }
        }
    }

    // MARK: - Google Cloud

    static func googleGET(_ url: URL, userProject: String?, auth: AccessTokenProvider, transport: HTTPTransport) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 30
        req.setValue("Bearer \(try await auth.accessToken())", forHTTPHeaderField: "Authorization")
        if let userProject, !userProject.isEmpty { req.setValue(userProject, forHTTPHeaderField: "x-goog-user-project") }
        let resp = try await transport.send(req)
        guard resp.status == 200 else { throw GoogleAPIError.from(resp) }
        return resp.body
    }

    /// 有効なプロジェクト（ID 順）
    static func googleProjects(auth: AccessTokenProvider, transport: HTTPTransport) async throws -> [ConfigChoice] {
        var result: [ConfigChoice] = []
        var token: String?
        var pages = 0
        let quota = await auth.quotaProjectID
        repeat {
            var comps = URLComponents(string: "https://cloudresourcemanager.googleapis.com/v1/projects")!
            comps.queryItems = [URLQueryItem(name: "filter", value: "lifecycleState:ACTIVE"), URLQueryItem(name: "pageSize", value: "500")]
                + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let page = try parseProjects(try await googleGET(comps.url!, userProject: quota, auth: auth, transport: transport))
            result += page.projects
            token = page.next
            pages += 1
        } while token != nil && pages < 20
        return result.sorted { $0.value < $1.value }
    }

    static func parseProjects(_ data: Data) throws -> (projects: [ConfigChoice], next: String?) {
        let obj = try jsonObject(data)
        let projects = (obj["projects"] as? [[String: Any]] ?? []).compactMap { p -> ConfigChoice? in
            guard let id = p["projectId"] as? String else { return nil }
            let name = p["name"] as? String
            return ConfigChoice(id, name == id ? nil : name)
        }
        return (projects, nonEmpty(obj["nextPageToken"]))
    }

    static func gcsBuckets(project: String, auth: AccessTokenProvider, transport: HTTPTransport) async throws -> [ConfigChoice] {
        var result: [ConfigChoice] = []
        var token: String?
        var pages = 0
        repeat {
            var comps = URLComponents(string: "https://storage.googleapis.com/storage/v1/b")!
            comps.queryItems = [URLQueryItem(name: "project", value: project), URLQueryItem(name: "maxResults", value: "1000"),
                                URLQueryItem(name: "fields", value: "items(name,location),nextPageToken")]
                + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let page = try parseGCSBuckets(try await googleGET(comps.url!, userProject: project, auth: auth, transport: transport))
            result += page.buckets
            token = page.next
            pages += 1
        } while token != nil && pages < 20
        return result.sorted { $0.value < $1.value }
    }

    static func parseGCSBuckets(_ data: Data) throws -> (buckets: [ConfigChoice], next: String?) {
        let obj = try jsonObject(data)
        let buckets = (obj["items"] as? [[String: Any]] ?? []).compactMap { b -> ConfigChoice? in
            guard let name = b["name"] as? String else { return nil }
            return ConfigChoice(name, (b["location"] as? String)?.lowercased())
        }
        return (buckets, nonEmpty(obj["nextPageToken"]))
    }

    /// Model Garden の Gemini のうち、文字起こし用のモデル（新しいものが上）
    static func geminiTranscribeModels(userProject: String?, live: Bool, auth: AccessTokenProvider,
                                       transport: HTTPTransport) async throws -> [ConfigChoice] {
        var result: [ConfigChoice] = []
        var token: String?
        var pages = 0
        repeat {
            var comps = URLComponents()
            comps.scheme = "https"
            comps.host = VertexAI.host(region: "global")
            comps.path = "/v1beta1/publishers/google/models"
            comps.queryItems = [URLQueryItem(name: "pageSize", value: "100")]
                + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let page = try parseTranscribeModels(try await googleGET(comps.url!, userProject: userProject, auth: auth, transport: transport), live: live)
            result += page.models
            token = page.next
            pages += 1
        } while token != nil && pages < 20
        var seen = Set<String>()
        return result.filter { seen.insert($0.value).inserted }
            .sorted { $0.value.compare($1.value, options: .numeric) == .orderedDescending }
    }

    static func parseTranscribeModels(_ data: Data, live: Bool) throws -> (models: [ConfigChoice], next: String?) {
        let obj = try jsonObject(data)
        let models = (obj["publisherModels"] as? [[String: Any]] ?? []).compactMap { item -> ConfigChoice? in
            guard let name = item["name"] as? String, let id = name.split(separator: "/").last.map(String.init) else { return nil }
            let m = id.lowercased()
            guard m.hasPrefix("gemini"), m.contains("transcribe"), m.contains("live") == live else { return nil }
            if let stage = item["launchStage"] as? String, ["DEPRECATED", "LAUNCH_STAGE_UNSPECIFIED"].contains(stage) { return nil }
            return ConfigChoice(id, item["displayName"] as? String)
        }
        return (models, nonEmpty(obj["nextPageToken"]))
    }

    // MARK: - AWS

    static func s3Buckets(region: String, credentials: AWSCredentialsSource, transport: HTTPTransport) async throws -> [ConfigChoice] {
        var result: [ConfigChoice] = []
        var token: String?
        var pages = 0
        repeat {
            var comps = URLComponents(string: "https://s3.\(region).amazonaws.com/")!
            comps.queryItems = [URLQueryItem(name: "max-buckets", value: "1000")]
                + (token.map { [URLQueryItem(name: "continuation-token", value: $0)] } ?? [])
            var req = URLRequest(url: comps.url!)
            req.httpMethod = "GET"
            req.timeoutInterval = 30
            SigV4Signer(credentials: try await credentials.credentials(), region: region, service: "s3").sign(&req)
            let resp = try await transport.send(req)
            guard resp.status == 200 else { throw AWSAPIError.from(resp) }
            let page = parseS3Buckets(resp.body)
            result += page.buckets
            token = page.next
            pages += 1
        } while token != nil && pages < 20
        return result.sorted { $0.value < $1.value }
    }

    /// ListBuckets の応答（XML）
    static func parseS3Buckets(_ data: Data) -> (buckets: [ConfigChoice], next: String?) {
        final class Delegate: NSObject, XMLParserDelegate {
            var buckets: [ConfigChoice] = []
            var next: String?
            var name: String?
            var region: String?
            var text = ""
            var inBucket = false
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                        attributes: [String: String] = [:]) {
                text = ""
                if name == "Bucket" {
                    inBucket = true
                    self.name = nil
                    region = nil
                }
            }
            func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                switch name {
                case "Name" where inBucket: self.name = value
                case "BucketRegion" where inBucket: region = value.isEmpty ? nil : value
                case "Bucket":
                    if let n = self.name { buckets.append(ConfigChoice(n, region)) }
                    inBucket = false
                case "ContinuationToken" where !inBucket: next = value.isEmpty ? nil : value
                default: break
                }
            }
        }
        let d = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = d
        _ = parser.parse()
        return (d.buckets, d.next)
    }

    // MARK: - 共通

    static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CappyError.transcription(tr("Invalid list response", ja: "一覧の応答が不正です"))
        }
        return obj
    }

    static func nonEmpty(_ v: Any?) -> String? {
        (v as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// クラウドに問い合わせずに出せる選択肢
public enum ConfigPresets {
    public static let languages: [ConfigChoice] = [
        ConfigChoice("ja-JP", "日本語"), ConfigChoice("en-US", "English (US)"), ConfigChoice("en-GB", "English (UK)"),
        ConfigChoice("zh-CN", "中文（简体）"), ConfigChoice("zh-TW", "中文（繁體）"), ConfigChoice("ko-KR", "한국어"),
        ConfigChoice("fr-FR", "Français"), ConfigChoice("de-DE", "Deutsch"), ConfigChoice("es-ES", "Español"),
    ]

    public static var transcribeProviders: [ConfigChoice] {
        [
            ConfigChoice("google", tr("Google Cloud (Gemini on Vertex AI, or Speech-to-Text)", ja: "Google Cloud（Vertex AI の Gemini、または Speech-to-Text）")),
            ConfigChoice("aws", tr("AWS (Amazon Transcribe)", ja: "AWS（Amazon Transcribe）")),
            ConfigChoice("azure", tr("Azure (MAI-Transcribe on Azure Speech)", ja: "Azure（Azure Speech の MAI-Transcribe）")),
            ConfigChoice("local", tr("This Mac (WhisperKit or Apple SpeechTranscriber)", ja: "この Mac（WhisperKit または Apple の SpeechTranscriber）")),
            ConfigChoice("none", tr("None: record only", ja: "使わない: 録音だけ行う")),
        ]
    }

    public static var summaryProviders: [ConfigChoice] {
        [
            ConfigChoice("google", tr("Google Cloud (Claude / Gemini on Vertex AI)", ja: "Google Cloud（Vertex AI の Claude / Gemini）")),
            ConfigChoice("aws", tr("AWS (Claude and other models on Amazon Bedrock)", ja: "AWS（Amazon Bedrock の Claude など）")),
            ConfigChoice("local", tr("A local LLM server (Ollama, LM Studio, ...)", ja: "手元の LLM サーバー（Ollama・LM Studio など）")),
            ConfigChoice("none", tr("No summary", ja: "要約しない")),
        ]
    }

    /// Speech-to-Text v2 のモデル
    public static var speechModels: [ConfigChoice] {
        [
            ConfigChoice("chirp_3", "Speech-to-Text v2 Chirp 3"),
            ConfigChoice("chirp_2", "Speech-to-Text v2 Chirp 2"),
            ConfigChoice("long", "Speech-to-Text v2 long"),
            ConfigChoice("telephony", "Speech-to-Text v2 telephony"),
        ]
    }

    public static var geminiLocations: [ConfigChoice] {
        [
            ConfigChoice("global", tr("lowest latency and price", ja: "遅延・料金とも最も小さい")),
            ConfigChoice("us", tr("processed in the US only", ja: "米国内だけで処理")),
            ConfigChoice("eu", tr("processed in the EU only", ja: "EU 内だけで処理")),
        ]
    }

    public static let speechLocations: [ConfigChoice] = [
        ConfigChoice("us"), ConfigChoice("eu"), ConfigChoice("asia-northeast1"), ConfigChoice("asia-southeast1"),
        ConfigChoice("europe-west4"), ConfigChoice("us-central1"),
    ]

    public static var vertexSummaryRegions: [ConfigChoice] {
        [
            ConfigChoice("global", tr("processed anywhere", ja: "処理する場所を限定しない")),
            ConfigChoice("us", tr("processed in the US only, about 10% more expensive", ja: "米国内だけで処理。約 10% 高い")),
            ConfigChoice("eu", tr("processed in the EU only, about 10% more expensive", ja: "EU 内だけで処理。約 10% 高い")),
        ]
    }

    public static var bedrockScopes: [ConfigChoice] {
        [
            ConfigChoice("global", tr("global cross-Region inference", ja: "グローバルのクロスリージョン推論")),
            ConfigChoice("jp", tr("Japan", ja: "日本")), ConfigChoice("us", tr("United States", ja: "米国")),
            ConfigChoice("eu", "EU"), ConfigChoice("au", tr("Australia", ja: "オーストラリア")),
            ConfigChoice("apac", tr("Asia Pacific", ja: "アジアパシフィック")), ConfigChoice("ca", tr("Canada", ja: "カナダ")),
            ConfigChoice("us-gov", "AWS GovCloud (US)"),
        ]
    }

    public static let awsRegions: [ConfigChoice] = [
        "ap-northeast-1", "ap-northeast-3", "ap-northeast-2", "ap-southeast-1", "ap-southeast-2", "ap-south-1",
        "us-east-1", "us-east-2", "us-west-2", "ca-central-1", "eu-west-1", "eu-west-2", "eu-central-1", "sa-east-1",
    ].map { ConfigChoice($0) }

    public static let azureModels: [ConfigChoice] = [
        ConfigChoice(AzureTranscribeSettings.defaultModel), ConfigChoice("MAI-Transcribe-2"),
    ]

    public static var localEngines: [ConfigChoice] {
        var list = [ConfigChoice(LocalTranscribeSettings.LocalEngine.whisperKit.rawValue,
                                 tr("WhisperKit (the model, about 1-3 GB, is downloaded the first time)", ja: "WhisperKit（初回に約 1〜3 GB のモデルをダウンロード）"))]
        if AppleSpeechRecognizer.isSupported {
            list.append(ConfigChoice(LocalTranscribeSettings.LocalEngine.apple.rawValue,
                                     tr("Apple SpeechTranscriber (built into macOS 26)", ja: "Apple の SpeechTranscriber（macOS 26 に内蔵）")))
        }
        return list
    }

    public static let localServers: [ConfigChoice] = [
        ConfigChoice(SummarySettings.defaultLocalBaseURL, "Ollama"),
        ConfigChoice("http://localhost:1234/v1", "LM Studio"),
        ConfigChoice("http://localhost:8080/v1", "llama.cpp server"),
    ]
}
