import Foundation

/// `cappy config edit` で書き換える設定のキー（[profiles.<name>] からの相対位置）
public enum ConfigKey: String, CaseIterable, Sendable {
    // 並びは書き込む順（新しいプロファイルでは [profiles.<name>] が先に来るように）
    case language, outputDir
    case googleProject, googleBucket
    case awsProfile, awsRegion, awsBucket
    case azureEndpoint
    case transcribeProvider, transcribeModel, transcribeLocation, transcribeLiveModel
    case summaryProvider, summaryModel, summaryRegion, summaryBaseURL, summaryAuto

    public var section: [String] {
        switch self {
        case .language, .outputDir: return []
        case .googleProject, .googleBucket: return ["google"]
        case .awsProfile, .awsRegion, .awsBucket: return ["aws"]
        case .azureEndpoint: return ["azure"]
        case .transcribeProvider, .transcribeModel, .transcribeLocation, .transcribeLiveModel: return ["transcribe"]
        case .summaryProvider, .summaryModel, .summaryRegion, .summaryBaseURL, .summaryAuto: return ["summary"]
        }
    }

    public var key: String {
        switch self {
        case .language: return "language"
        case .outputDir: return "output_dir"
        case .googleProject: return "project_id"
        case .googleBucket, .awsBucket: return "bucket"
        case .awsProfile: return "profile"
        case .awsRegion: return "region"
        case .azureEndpoint: return "endpoint"
        case .transcribeProvider, .summaryProvider: return "provider"
        case .transcribeModel, .summaryModel: return "model"
        case .transcribeLocation: return "location"
        case .transcribeLiveModel: return "live_model"
        case .summaryRegion: return "region"
        case .summaryBaseURL: return "base_url"
        case .summaryAuto: return "auto"
        }
    }

    /// 設定ファイルでの書き方（profiles.<name>.transcribe.model など）
    public func path(profile: String) -> String {
        (["profiles", profile] + section + [key]).joined(separator: ".")
    }
}

/// 編集中の 1 プロファイル分の設定。設定ファイルに書いてあるキーだけを持ち、書いていないキーは既定値になる
public struct ProfileDraft: Equatable, Sendable {
    public var name: String
    public private(set) var values: [ConfigKey: TOMLValue]
    /// 読み込んだときの値（変わったキーだけを書き換える）
    public private(set) var original: [ConfigKey: TOMLValue]
    /// 設定ファイルにまだないプロファイルか
    public let isNew: Bool

    /// 設定ファイルの [profiles.<name>] の内容から作る（nil なら新しいプロファイル）
    public init(name: String, table: [String: TOMLValue]?) {
        self.name = name
        isNew = table == nil
        var v: [ConfigKey: TOMLValue] = [:]
        if let table {
            for k in ConfigKey.allCases {
                var t: TOMLValue? = .table(table)
                for s in k.section { t = t?[s] }
                if let value = t?[k.key] { v[k] = value }
            }
        }
        values = v
        original = isNew ? [:] : v
    }

    /// 新しいプロファイルの初期値（見つかった gcloud のプロジェクトなど）
    public static func newProfile(name: String, environment env: SetupEnvironment) -> ProfileDraft {
        var d = ProfileDraft(name: name, table: nil)
        d[.language] = L10n.current == .ja ? "ja-JP" : "en-US"
        d[.outputDir] = "~/Recordings/cappy"
        d[.transcribeProvider] = "google"
        d[.transcribeModel] = GeminiSettings().model
        d[.transcribeLocation] = "global"
        if let p = env.gcloudProject { d[.googleProject] = p }
        d.setBool(.summaryAuto, true)
        return d
    }

    public subscript(key: ConfigKey) -> String? {
        get { values[key]?.string }
        set { values[key] = newValue.flatMap { $0.isEmpty ? nil : .string($0) } }
    }

    public func bool(_ key: ConfigKey) -> Bool? { values[key]?.bool }

    public mutating func setBool(_ key: ConfigKey, _ value: Bool?) {
        values[key] = value.map(TOMLValue.bool)
    }

    /// 文字列でも真偽値でもない値（手で書いた整数など）は、そのまま表示する
    public func display(_ key: ConfigKey) -> String? {
        switch values[key] {
        case .string(let s)?: return s
        case .bool(let b)?: return b ? "true" : "false"
        case .integer(let i)?: return String(i)
        case .float(let d)?: return String(d)
        case nil: return nil
        default: return "…"
        }
    }

    public var isModified: Bool { isNew || values != original }

    /// 変わったキー
    public var changedKeys: [ConfigKey] {
        ConfigKey.allCases.filter { isNew ? values[$0] != nil : values[$0] != original[$0] }
    }

    // MARK: - 実際に使う値

    /// 文字起こしのクラウド（書いていなければ google）
    public var provider: String { self[.transcribeProvider] ?? "google" }

    public var transcriptionService: TranscriptionService {
        Profile.transcriptionService(provider: provider, model: self[.transcribeModel])
    }

