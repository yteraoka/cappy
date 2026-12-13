import Foundation

/// 設定の候補を探す環境（gcloud の構成・~/.aws/config・環境変数）
public struct SetupEnvironment: Sendable {
    public struct AWSProfile: Sendable, Equatable {
        public var name: String
        public var region: String?
        public var usesSSO: Bool
        public init(name: String, region: String? = nil, usesSSO: Bool = false) {
            self.name = name
            self.region = region
            self.usesSSO = usesSSO
        }
    }

    /// gcloud の構成（$CLOUDSDK_CONFIG/configurations/config_<name>）
    public struct GcloudConfiguration: Sendable, Equatable {
        public var name: String
        public var project: String?
        public var account: String?
        public var isActive: Bool
        public init(name: String, project: String? = nil, account: String? = nil, isActive: Bool = false) {
            self.name = name
            self.project = project
            self.account = account
            self.isActive = isActive
        }
    }

    /// CLOUDSDK_CORE_PROJECT / GOOGLE_CLOUD_PROJECT、なければ gcloud の今の構成の project
    public var gcloudProject: String?
    /// gcloud の設定ディレクトリ（CLOUDSDK_CONFIG、なければ ~/.config/gcloud）
    public var gcloudConfigDir = "~/.config/gcloud"
    /// CLOUDSDK_CONFIG が設定されているか
    public var gcloudConfigFromEnvironment = false
    public var gcloudConfigurations: [GcloudConfiguration] = []
    /// プロジェクトを決めた環境変数（CLOUDSDK_CORE_PROJECT / GOOGLE_CLOUD_PROJECT。gcloud の構成から決めたなら nil）
    public var gcloudProjectVariable: String?
    public var awsProfiles: [AWSProfile] = []
    /// AWS_PROFILE / AWS_DEFAULT_PROFILE
    public var awsProfileFromEnvironment: String?
    /// awsProfileFromEnvironment を決めた環境変数の名前
    public var awsProfileVariable: String?
    /// AWS_REGION / AWS_DEFAULT_REGION
    public var awsRegionFromEnvironment: String?
    public var awsConfigPath = "~/.aws/config"

    public init(gcloudProject: String? = nil, awsProfiles: [AWSProfile] = [], awsProfileFromEnvironment: String? = nil,
                awsRegionFromEnvironment: String? = nil) {
        self.gcloudProject = gcloudProject
        self.awsProfiles = awsProfiles
        self.awsProfileFromEnvironment = awsProfileFromEnvironment
        self.awsProfileVariable = awsProfileFromEnvironment == nil ? nil : "AWS_PROFILE"
        self.awsRegionFromEnvironment = awsRegionFromEnvironment
    }

    public static func detect(variables: [String: String] = ProcessInfo.processInfo.environment,
                              home: String = NSHomeDirectory()) -> SetupEnvironment {
        func value(_ k: String) -> String? { variables[k].flatMap { $0.isEmpty ? nil : $0 } }
        func expand(_ p: String) -> String {
            if p == "~" { return home }
            return p.hasPrefix("~/") ? (home as NSString).appendingPathComponent(String(p.dropFirst(2))) : p
        }
        var env = SetupEnvironment()
        env.gcloudConfigFromEnvironment = value("CLOUDSDK_CONFIG") != nil
        env.gcloudConfigDir = value("CLOUDSDK_CONFIG").map(expand) ?? (home as NSString).appendingPathComponent(".config/gcloud")
        env.gcloudConfigurations = gcloudConfigurations(configDir: env.gcloudConfigDir,
                                                        active: value("CLOUDSDK_ACTIVE_CONFIG_NAME"))
        if let v = value("CLOUDSDK_CORE_PROJECT") {
            env.gcloudProject = v
            env.gcloudProjectVariable = "CLOUDSDK_CORE_PROJECT"
        } else if let v = value("GOOGLE_CLOUD_PROJECT") {
            env.gcloudProject = v
            env.gcloudProjectVariable = "GOOGLE_CLOUD_PROJECT"
        } else {
            env.gcloudProject = env.gcloudConfigurations.first(where: \.isActive)?.project
        }
        let aws = AWSEnvironment(variables: variables, homeDirectory: home)
        env.awsConfigPath = aws.configPath
        if let files = try? AWSConfigFile.load(configPath: aws.configPath, credentialsPath: aws.credentialsPath) {
            env.awsProfiles = files.profiles.keys.sorted().map { name in
                let p = files.profiles[name] ?? [:]
                return AWSProfile(name: name, region: p["region"].flatMap { $0.isEmpty ? nil : $0 },
                                  usesSSO: p["sso_session"] != nil || p["sso_start_url"] != nil)
            }
        }
        if let v = value("AWS_PROFILE") {
            env.awsProfileFromEnvironment = v
            env.awsProfileVariable = "AWS_PROFILE"
        } else if let v = value("AWS_DEFAULT_PROFILE") {
            env.awsProfileFromEnvironment = v
            env.awsProfileVariable = "AWS_DEFAULT_PROFILE"
        } else {
            env.awsProfileFromEnvironment = nil
            env.awsProfileVariable = nil
        }
        env.awsRegionFromEnvironment = value("AWS_REGION") ?? value("AWS_DEFAULT_REGION")
        return env
    }

