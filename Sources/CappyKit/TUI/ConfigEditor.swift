import Foundation

/// `cappy config edit` の画面の状態。キー入力を受けて、一覧の取得や保存を呼び出し側に頼む（Action）。
///
/// 1 枚目はプロファイルの一覧、2 枚目はプロファイルの設定の一覧（フォーム）。
/// クラウドを選ぶと、そのクラウドで使えるモデル・プロジェクト・バケットなどを API で取得して、一覧から選べるようにする。
/// 一覧にない値は「直接入力…」で入力できる。
public struct ConfigEditor: Sendable {
    public typealias Line = RecordLauncher.Line

    /// フォームの項目
    public enum Field: Equatable, Sendable {
        case language, outputDir
        case provider, googleProject, googleBucket, transcribeModel, transcribeLocation, liveModel
        case awsProfile, awsRegion, awsBucket
        case azureEndpoint
        case summaryProvider, summaryModel, summaryRegion, summaryBaseURL, summaryAuto
    }

    /// フォームの行
    public enum Row: Equatable, Sendable {
        case heading(String)
        case info(String)
        case field(Field)
        case save, cancel

        var selectable: Bool {
            switch self {
            case .heading, .info: return false
            default: return true
            }
        }
    }

    /// API で取得する一覧の状況（ConfigListRequest.key ごと）
    public enum ListState: Equatable, Sendable {
        case loading
        case loaded([ConfigChoice])
        case failed(String)
    }

    public enum Action: Equatable, Sendable {
        /// 終了する
        case quit
        /// 一覧を取得する（終わったら setList を呼ぶ）
        case load(ConfigListRequest)
        /// 設定ファイルに text を書き込む（終わったら didSave / didFailSave を呼ぶ）
        case save(text: String)
    }

