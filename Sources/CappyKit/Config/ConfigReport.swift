import Foundation

/// `cappy config show` の表示。プロファイルごとに、実際に使う値と、その値がどこから来たか（設定ファイル・既定値・環境変数）を出す
public enum ConfigReport {
    /// 1 行分（key = value  # note）
    public struct Entry: Equatable, Sendable {
        public var key: String
        /// 表示する値（TOML の書き方。未設定なら nil）
        public var value: String?
        /// 値の出どころ（nil なら設定ファイルに書いてある値）
        public var note: String?
    }

    /// 設定ファイルと環境の説明
    public static func header(config: CappyConfig, environment env: SetupEnvironment,
                              variables: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        func v(_ k: String) -> String? { variables[k].flatMap { $0.isEmpty ? nil : $0 } }
        var lines: [String] = []
        let state = config.fileExists ? "" : tr(" (not found)", ja: "（ありません）")
        lines.append("# " + tr("Config file: \(config.path.path)\(state)", ja: "設定ファイル: \(config.path.path)\(state)")
                     + (v("CAPPY_CONFIG") != nil ? " (CAPPY_CONFIG)" : ""))
        lines.append("# gcloud: \(env.gcloudConfigDir)" + (env.gcloudConfigFromEnvironment ? " (CLOUDSDK_CONFIG)" : "")
                     + (env.gcloudConfigurations.first(where: \.isActive).map { tr(", configuration \($0.name)", ja: "、構成 \($0.name)") } ?? ""))
        let adc = ApplicationDefaultCredentials.defaultPath()
        let adcState = FileManager.default.fileExists(atPath: adc) ? "" : tr(" (not found)", ja: "（ありません）")
        lines.append("# " + tr("Google ADC: \(adc)\(adcState)", ja: "Google の ADC: \(adc)\(adcState)"))
        var aws = ["# AWS: \(env.awsConfigPath)"]
        if let p = env.awsProfileFromEnvironment, let name = env.awsProfileVariable { aws.append("\(name)=\(p)") }
        if let r = env.awsRegionFromEnvironment { aws.append("AWS_REGION=\(r)") }
        lines.append(aws.joined(separator: "  "))
        return lines
    }

    /// プロファイルの各行。table は設定ファイルの [profiles.<name>] の内容（書いてあるかどうかを見分けるのに使う）
    public static func entries(profile p: Profile, table: [String: TOMLValue]?, environment env: SetupEnvironment) -> [Entry] {
        let d = ProfileDraft(name: p.name, table: table)
        let defaultNote = tr("default", ja: "既定値")
        var out: [Entry] = []
        var covered = Set<String>()
        func q(_ s: String) -> String { ConfigFileEditor.string(s) }
        func add(_ key: ConfigKey, _ value: String?, note: String? = nil) {
            covered.insert((key.section + [key.key]).joined(separator: "."))
            let set = d.values[key] != nil
            out.append(Entry(key: (key.section + [key.key]).joined(separator: "."), value: value,
                             note: set ? nil : (note ?? (value == nil ? tr("not set", ja: "未設定") : defaultNote))))
        }

        add(.language, q(p.language))
        add(.outputDir, q(p.outputDir))
        add(.transcribeProvider, q(p.provider))
        let service = p.transcriptionService
        switch service {
        case .gemini:
            add(.transcribeModel, q(p.gemini.model))
            add(.transcribeLocation, q(p.gemini.location))
            add(.transcribeLiveModel, q(p.gemini.liveModel))
        case .speech:
            add(.transcribeModel, q(p.google.model))
            add(.transcribeLocation, q(p.google.location))
        case .azure:
            add(.transcribeModel, q(p.azureTranscribe.model))
        case .whisperKit, .apple:
            add(.transcribeModel, q(p.local.engine.rawValue))
        case .amazon, .none:
            break
        }
        let summary = p.provider == "none" ? "none" : p.summaryProvider
        if p.provider != "none" {
            add(.summaryProvider, q(summary), note: d.values[.summaryProvider] == nil
                ? tr("same as transcription", ja: "文字起こしと同じ") : nil)
            if summary != "none" {
                add(.summaryModel, p.summary.model.isEmpty ? nil : q(p.summary.model))
                if summary == "local" {
                    add(.summaryBaseURL, q(p.summary.baseURL))
                } else {
                    add(.summaryRegion, q(p.summary.region))
                }
                add(.summaryAuto, p.summary.auto ? "true" : "false")
            }
        }
        if p.provider == "google" || summary == "google" {
            add(.googleProject, p.google.projectID.map(q))
            if p.provider == "google" { add(.googleBucket, p.google.bucket.map(q)) }
        }
        if p.provider == "aws" || summary == "aws" {
            let profile = p.aws?.profile.flatMap { $0.isEmpty ? nil : $0 }
            if profile != nil {
                add(.awsProfile, profile.map(q))
            } else if let e = env.awsProfileFromEnvironment, let name = env.awsProfileVariable {
                add(.awsProfile, q(e), note: name)
            } else {
                add(.awsProfile, q("default"), note: tr("default profile", ja: "default プロファイル"))
            }
            let region = p.aws?.region.flatMap { $0.isEmpty ? nil : $0 }
            if region != nil {
                add(.awsRegion, region.map(q))
            } else if let r = env.awsRegionFromEnvironment {
                add(.awsRegion, q(r), note: "AWS_REGION")
            } else if let r = env.awsRegion(ofProfile: profile) {
                add(.awsRegion, q(r), note: tr("region of the AWS profile", ja: "AWS プロファイルの region"))
            } else {
                add(.awsRegion, nil)
            }
            if p.provider == "aws" { add(.awsBucket, p.aws?.bucket.map(q)) }
        }
        if p.provider == "azure" { add(.azureEndpoint, p.azure?.endpoint.map(q)) }

        // ほかに設定ファイルに書いてあるキー（ここで扱わないもの）はそのまま出す
        for (key, value) in flatten(table ?? [:]) where !covered.contains(key) {
            out.append(Entry(key: key, value: ProfileDraft.render(value), note: nil))
        }
        return out
    }

    /// [profiles.<name>] の内容を「a.b = 値」の並びにする（キー順）
    static func flatten(_ table: [String: TOMLValue], prefix: [String] = []) -> [(String, TOMLValue)] {
        var out: [(String, TOMLValue)] = []
        for key in table.keys.sorted() {
            guard let v = table[key] else { continue }
            if case .table(let t) = v {
                out += flatten(t, prefix: prefix + [key])
            } else {
                out.append(((prefix + [key]).joined(separator: "."), v))
            }
        }
        return out
    }

    /// 1 プロファイル分の表示
    public static func render(profile p: Profile, table: [String: TOMLValue]?, environment env: SetupEnvironment) -> String {
        let entries = self.entries(profile: p, table: table, environment: env)
        let width = entries.map { $0.key.count + 3 + ($0.value?.count ?? 0) }.max() ?? 0
        var lines = ["[profiles.\(ConfigFileEditor.quoteKey(p.name))]" + (table == nil ? tr("  # not in the config file (defaults)", ja: "  # 設定ファイルにない（既定値）") : "")]
        for e in entries {
            let text = e.value.map { "\(e.key) = \($0)" } ?? "# \(e.key) ="
            if let note = e.note {
                lines.append(text + String(repeating: " ", count: max(1, width - text.count + 2)) + "# " + note)
            } else {
                lines.append(text)
            }
        }
        return lines.joined(separator: "\n")
    }
}