    /// プロファイルに aws.profile を書かなかったときに使う AWS のプロファイル（AWS_PROFILE → AWS_DEFAULT_PROFILE → default）
    public var implicitAWSProfile: String { awsProfileFromEnvironment ?? "default" }

    /// AWS のプロファイルの region（プロファイルが見つからなければ nil）
    public func awsRegion(ofProfile name: String?) -> String? {
        let n = name ?? implicitAWSProfile
        return awsProfiles.first { $0.name == n }?.region
    }

    /// プロファイルに aws.region を書かなかったときに使うリージョン（AWS_REGION → AWS_DEFAULT_REGION → プロファイルの region）
    public func implicitAWSRegion(profile: String?) -> String? {
        awsRegionFromEnvironment ?? awsRegion(ofProfile: profile)
    }

    /// gcloud の今の構成の [core] project
    static func gcloudProject(configDir: String) -> String? {
        gcloudConfigurations(configDir: configDir, active: nil).first(where: \.isActive)?.project
    }

    /// gcloud の構成の一覧（名前順）。今の構成は CLOUDSDK_ACTIVE_CONFIG_NAME → active_config → default
    static func gcloudConfigurations(configDir: String, active: String?) -> [GcloudConfiguration] {
        let fm = FileManager.default
        let dir = (configDir as NSString).appendingPathComponent("configurations")
        let fromFile = (try? String(contentsOfFile: (configDir as NSString).appendingPathComponent("active_config"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let activeName = active ?? ((fromFile?.isEmpty ?? true) ? "default" : fromFile!)
        let names = ((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasPrefix("config_") }
            .map { String($0.dropFirst("config_".count)) }
            .filter { !$0.isEmpty }
            .sorted()
        return names.map { name in
            let text = (try? String(contentsOfFile: (dir as NSString).appendingPathComponent("config_\(name)"), encoding: .utf8)) ?? ""
            let core = iniSection("core", in: text)
            return GcloudConfiguration(name: name, project: core["project"], account: core["account"], isActive: name == activeName)
        }
    }

    /// INI 形式の [section] のキーと値（空の値は除く）
    static func iniSection(_ section: String, in text: String) -> [String: String] {
        var result: [String: String] = [:]
        var inside = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inside = line == "[\(section)]"; continue }
            guard inside, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && !value.isEmpty { result[key] = value }
        }
        return result
    }
}

/// 設定ファイルのテキストの扱い（節の見出しの解釈・プロファイルの削除・値の引用）
public enum SetupConfigFile {
    /// 新しく作る設定ファイルの先頭のコメント
    public static func newFileHeader(date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return """
        # cappy config (created by `cappy config edit` on \(f.string(from: date)))
        # All settings are described in config.example.toml: https://github.com/yteraoka/cappy
        # Do not write credentials here (Google uses Application Default Credentials, AWS uses ~/.aws profiles,
        # Azure uses AZURE_SPEECH_KEY, the keychain or the Azure CLI)

        """
    }

    /// [profiles.<name>] と [profiles.<name>.*] の節を取り除く（ほかの節とコメントは残す）。
    /// 取り除く節の末尾にあるコメントと空行は、次の節の説明であることが多いので、次の節を残すなら一緒に残す
    public static func removingProfile(_ name: String, from text: String) -> String {
        var kept: [Substring] = []
        var pending: [Substring] = []   // 取り除く節の中で、次の見出しの直前に続くコメントと空行
        var skipping = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let path = headerPath(line) {
                let ours = path.count >= 2 && path[0] == "profiles" && path[1] == name
                if skipping && !ours { kept += pending }
                pending.removeAll()
                skipping = ours
            } else if skipping {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("#") { pending.append(line) } else { pending.removeAll() }
                continue
            }
            if !skipping { kept.append(line) }
        }
        return kept.joined(separator: "\n")
    }

    /// 節の見出し（[a.b] / [[a.b]]）ならキーの並びを返す
    static func headerPath(_ line: Substring) -> [String]? {
        var s = line.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("[") else { return nil }
        if let hash = s.firstIndex(of: "#"), !s[..<hash].contains("\"") { s = String(s[..<hash]).trimmingCharacters(in: .whitespaces) }
        let isArray = s.hasPrefix("[[")
        let open = isArray ? 2 : 1
        guard s.hasSuffix(isArray ? "]]" : "]"), s.count > open * 2 else { return nil }
        let inner = s.dropFirst(open).dropLast(open)
        return inner.split(separator: ".").map {
            $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case _ where ch.value < 0x20: out += String(format: "\\u%04X", ch.value)
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }
}

/// 設定の値の確認（エラーの文言、問題なければ nil）
public enum ConfigValidation {
    public static func profileName(_ s: String) -> String? {
        s.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) == nil
            ? tr("Use letters, digits, - and _ only", ja: "英数字と - _ だけを使ってください") : nil
    }

    public static func language(_ s: String) -> String? {
        s.range(of: "^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$", options: .regularExpression) == nil
            ? tr("Enter a language code such as ja-JP or en-US", ja: "ja-JP や en-US のような言語コードを入力してください") : nil
    }

    public static func url(_ s: String) -> String? {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme), u.host != nil else {
            return tr("Enter a URL such as http://localhost:11434/v1", ja: "http://localhost:11434/v1 のような URL を入力してください")
        }
        return nil
    }