    /// 選択肢のリストの 1 行
    public struct Option: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// 値を選ぶ（value が nil なら設定を消して既定値に戻す）
            case value
            /// 直接入力する
            case manual
            /// 取得中・取得の失敗などのお知らせ（選べない）
            case status
        }
        public var value: String?
        public var label: String
        public var kind: Kind
    }

    enum Screen: Equatable, Sendable { case profiles, form }

    struct Picker: Equatable, Sendable {
        var field: Field
        var index: Int
        /// 入力した文字で絞り込む
        var filter = ""
    }

    enum EditTarget: Equatable, Sendable {
        case field(Field)
        case newProfile
    }

    struct TextEdit: Equatable, Sendable {
        var target: EditTarget
        var text: String
        var error: String?
    }

    enum ConfirmKind: Equatable, Sendable {
        /// 変更を捨ててプロファイルの一覧に戻る
        case discard
        /// プロファイルを削除する
        case delete(String)
    }

    struct Confirm: Equatable, Sendable {
        var kind: ConfirmKind
        var message: String
        /// 0: はい、1: いいえ
        var index = 1
    }

    public struct Notice: Equatable, Sendable {
        public var text: String
        public var isError: Bool
    }

    /// 設定ファイルの今の内容（なければ nil）
    public private(set) var text: String?
    public let path: String
    public let environment: SetupEnvironment
    public private(set) var notice: Notice?
    private(set) var screen = Screen.profiles
    public private(set) var profileNames: [String] = []
    private(set) var profileCursor = 0
    public private(set) var draft: ProfileDraft?
    private(set) var formCursor = 0
    private(set) var picker: Picker?
    private(set) var editing: TextEdit?
    private(set) var confirm: Confirm?
    public private(set) var lists: [String: ListState] = [:]
    /// この画面で保存したプロファイル（終了後の案内に使う）
    public private(set) var savedProfiles: [ProfileDraft] = []
    /// 保存を頼んでいる間の内容
    private var pendingSave: (text: String, draft: ProfileDraft?, deleted: String?)?

    /// - Parameters:
    ///   - text: 設定ファイルの内容（なければ nil）。読み込めることは呼び出し側で確かめておく
    ///   - initialProfile: 最初に開くプロファイル（なければ新しく作る）
    public init(text: String?, path: String, environment: SetupEnvironment, initialProfile: String? = nil) {
        self.text = text
        self.path = path
        self.environment = environment
        profileNames = Self.profileNames(in: text)
        if let name = initialProfile {
            if profileNames.contains(name) {
                profileCursor = profileNames.firstIndex(of: name) ?? 0
                openProfile(name)
            } else {
                openNewProfile(name)
            }
        } else if profileNames.isEmpty {
            // 初めて使うときは default を作るところから始める
            openNewProfile("default")
        }
    }

    // MARK: - 設定ファイル

    /// プロファイルの名前（default が先頭、ほかは名前順）
    static func profileNames(in text: String?) -> [String] {
        guard let text, let doc = try? TOML.parse(text) else { return [] }
        return (doc["profiles"]?.table?.keys.map { $0 } ?? []).sorted { a, b in
            if (a == "default") != (b == "default") { return a == "default" }
            return a < b
        }
    }

    static func profileTable(_ name: String, in text: String?) -> [String: TOMLValue]? {
        guard let text, let doc = try? TOML.parse(text) else { return nil }
        return doc["profiles"]?[name]?.table
    }

    private mutating func openProfile(_ name: String) {
        draft = ProfileDraft(name: name, table: Self.profileTable(name, in: text) ?? [:])
        startForm()
    }

    private mutating func openNewProfile(_ name: String) {
        draft = ProfileDraft.newProfile(name: name, environment: environment)
        startForm()
    }

    private mutating func startForm() {
        screen = .form
        picker = nil
        editing = nil
        confirm = nil
        formCursor = rows.firstIndex(where: \.selectable) ?? 0
    }

    // MARK: - 呼び出し側から

    /// 取得した一覧（または失敗の理由）を入れる
    public mutating func setList(key: String, _ result: Result<[ConfigChoice], Error>) {
        switch result {
        case .success(let list): lists[key] = .loaded(list)
        case .failure(let e): lists[key] = .failed(RecordLauncher.describeModelError(e))
        }
        if var p = picker {
            p.index = min(p.index, max(0, filteredOptions(p).count - 1))
            picker = p
        }
    }

    /// 保存できた
    public mutating func didSave(backup: String?) {
        guard let pending = pendingSave else { return }
        pendingSave = nil
        text = pending.text
        profileNames = Self.profileNames(in: text)
        let where_ = backup.map { tr(" (the previous file is \($0))", ja: "（元のファイルは \($0)）") } ?? ""
        if let deleted = pending.deleted {
            savedProfiles.removeAll { $0.name == deleted }
            notice = Notice(text: tr("Deleted profile \(deleted)\(where_)", ja: "プロファイル \(deleted) を削除しました\(where_)"), isError: false)
            profileCursor = min(profileCursor, max(0, profileNames.count))
        } else if let d = pending.draft {
            savedProfiles.removeAll { $0.name == d.name }
            savedProfiles.append(d)
            notice = Notice(text: tr("Saved profile \(d.name) to \(path)\(where_)", ja: "プロファイル \(d.name) を \(path) に保存しました\(where_)"), isError: false)
            profileCursor = profileNames.firstIndex(of: d.name) ?? 0
        }
        draft = nil
        screen = .profiles
        picker = nil
        editing = nil
        confirm = nil
    }

    public mutating func didFailSave(_ message: String) {
        pendingSave = nil
        notice = Notice(text: message, isError: true)
    }

    /// 今いる行の一覧をまだ取得していなければ、取得を始める（取得中にする）
    public mutating func pendingLoad() -> ConfigListRequest? {
        guard screen == .form, confirm == nil, editing == nil else { return nil }
        let field: Field
        if let p = picker {
            field = p.field
        } else if case .field(let f)? = currentRow {
            field = f
        } else {
            return nil
        }
        guard let request = listRequest(for: field), lists[request.key] == nil else { return nil }
        lists[request.key] = .loading
        return request
    }

    // MARK: - キー

    public mutating func handle(_ key: TUIKey) -> Action? {
        if key == .interrupt { return .quit }
        if confirm != nil { return handleConfirm(key) }
        if editing != nil { return handleEditing(key) }
        switch screen {
        case .profiles: return handleProfiles(key)
        case .form: return picker != nil ? handlePicker(key) : handleForm(key)
        }
    }

    private mutating func handleProfiles(_ key: TUIKey) -> Action? {
        let count = profileNames.count + 1 // 最後は「新しいプロファイル」
        switch key {
        case .escape, .char("q"), .char("Q"):
            return .quit
        case .up, .char("k"), .backTab:
            profileCursor = max(0, profileCursor - 1)
        case .down, .char("j"), .tab:
            profileCursor = min(count - 1, profileCursor + 1)
        case .home, .pageUp:
            profileCursor = 0
        case .end, .pageDown:
            profileCursor = count - 1
        case .enter:
            notice = nil
            if profileCursor < profileNames.count {
                openProfile(profileNames[profileCursor])
            } else {
                beginNewProfile()
            }
        case .char("n"), .char("N"), .char("+"):
            notice = nil
            beginNewProfile()
        case .char("d"), .char("D"), .backspace:
            guard profileCursor < profileNames.count else { return nil }
            let name = profileNames[profileCursor]
            confirm = Confirm(kind: .delete(name), message: tr("Delete profile \(name)?", ja: "プロファイル \(name) を削除しますか？"))
        default:
            break
        }
        return nil
    }

    private mutating func beginNewProfile() {
        let suggestion = profileNames.contains("default") ? "" : "default"
        editing = TextEdit(target: .newProfile, text: suggestion)
    }

    private mutating func handleForm(_ key: TUIKey) -> Action? {
        switch key {
        case .escape, .char("q"), .char("Q"):
            return leaveForm()
        case .up, .char("k"), .backTab:
            moveCursor(-1)
        case .down, .char("j"), .tab:
            moveCursor(1)
        case .home, .pageUp:
            formCursor = rows.firstIndex(where: \.selectable) ?? 0
        case .end, .pageDown:
            formCursor = rows.lastIndex(where: \.selectable) ?? 0
        case .left:
            if case .field(let f)? = currentRow { cycle(f, by: -1) }
        case .right, .char(" "):
            if case .field(let f)? = currentRow { cycle(f, by: 1) }
        case .char("s"), .char("S"):
            return save()
        case .enter:
            switch currentRow {
            case .field(let f)?: activate(f)
            case .save?: return save()
            case .cancel?: return leaveForm()
            default: break
            }
        default:
            break
        }
        return nil
    }

    private mutating func leaveForm() -> Action? {
        if draft?.isModified == true {
            confirm = Confirm(kind: .discard, message: tr("Discard the changes?", ja: "変更を破棄しますか？"))
            return nil
        }
        backToProfiles()
        return profileNames.isEmpty ? .quit : nil
    }

    private mutating func backToProfiles() {
        draft = nil
        screen = .profiles
        picker = nil
        editing = nil
        confirm = nil
    }

    private mutating func moveCursor(_ delta: Int) {
        let r = rows
        var i = formCursor + delta
        while r.indices.contains(i) {
            if r[i].selectable {
                formCursor = i
                return
            }
            i += delta
        }
    }

    /// 項目で Enter を押した
    private mutating func activate(_ field: Field) {
        notice = nil
        switch kind(of: field) {
        case .toggle:
            cycle(field, by: 1)
        case .text:
            editing = TextEdit(target: .field(field), text: value(of: field) ?? "")
        case .choice:
            // 取得に失敗していたら、開き直したときに取り直す
            if let r = listRequest(for: field), case .failed? = lists[r.key] { lists[r.key] = nil }
            let options = self.options(for: field)
            let current = options.firstIndex { $0.kind == .value && $0.value == value(of: field) }
            picker = Picker(field: field, index: current ?? options.firstIndex { $0.kind != .status } ?? 0)
        }
    }

    /// ←→ で値を切り替える（真偽値は反転、選択肢は前後の値。端で反対側に回る）
    private mutating func cycle(_ field: Field, by delta: Int) {
        if kind(of: field) == .toggle {
            set(field, (boolValue(of: field) ? "false" : "true"))
            return
        }
        guard kind(of: field) == .choice else { return }
        let values = options(for: field).filter { $0.kind == .value }
        guard values.count > 1 else { return }
        let current = values.firstIndex { $0.value == value(of: field) } ?? -1
        let next = ((current + delta) % values.count + values.count) % values.count
        set(field, values[next].value)
    }

    private mutating func handlePicker(_ key: TUIKey) -> Action? {
        guard var p = picker else { return nil }
        let options = filteredOptions(p)
        switch key {
        case .up, .backTab:
            p.index = max(0, p.index - 1)
        case .down, .tab:
            p.index = min(max(0, options.count - 1), p.index + 1)
        case .home, .pageUp:
            p.index = 0
        case .end, .pageDown:
            p.index = max(0, options.count - 1)
        case .escape:
            picker = nil
            return nil
        case .enter:
            guard options.indices.contains(p.index) else { return nil }
            let o = options[p.index]
            switch o.kind {
            case .status: return nil
            case .manual:
                picker = nil
                editing = TextEdit(target: .field(p.field), text: p.filter.isEmpty ? (value(of: p.field) ?? "") : p.filter)
                return nil
            case .value:
                picker = nil
                set(p.field, o.value)
                return nil
            }
        case .backspace:
            if !p.filter.isEmpty { p.filter.removeLast() }
            p.index = 0
        case .clearLine:
            p.filter = ""
            p.index = 0
        case .char(let c):
            if DisplayWidth.of(p.filter) < 40 { p.filter += c }
            // 絞り込んだら、一致した最初の値の行を選ぶ（未設定の行は飛ばす）
            let filtered = filteredOptions(p)
            p.index = filtered.firstIndex { $0.kind == .value && $0.value != nil } ?? filtered.firstIndex { $0.kind != .status } ?? 0
        default:
            break
        }
        picker = p
        return nil
    }

    private mutating func handleEditing(_ key: TUIKey) -> Action? {
        guard var e = editing else { return nil }
        switch key {
        case .escape:
            editing = nil
            return nil
        case .enter:
            let value = e.text.trimmingCharacters(in: .whitespaces)
            switch e.target {
            case .newProfile:
                if let problem = ConfigValidation.profileName(value) {
                    e.error = problem
                } else if profileNames.contains(value) {
                    e.error = tr("Profile \(value) already exists", ja: "プロファイル \(value) はすでにあります")
                } else {
                    editing = nil
                    openNewProfile(value)
                    return nil
                }
            case .field(let f):
                let v = normalize(f, value)
                if v.isEmpty {
                    if allowsUnset(f) {
                        editing = nil
                        set(f, nil)
                        return nil
                    }
                    e.error = tr("Please enter a value", ja: "入力してください")
                } else if let problem = validate(f, v) {
                    e.error = problem
                } else {
                    editing = nil
                    set(f, v)
                    return nil
                }
            }
        case .backspace:
            if !e.text.isEmpty { e.text.removeLast() }
            e.error = nil
        case .clearLine:
            e.text = ""
            e.error = nil
        case .char(let c):
            if DisplayWidth.of(e.text) < 200 { e.text += c }
            e.error = nil
        default:
            break
        }
        editing = e
        return nil
    }

    private mutating func handleConfirm(_ key: TUIKey) -> Action? {
        guard var c = confirm else { return nil }
        var answer: Bool?
        switch key {
        case .up, .left, .backTab: c.index = 0
        case .down, .right, .tab: c.index = 1
        case .char("y"), .char("Y"): answer = true
        case .char("n"), .char("N"), .escape, .char("q"): answer = false
        case .enter: answer = c.index == 0
        default: break
        }
        guard let answer else {
            confirm = c
            return nil
        }
        confirm = nil
        guard answer else { return nil }
        switch c.kind {
        case .discard:
            backToProfiles()
            return profileNames.isEmpty ? .quit : nil
        case .delete(let name):
            let newText = SetupConfigFile.removingProfile(name, from: text ?? "")
            do {
                _ = try CappyConfig.parse(newText, path: URL(fileURLWithPath: path))
            } catch {
                notice = Notice(text: RecordLauncher.describeModelError(error), isError: true)
                return nil
            }
            pendingSave = (newText, nil, name)
            return .save(text: newText)
        }
    }

    private mutating func save() -> Action? {
        guard let d = draft else { return nil }
        guard d.isModified else {
            backToProfiles()
            notice = Notice(text: tr("No changes", ja: "変更はありません"), isError: false)
            return nil
        }
        do {
            let newText = try d.apply(to: text)
            pendingSave = (newText, d, nil)
            return .save(text: newText)
        } catch let e as CappyError {
            notice = Notice(text: e.message + (e.hint.map { "  " + $0 } ?? ""), isError: true)
        } catch {
            notice = Notice(text: "\(error)", isError: true)
        }
        return nil
    }

    // MARK: - 項目と値

    enum FieldKind: Equatable { case choice, text, toggle }

    func kind(of field: Field) -> FieldKind {
        switch field {
        case .outputDir, .azureEndpoint: return .text
        case .summaryAuto: return .toggle
        default: return .choice
        }
    }

    func configKey(_ field: Field) -> ConfigKey {
        switch field {
        case .language: return .language
        case .outputDir: return .outputDir
        case .provider: return .transcribeProvider
        case .googleProject: return .googleProject
        case .googleBucket: return .googleBucket
        case .transcribeModel: return .transcribeModel
        case .transcribeLocation: return .transcribeLocation
        case .liveModel: return .transcribeLiveModel
        case .awsProfile: return .awsProfile
        case .awsRegion: return .awsRegion
        case .awsBucket: return .awsBucket
        case .azureEndpoint: return .azureEndpoint
        case .summaryProvider: return .summaryProvider
        case .summaryModel: return .summaryModel
        case .summaryRegion: return .summaryRegion
        case .summaryBaseURL: return .summaryBaseURL
        case .summaryAuto: return .summaryAuto
        }
    }

    func value(of field: Field) -> String? {
        draft?.display(configKey(field))
    }

    func boolValue(of field: Field) -> Bool {
        draft?.bool(configKey(field)) ?? false
    }

    private mutating func set(_ field: Field, _ value: String?) {
        guard var d = draft else { return }
        switch field {
        case .provider:
            if let v = value { d.changeProvider(to: v) }
        case .transcribeModel:
            d.changeTranscribeModel(to: value)
        case .summaryProvider:
            d.changeSummaryProvider(to: value)
        case .summaryAuto:
            d.setBool(.summaryAuto, value.map { $0 == "true" })
        default:
            d[configKey(field)] = value
        }
        draft = d
        // 行が増減してもカーソルが同じ項目に留まるようにする
        if let i = rows.firstIndex(of: .field(field)) { formCursor = i }
        formCursor = min(formCursor, max(0, rows.count - 1))
        if !(rows.indices.contains(formCursor) && rows[formCursor].selectable) { moveCursor(1) }
    }

    func label(of field: Field) -> String {
        switch field {
        case .language: return tr("Meeting language", ja: "会議の言語")
        case .outputDir: return tr("Save recordings in", ja: "録音の保存先")
        case .provider: return tr("Service", ja: "サービス")
        case .googleProject: return tr("Google Cloud project", ja: "Google Cloud プロジェクト")
        case .googleBucket: return tr("Cloud Storage bucket", ja: "Cloud Storage バケット")
        case .transcribeModel: return draft?.provider == "local" ? tr("Engine", ja: "エンジン") : tr("Model", ja: "モデル")
        case .transcribeLocation: return tr("Location", ja: "ロケーション")
        case .liveModel: return tr("Live model", ja: "リアルタイム用モデル")
        case .awsProfile: return tr("AWS profile", ja: "AWS プロファイル")
        case .awsRegion: return tr("AWS Region", ja: "AWS リージョン")
        case .awsBucket: return tr("S3 bucket", ja: "S3 バケット")
        case .azureEndpoint: return tr("Speech endpoint", ja: "Speech のエンドポイント")
        case .summaryProvider: return tr("Service", ja: "サービス")
        case .summaryModel: return tr("Model", ja: "モデル")
        case .summaryRegion:
            return draft?.summaryProvider == "aws" ? tr("Inference profile scope", ja: "推論プロファイルの範囲") : tr("Region", ja: "リージョン")
        case .summaryBaseURL: return tr("Server URL", ja: "サーバーの URL")
        case .summaryAuto: return tr("Summarize after transcription", ja: "文字起こしの後に要約")
        }
    }

    /// 未設定（既定値）にできるか
    func allowsUnset(_ field: Field) -> Bool {
        switch field {
        case .provider, .googleProject, .googleBucket, .awsBucket, .azureEndpoint: return false
        case .summaryModel: return draft?.summaryProvider != "local"
        default: return true
        }
    }

    /// 未設定のときに使われる値の説明
    func unsetLabel(_ field: Field) -> String {
        let env = environment
        func notSet(_ v: String) -> String { tr("not set: \(v)", ja: "未設定: \(v)") }
        switch field {
        case .language: return notSet(Profile(name: "x").language)
        case .outputDir: return notSet(Profile(name: "x").outputDir)
        case .transcribeModel:
            switch draft?.provider {
            case "azure": return notSet(AzureTranscribeSettings.defaultModel)
            case "local": return notSet(LocalTranscribeSettings.LocalEngine.whisperKit.rawValue)
            default: return notSet(GeminiSettings().model)
            }
        case .transcribeLocation:
            return notSet(draft?.transcriptionService == .speech ? GoogleSettings().location : GeminiSettings().location)
        case .liveModel: return notSet(GeminiSettings().liveModel)
        case .awsProfile:
            if let p = env.awsProfileFromEnvironment, let v = env.awsProfileVariable {
                return tr("not set: use \(v)=\(p)", ja: "未設定: \(v)=\(p) を使う")
            }
            return tr("not set: AWS_PROFILE, or the default profile", ja: "未設定: AWS_PROFILE、なければ default プロファイル")
        case .awsRegion:
            let region = env.implicitAWSRegion(profile: draft?[.awsProfile])
            return tr("not set: AWS_REGION or the profile's region\(region.map { " (\($0))" } ?? "")",
                      ja: "未設定: AWS_REGION かプロファイルの region\(region.map { "（\($0)）" } ?? "")")
        case .summaryProvider:
            let p = draft.map { $0.provider == "azure" ? "none" : $0.provider } ?? "google"
            return tr("not set: same as transcription (\(p))", ja: "未設定: 文字起こしと同じ（\(p)）")
        case .summaryModel:
            switch draft?.summaryProvider {
            case "aws": return notSet(SummarySettings.defaultBedrockModel)
            case "local": return tr("not set (required)", ja: "未設定（必須）")
            default: return notSet(SummarySettings.defaultModel)
            }
        case .summaryRegion: return notSet(SummarySettings().region)
        case .summaryBaseURL: return notSet(SummarySettings.defaultLocalBaseURL)
        case .summaryAuto: return tr("No", ja: "しない")
        case .provider: return notSet("google")
        case .googleProject, .googleBucket, .awsBucket, .azureEndpoint:
            return tr("not set", ja: "未設定")
        }
    }

    /// 入力した値を整える（gs:// などを取り除く）
    func normalize(_ field: Field, _ value: String) -> String {
        switch field {
        case .googleBucket: return ConfigValidation.stripScheme(value, "gs://")
        case .awsBucket: return ConfigValidation.stripScheme(value, "s3://")
        default: return value
        }
    }

    func validate(_ field: Field, _ value: String) -> String? {
        switch field {
        case .language: return ConfigValidation.language(value)
        case .googleProject: return ConfigValidation.projectID(value)
        case .googleBucket, .awsBucket: return ConfigValidation.bucket(value)
        case .transcribeLocation: return ConfigValidation.location(value)
        case .awsRegion: return ConfigValidation.awsRegion(value)
        case .azureEndpoint: return ConfigValidation.azureEndpoint(value)
        case .summaryBaseURL: return ConfigValidation.url(value)
        case .summaryRegion: return ConfigValidation.location(value)
        case .summaryModel:
            guard let d = draft, d.summaryProvider != "local" else { return nil }
            guard let family = SummaryModelFamily.of(value) else {
                return d.summaryProvider == "aws"
                    ? tr("Enter a model ID starting with claude-, or a Bedrock model ID", ja: "claude- で始まるモデル ID、または Bedrock のモデル ID を入力してください")
                    : tr("Enter a model ID starting with claude- or gemini-", ja: "claude- または gemini- で始まるモデル ID を入力してください")
            }
            if d.summaryProvider == "aws" && family == .gemini { return tr("Gemini models are not available on Bedrock", ja: "Bedrock では Gemini のモデルは使えません") }
            if d.summaryProvider != "aws" && family == .bedrockChat { return tr("Bedrock model IDs can be used only with Bedrock", ja: "Bedrock のモデル ID は Bedrock でだけ使えます") }
            return nil
        case .transcribeModel:
            if draft?.provider == "local", LocalTranscribeSettings.LocalEngine(rawValue: value.lowercased()) == nil {
                return tr("Choose whisperkit or apple", ja: "whisperkit か apple を選んでください")
            }
            return nil
        default:
            return value.contains("\n") ? tr("Enter a single line", ja: "1 行で入力してください") : nil
        }
    }

    /// API で取得する一覧（なければ nil）
    func listRequest(for field: Field) -> ConfigListRequest? {
        guard let d = draft else { return nil }
        switch field {
        case .googleProject:
            return .googleProjects
        case .googleBucket:
            return d[.googleProject].map { .gcsBuckets(project: $0) }
        case .transcribeModel where d.provider == "google":
            return .geminiTranscribeModels(project: d[.googleProject], live: false)
        case .liveModel:
            return .geminiTranscribeModels(project: d[.googleProject], live: true)
        case .awsBucket:
            return .s3Buckets(profile: d[.awsProfile], region: d[.awsRegion])
        case .summaryModel:
            guard d.summaryProvider != "none", let p = d.profile() else { return nil }
            return .summaryModels(p)
        default:
            return nil
        }
    }

    /// クラウドに問い合わせずに出せる選択肢
    func presets(for field: Field) -> [ConfigChoice] {
        guard let d = draft else { return [] }
        let env = environment
        switch field {
        case .language: return ConfigPresets.languages
        case .provider: return ConfigPresets.transcribeProviders
        case .googleProject:
            // 環境変数と gcloud の構成（CLOUDSDK_CONFIG の下）に書いてあるプロジェクト
            var list: [ConfigChoice] = []
            if let p = env.gcloudProject, let v = env.gcloudProjectVariable { list.append(ConfigChoice(p, v)) }
            for c in env.gcloudConfigurations {
                guard let p = c.project else { continue }
                let detail = tr("gcloud configuration \(c.name)\(c.isActive ? ", active" : "")",
                                ja: "gcloud の構成 \(c.name)\(c.isActive ? "（使用中）" : "")")
                list.append(ConfigChoice(p, detail))
            }
            return list
        case .transcribeModel:
            switch d.provider {
            case "google":
                return [ConfigChoice(GeminiSettings().model, tr("Gemini on Vertex AI. Recommended", ja: "Vertex AI の Gemini。おすすめ"))]
                    + ConfigPresets.speechModels
            case "azure": return ConfigPresets.azureModels
            case "local": return ConfigPresets.localEngines
            default: return []
            }
        case .transcribeLocation:
            return d.transcriptionService == .speech ? ConfigPresets.speechLocations : ConfigPresets.geminiLocations
        case .liveModel:
            return [ConfigChoice(GeminiSettings().liveModel)]
        case .awsProfile:
            return env.awsProfiles.map { p in
                var detail: [String] = []
                if let r = p.region { detail.append(r) }
                if p.usesSSO { detail.append("SSO") }
                if p.name == env.awsProfileFromEnvironment, let v = env.awsProfileVariable { detail.append(v) }
                return ConfigChoice(p.name, detail.isEmpty ? nil : detail.joined(separator: ", "))
            }
        case .awsRegion:
            var list = ConfigPresets.awsRegions
            // 選んだ AWS プロファイルのリージョンを先頭にする
            if let r = env.awsRegion(ofProfile: d[.awsProfile]) {
                list.removeAll { $0.value == r }
                list.insert(ConfigChoice(r, tr("region of the AWS profile", ja: "AWS プロファイルの region")), at: 0)
            }
            return list
        case .summaryProvider: return ConfigPresets.summaryProviders
        case .summaryModel:
            switch d.summaryProvider {
            case "google": return [ConfigChoice(SummarySettings.defaultModel, "Gemini"), ConfigChoice(SummarySettings.defaultBedrockModel, "Claude")]
            case "aws": return [ConfigChoice(SummarySettings.defaultBedrockModel, "Claude")]
            default: return []
            }
        case .summaryRegion:
            return d.summaryProvider == "aws" ? ConfigPresets.bedrockScopes : ConfigPresets.vertexSummaryRegions
        case .summaryBaseURL: return ConfigPresets.localServers
        case .outputDir, .googleBucket, .awsBucket, .azureEndpoint, .summaryAuto: return []
        }
    }

    /// 選択肢のリスト。未設定 → 手元の候補 → API で取得したもの → 今の値（一覧になければ）→ 取得の状況 → 直接入力
    public func options(for field: Field) -> [Option] {
        var result: [Option] = []
        var seen = Set<String>()
        func add(_ c: ConfigChoice) {
            guard seen.insert(c.value).inserted else { return }
            result.append(Option(value: c.value, label: c.detail.map { "\(c.value)  (\($0))" } ?? c.value, kind: .value))
        }
        if allowsUnset(field) { result.append(Option(value: nil, label: "(" + unsetLabel(field) + ")", kind: .value)) }
        presets(for: field).forEach(add)
        var status: Option?
        if let r = listRequest(for: field) {
            switch lists[r.key] {
            case .loaded(let list)?:
                list.forEach(add)
                if list.isEmpty { status = Option(value: nil, label: tr("(none found)", ja: "（見つかりませんでした）"), kind: .status) }
            case .failed(let m)?:
                status = Option(value: nil, label: tr("✗ Cannot get the list: \(m)", ja: "✗ 一覧を取得できません: \(m)"), kind: .status)
            case .loading?, nil:
                status = Option(value: nil, label: tr("Getting the list…", ja: "一覧を取得しています…"), kind: .status)
            }
        } else if field == .googleBucket {
            status = Option(value: nil, label: tr("(choose the project first to list the buckets)", ja: "（プロジェクトを先に選ぶとバケットを一覧できます）"), kind: .status)
        }
        if let v = value(of: field) { add(ConfigChoice(v)) }
        if let status { result.append(status) }
        result.append(Option(value: nil, label: tr("Enter manually…", ja: "直接入力…"), kind: .manual))
        return result
    }

    /// 絞り込んだ選択肢（未設定・お知らせ・直接入力の行は残す）
    func filteredOptions(_ p: Picker) -> [Option] {
        let all = options(for: p.field)
        let f = p.filter.lowercased()
        guard !f.isEmpty else { return all }
        return all.filter { $0.kind != .value || $0.value == nil || $0.label.lowercased().contains(f) }
    }

    /// 項目の値の表示
    func display(_ field: Field) -> (text: String, isSet: Bool) {
        if kind(of: field) == .toggle {
            guard draft?.bool(configKey(field)) != nil else { return (unsetLabel(field), false) }
            return (boolValue(of: field) ? tr("Yes", ja: "する") : tr("No", ja: "しない"), true)
        }
        guard let v = value(of: field) else { return ("(" + unsetLabel(field) + ")", false) }
        if let c = presets(for: field).first(where: { $0.value == v }), let detail = c.detail, field == .provider || field == .summaryProvider {
            return ("\(v)  (\(detail))", true)
        }
        return (v, true)
    }

    // MARK: - フォームの行

    public var rows: [Row] {
        guard let d = draft else { return [] }
        let env = environment
        var r: [Row] = [.heading(tr("General", ja: "全般")), .field(.language), .field(.outputDir)]
        var googleInfoShown = false, awsInfoShown = false
        func googleInfo() {
            guard !googleInfoShown else { return }
            googleInfoShown = true
            let dir = env.gcloudConfigDir + (env.gcloudConfigFromEnvironment ? " (CLOUDSDK_CONFIG)" : "")
            let active = env.gcloudConfigurations.first(where: \.isActive).map { tr(", configuration \($0.name)", ja: "、構成 \($0.name)") } ?? ""
            r.append(.info(tr("gcloud: \(dir)\(active)", ja: "gcloud: \(dir)\(active)")))
        }
        func awsInfo() {
            guard !awsInfoShown else { return }
            awsInfoShown = true
            var parts = [env.awsConfigPath]
            if let p = env.awsProfileFromEnvironment, let v = env.awsProfileVariable { parts.append("\(v)=\(p)") }
            if let region = env.awsRegionFromEnvironment { parts.append("AWS_REGION=\(region)") }
            r.append(.info("AWS: " + parts.joined(separator: "  ")))
        }
        r.append(.heading(tr("Transcription", ja: "文字起こし")))
        r.append(.field(.provider))
        switch d.provider {
        case "google":
            googleInfo()
            r += [.field(.googleProject), .field(.googleBucket), .field(.transcribeModel), .field(.transcribeLocation)]
            if d.transcriptionService == .gemini { r.append(.field(.liveModel)) }
        case "aws":
            awsInfo()
            r += [.field(.awsProfile), .field(.awsRegion), .field(.awsBucket)]
        case "azure":
            r += [.field(.azureEndpoint), .field(.transcribeModel)]
        case "local":
            r.append(.field(.transcribeModel))
        default:
            break
        }
        if d.provider != "none" {
            r.append(.heading(tr("Meeting summary", ja: "会議の要約")))
            r.append(.field(.summaryProvider))
            switch d.summaryProvider {
            case "google":
                if d.provider != "google" {
                    googleInfo()
                    r.append(.field(.googleProject))
                }
                r += [.field(.summaryModel), .field(.summaryRegion)]
            case "aws":
                if d.provider != "aws" {
                    awsInfo()
                    r += [.field(.awsProfile), .field(.awsRegion)]
                }
                r += [.field(.summaryModel), .field(.summaryRegion)]
            case "local":
                r += [.field(.summaryBaseURL), .field(.summaryModel)]
            default:
                break
            }
            if d.summaryProvider != "none" { r.append(.field(.summaryAuto)) }
        }
        r += [.heading(""), .save, .cancel]
        return r
    }

    var currentRow: Row? {
        let r = rows
        return r.indices.contains(formCursor) ? r[formCursor] : nil
    }

    // MARK: - 表示

    /// 画面の各行（幅に合わせて切り詰め・空白埋め済み）。入力中のカーソル位置（行, 桁）も返す
    public func render(width: Int, height: Int) -> (lines: [Line], cursor: (row: Int, column: Int)?) {
        let w = max(20, width)
        var lines: [Line] = []
        var cursor: (Int, Int)?
        func add(_ s: String, _ style: Line.Style = .normal) { lines.append(Line(text: DisplayWidth.fit(s, w), style: style)) }

        switch screen {
        case .profiles:
            add(tr(" cappy config — profiles", ja: " cappy config — プロファイル"), .title)
        case .form:
            let name = draft?.name ?? ""
            let state = draft?.isNew == true ? tr(" (new)", ja: "（新規）") : (draft?.isModified == true ? tr(" (modified)", ja: "（変更あり）") : "")
            add(tr(" cappy config — profile \(name)\(state)", ja: " cappy config — プロファイル \(name)\(state)"), .title)
        }
        add(" " + path, .dim)
        if let notice {
            for l in DisplayWidth.wrap((notice.isError ? "✗ " : "✓ ") + notice.text, w - 1).prefix(3) {
                add(" " + l, notice.isError ? .selected : .heading)
            }
        }
        add("")
        let footer = 2
        var pickerAnchor: (row: Int, column: Int)?
        var confirmAnchor: Int?

        switch screen {
        case .profiles:
            let nameWidth = min(30, max(8, profileNames.map { DisplayWidth.of($0) }.max() ?? 8))
            for (i, name) in profileNames.enumerated() {
                let selected = profileCursor == i
                let detail = Self.describe(Self.profileTable(name, in: text) ?? [:], name: name)
                add((selected ? " ▶ " : "   ") + DisplayWidth.fit(name, nameWidth) + "  " + detail, selected ? .selected : .normal)
                if selected { confirmAnchor = lines.count - 1 }
            }
            let selected = profileCursor == profileNames.count
            add((selected ? " ▶ " : "   ") + tr("+ New profile", ja: "+ 新しいプロファイル"), selected ? .selected : .normal)
            if let e = editing, e.target == .newProfile {
                let prefix = tr("   Name of the new profile: ", ja: "   新しいプロファイルの名前: ")
                add(prefix + e.text)
                cursor = (lines.count - 1, DisplayWidth.of(prefix) + DisplayWidth.of(e.text))
                if let err = e.error { add("   ✗ " + err, .selected) }
            }
            add("")
            let env = environment
            add(tr("   Environment", ja: "   環境"), .heading)
            add("   gcloud: " + env.gcloudConfigDir + (env.gcloudConfigFromEnvironment ? " (CLOUDSDK_CONFIG)" : ""), .dim)
            if let p = env.gcloudProject {
                add(tr("   Google Cloud project: \(p) (\(env.gcloudProjectVariable ?? "gcloud"))", ja: "   Google Cloud プロジェクト: \(p)（\(env.gcloudProjectVariable ?? "gcloud")）"), .dim)
            }
            add("   AWS: " + env.awsConfigPath + "  " + (env.awsProfileFromEnvironment.map { "\(env.awsProfileVariable ?? "AWS_PROFILE")=\($0)" } ?? tr("AWS_PROFILE not set", ja: "AWS_PROFILE は未設定")), .dim)

        case .form:
            let all = rows
            let labelWidth = max(all.compactMap { r -> Int? in
                if case .field(let f) = r { return DisplayWidth.of(label(of: f)) }
                return nil
            }.max() ?? 0, 8)
            var body: [(Line, Int?)] = [] // 行と、その行の rows の位置
            var anchorInBody: (Int, Int)?
            var cursorInBody: (Int, Int)?
            for (i, row) in all.enumerated() {
                let selected = formCursor == i
                switch row {
                case .heading(let t):
                    // 2 つ目からの見出しの前は 1 行空ける
                    if i > 0 && !t.isEmpty { body.append((Line(text: DisplayWidth.fit("", w), style: .normal), nil)) }
                    body.append((Line(text: DisplayWidth.fit(t.isEmpty ? "" : "   " + t, w), style: .heading), i))
                case .info(let t):
                    body.append((Line(text: DisplayWidth.fit("     " + t, w), style: .dim), i))
                case .field(let f):
                    let l = label(of: f)
                    let pad = String(repeating: " ", count: max(0, labelWidth - DisplayWidth.of(l)))
                    let prefix = (selected ? " ▶ " : "   ") + l + pad + "  "
                    if let e = editing, e.target == .field(f) {
                        body.append((Line(text: DisplayWidth.fit(prefix + "  " + e.text, w), style: .normal), i))
                        cursorInBody = (body.count - 1, DisplayWidth.of(prefix) + 2 + DisplayWidth.of(e.text))
                        if let err = e.error { body.append((Line(text: DisplayWidth.fit("     ✗ " + err, w), style: .selected), nil)) }
                        continue
                    }
                    let (v, isSet) = display(f)
                    let open = picker?.field == f
                    let shown = selected && !open && kind(of: f) != .text ? "‹ \(v) ›" : "  \(v)"
                    if open { anchorInBody = (body.count, DisplayWidth.of(prefix)) }
                    body.append((Line(text: DisplayWidth.fit(prefix + shown, w), style: selected && !open ? .selected : (isSet ? .normal : .dim)), i))
                case .save:
                    body.append((Line(text: DisplayWidth.fit((selected ? " ▶ " : "   ") + tr("[ Save ]", ja: "[ 保存 ]"), w), style: selected ? .selected : .normal), i))
                case .cancel:
                    body.append((Line(text: DisplayWidth.fit((selected ? " ▶ " : "   ") + tr("[ Back without saving ]", ja: "[ 保存せずに戻る ]"), w), style: selected ? .selected : .normal), i))
                }
                if selected { confirmAnchor = body.count - 1 }
            }
            // 収まらなければ、選んでいる行が見えるようにずらす
            let available = max(3, height - lines.count - footer)
            var first = 0
            if body.count > available {
                let focus = body.firstIndex { $0.1 == formCursor } ?? 0
                first = min(max(0, focus - available / 2), body.count - available)
            }
            let top = lines.count
            for (line, _) in body[first..<min(body.count, first + available)] { lines.append(line) }
            if let a = anchorInBody { pickerAnchor = (top + a.0 - first, a.1) }
            if let c = cursorInBody, c.0 >= first, c.0 < first + available { cursor = (top + c.0 - first, c.1) }
            confirmAnchor = confirmAnchor.map { top + $0 - first }
        }

        while lines.count < height - footer { add("") }
        add("")
        add(help, .dim)
        if let p = picker, let anchor = pickerAnchor {
            let options = filteredOptions(p)
            let current = options.firstIndex { $0.kind == .value && $0.value == value(of: p.field) }
            let title = p.filter.isEmpty ? label(of: p.field) : tr("Filter: \(p.filter)", ja: "絞り込み: \(p.filter)")
            TUIMenuBox.overlay(options: options.map(\.label), current: current, selected: p.index, belowRow: anchor.row,
                               textColumn: anchor.column + 2, title: title, on: &lines, width: w, height: height)
        }
        if let c = confirm {
            let row = confirmAnchor ?? 3
            TUIMenuBox.overlay(options: [tr("Yes", ja: "はい"), tr("No", ja: "いいえ")], current: nil, selected: c.index,
                               belowRow: row, textColumn: 8, title: c.message, on: &lines, width: w, height: height)
        }
        return (lines, cursor)
    }

    var help: String {
        if confirm != nil { return tr(" y yes  n no  ↑↓ choose  Enter select", ja: " y はい  n いいえ  ↑↓ 選択  Enter 決定") }
        if editing != nil { return tr(" Type the value  Enter done  Esc cancel  Ctrl-U clear", ja: " 値を入力  Enter 確定  Esc 取り消し  Ctrl-U 消去") }
        if picker != nil { return tr(" ↑↓ choose  Enter select  type to filter  Esc cancel", ja: " ↑↓ 選択  Enter 決定  文字を入力して絞り込み  Esc 取り消し") }
        switch screen {
        case .profiles:
            return tr(" ↑↓ move  Enter edit  n new profile  d delete  q quit", ja: " ↑↓ 移動  Enter 編集  n 新しいプロファイル  d 削除  q 終了")
        case .form:
            return tr(" ↑↓ move  Enter choose / edit  ←→ change  s save  Esc back  Ctrl-C quit without saving",
                      ja: " ↑↓ 移動  Enter 選ぶ・編集  ←→ 変更  s 保存  Esc 戻る  Ctrl-C 保存せずに終了")
        }
    }

    /// プロファイルの一覧に出す説明
    static func describe(_ table: [String: TOMLValue], name: String) -> String {
        let d = ProfileDraft(name: name, table: table)
        var parts: [String] = []
        if d.provider == "none" {
            parts.append(tr("recording only", ja: "録音のみ"))
        } else {
            parts.append(d.transcriptionService.displayName)
            if d.summaryProvider != "none" { parts.append(tr("summary: \(d.summaryProvider)", ja: "要約: \(d.summaryProvider)")) }
        }
        if let l = d[.language] { parts.append(l) }
        return "(" + parts.joined(separator: ", ") + ")"
    }

    // MARK: - 保存後の案内

    /// 保存したプロファイルを使い始めるまでの手順
    public static func nextSteps(for d: ProfileDraft, environment env: SetupEnvironment) -> [String] {
        let flag = d.name == "default" ? "" : " --profile \(d.name)"
        var steps: [String] = []
        if d.usesGoogleCloud {
            steps.append(tr("Sign in to Google Cloud: gcloud auth application-default login", ja: "Google Cloud にログイン: gcloud auth application-default login"))
        }
        if d.usesAWS {
            let name = d[.awsProfile] ?? env.awsProfileFromEnvironment
            if let p = name, env.awsProfiles.first(where: { $0.name == p })?.usesSSO == true {
                steps.append(tr("Sign in to AWS: aws sso login --profile \(p)", ja: "AWS にログイン: aws sso login --profile \(p)"))
            } else if env.awsProfiles.isEmpty {
                steps.append(tr("Set up AWS credentials: aws configure sso", ja: "AWS の認証情報を設定: aws configure sso"))
            }
        }
        if d.provider == "azure" {
            let host = d[.azureEndpoint].flatMap { URL(string: $0)?.host } ?? "<host>"
            steps.append(tr("Store the Speech resource key: security add-generic-password -s \(AzureSettings.keychainService) -a \(host) -w (or sign in with az login)", ja: "Speech リソースのキーを保存: security add-generic-password -s \(AzureSettings.keychainService) -a \(host) -w（または az login でログイン）"))
        }
        steps.append(tr("Check the settings: cappy doctor\(flag)", ja: "設定の確認: cappy doctor\(flag)"))
        steps.append(tr("Allow audio recording: cappy doctor --request-permissions\(flag)", ja: "録音の許可: cappy doctor --request-permissions\(flag)"))
        return steps
    }
}