    /// 要約のクラウド（書いていなければ文字起こしと同じ。azure は要約に対応しないので none）
    public var summaryProvider: String {
        self[.summaryProvider] ?? (provider == "azure" ? "none" : provider)
    }

    public var usesGoogleCloud: Bool { provider == "google" || (provider != "none" && summaryProvider == "google") }
    public var usesAWS: Bool { provider == "aws" || (provider != "none" && summaryProvider == "aws") }

    // MARK: - 値の組み合わせの整理

    /// 文字起こしのクラウドを変えた。前のクラウドにしかないキーを消し、新しいクラウドの既定を入れる
    public mutating func changeProvider(to new: String) {
        guard new != provider else { return }
        self[.transcribeProvider] = new
        values[.transcribeModel] = nil
        values[.transcribeLocation] = nil
        values[.transcribeLiveModel] = nil
        switch new {
        case "google":
            self[.transcribeModel] = GeminiSettings().model
            self[.transcribeLocation] = "global"
        case "local":
            self[.transcribeModel] = LocalTranscribeSettings.LocalEngine.whisperKit.rawValue
        default:
            break
        }
        // 要約を書いていなかった場合は、要約のクラウドも変わる。要約のモデルなどは前のクラウドのものなので消す
        if self[.summaryProvider] == nil { clearSummaryModel() }
    }

    /// 文字起こしのモデルを変えた。Gemini と Speech-to-Text でロケーションの意味が違うので、変わったら既定に戻す
    public mutating func changeTranscribeModel(to model: String?) {
        let before = transcriptionService
        self[.transcribeModel] = model
        if provider == "google", transcriptionService != before {
            self[.transcribeLocation] = transcriptionService == .gemini ? "global" : "us"
            if transcriptionService != .gemini { values[.transcribeLiveModel] = nil }
        }
    }

    /// 要約のクラウドを変えた（nil なら文字起こしと同じ）
    public mutating func changeSummaryProvider(to new: String?) {
        let before = summaryProvider
        self[.summaryProvider] = new
        guard summaryProvider != before else { return }
        clearSummaryModel()
        if summaryProvider == "none" { values[.summaryAuto] = nil }
    }

    private mutating func clearSummaryModel() {
        values[.summaryModel] = nil
        values[.summaryRegion] = nil
        values[.summaryBaseURL] = nil
    }

    // MARK: - 書き出し

    /// 変わったキーを設定ファイルのテキスト（なければ nil）に書き込む。
    /// 書き込んだ後に読み直して、意図した値になっているか、設定として読み込めるかを確かめる
    public func apply(to existing: String?) throws -> String {
        let base = existing.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        var editor = ConfigFileEditor(text: base ?? SetupConfigFile.newFileHeader())
        let section = ["profiles", name]
        for k in changedKeys {
            editor.set(section + k.section, k.key, values[k].map(Self.render))
        }
        // 新しいプロファイルで何も書かなかった場合も、プロファイルとして残す
        if isNew && changedKeys.isEmpty { editor.set(section, "language", Self.render(.string(Profile(name: name).language))) }
        let text = editor.text
        let mismatched: [String]
        do {
            mismatched = try ConfigFileEditor.verify(text, expected: changedKeys.map { (section + $0.section, $0.key, values[$0]) })
        } catch {
            throw CappyError.usage(tr("Cannot update the config file: \(error)", ja: "設定ファイルを更新できません: \(error)"))
        }
        guard mismatched.isEmpty else {
            throw CappyError.usage(
                tr("Cannot update \(mismatched.joined(separator: ", ")) automatically (written as a dotted key?)",
                   ja: "\(mismatched.joined(separator: ", ")) を自動では書き換えられません（ドット区切りのキーで書いていませんか）"),
                hint: tr("Edit the config file by hand, or write it as a [section]", ja: "設定ファイルを直接編集するか、[節] の形で書いてください"))
        }
        // 設定として読み込めるか（provider と合わないキーなど）
        _ = try CappyConfig.parse(text, path: CappyConfig.defaultPath).profile(named: name)
        return text
    }

    /// 今の内容だけで作った Profile（モデルの一覧の取得などに使う）。読み込めなければ nil
    public func profile() -> Profile? {
        var editor = ConfigFileEditor(text: "")
        for k in ConfigKey.allCases {
            if let v = values[k] { editor.set(["profiles", name] + k.section, k.key, Self.render(v)) }
        }
        return try? CappyConfig.parse(editor.text, path: CappyConfig.defaultPath).profile(named: name)
    }

    static func render(_ v: TOMLValue) -> String {
        switch v {
        case .string(let s): return ConfigFileEditor.string(s)
        case .bool(let b): return ConfigFileEditor.bool(b)
        case .integer(let i): return String(i)
        case .float(let d): return String(d)
        case .array(let a): return "[" + a.map(render).joined(separator: ", ") + "]"
        case .table: return "{}"
        }
    }
}