    public static func location(_ s: String) -> String? {
        s.range(of: "^[a-z0-9-]+$", options: .regularExpression) == nil
            ? tr("Use lowercase letters, digits and - only", ja: "小文字の英数字と - だけを使ってください") : nil
    }

    public static func awsRegion(_ s: String) -> String? {
        s.range(of: "^[a-z]{2}(-[a-z]+)+-[0-9]+$", options: .regularExpression) == nil
            ? tr("Enter a Region name such as ap-northeast-1", ja: "ap-northeast-1 のようなリージョン名を入力してください") : nil
    }

    public static func azureEndpoint(_ s: String) -> String? {
        guard let u = URL(string: s), u.scheme == "https", let host = u.host, !host.isEmpty else {
            return tr("Enter a URL such as https://<resource>.cognitiveservices.azure.com", ja: "https://<リソース名>.cognitiveservices.azure.com のような URL を入力してください")
        }
        return nil
    }

    public static func bucket(_ s: String) -> String? {
        s.range(of: "^[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]$", options: .regularExpression) == nil
            ? tr("Enter a bucket name (3-63 lowercase letters, digits, ., - or _)", ja: "バケット名を入力してください（小文字の英数字と . - _ で 3〜63 文字）") : nil
    }

    public static func projectID(_ s: String) -> String? {
        s.isEmpty || s.contains(" ") ? tr("Enter the project ID", ja: "プロジェクト ID を入力してください") : nil
    }

    public static func nonEmpty(_ s: String) -> String? {
        s.isEmpty ? tr("Please enter a value", ja: "入力してください") : nil
    }

    /// gs:// や s3:// と末尾の / を取り除く
    public static func stripScheme(_ s: String, _ scheme: String) -> String {
        var v = s
        if v.lowercased().hasPrefix(scheme) { v = String(v.dropFirst(scheme.count)) }
        while v.hasSuffix("/") { v.removeLast() }
        return v
    }

    /// AWS のリージョンに近い Bedrock の推論プロファイルの範囲
    public static func bedrockScope(for region: String) -> String {
        switch region {
        case "ap-northeast-1", "ap-northeast-3": return "jp"
        case "ap-southeast-2", "ap-southeast-4": return "au"
        case _ where region.hasPrefix("us-gov-"): return "us-gov"
        case _ where region.hasPrefix("us-"): return "us"
        case _ where region.hasPrefix("eu-"): return "eu"
        case _ where region.hasPrefix("ca-"): return "ca"
        case _ where region.hasPrefix("ap-"): return "apac"
        default: return "global"
        }
    }
}
