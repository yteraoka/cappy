import Foundation

/// Azure Speech（Foundry Tools）の設定（[profiles.<name>.azure]）。認証情報そのものは書かない
public struct AzureSettings: Sendable, Equatable {
    /// リソースのエンドポイント（https://<リソース名>.cognitiveservices.azure.com）。
    /// Microsoft Entra ID で認証するときはカスタムドメインのこちらが必要
    public var endpoint: String?
    /// リソースのリージョン（eastus など）。endpoint がなければ https://<region>.api.cognitive.microsoft.com を使う
    public var region: String?

    public init(endpoint: String? = nil, region: String? = nil) {
        self.endpoint = endpoint
        self.region = region
    }

    /// API キーを入れる環境変数
    public static let apiKeyVariable = "AZURE_SPEECH_KEY"
    /// API キーを置く macOS のキーチェーンの項目（サービス名。アカウントはエンドポイントのホスト名）
    public static let keychainService = "cappy-azure-speech"

    /// 実際に使うエンドポイント（末尾の / は取る）
    public func resolvedEndpoint(profile: String) throws -> URL {
        if let e = endpoint?.trimmingCharacters(in: .whitespaces), !e.isEmpty {
            var s = e
            while s.hasSuffix("/") { s.removeLast() }
            guard let u = URL(string: s), u.scheme == "https", let host = u.host, !host.isEmpty,
                  let origin = URL(string: "https://\(host)\(u.port.map { ":\($0)" } ?? "")") else {
                throw CappyError.usage(tr("Invalid profiles.\(profile).azure.endpoint: \(e) (e.g. https://<resource>.cognitiveservices.azure.com)", ja: "profiles.\(profile).azure.endpoint が不正です: \(e)（例: https://<リソース名>.cognitiveservices.azure.com）"))
            }
            // Foundry のプロジェクトのエンドポイント（…/api/projects/<名前>）を貼っても使えるように、パスは捨てる
            return origin
        }
        if let r = region?.trimmingCharacters(in: .whitespaces), !r.isEmpty {
            guard r.range(of: "^[a-z0-9]+$", options: .regularExpression) != nil,
                  let u = URL(string: "https://\(r).api.cognitive.microsoft.com") else {
                throw CappyError.usage(tr("Invalid profiles.\(profile).azure.region: \(r) (e.g. eastus)", ja: "profiles.\(profile).azure.region が不正です: \(r)（例: eastus）"))
            }
            return u
        }
        throw CappyError.usage(tr("The Azure Speech endpoint is not set", ja: "Azure Speech のエンドポイントが設定されていません"),
                               hint: tr("Set endpoint (https://<resource>.cognitiveservices.azure.com) or region in [profiles.\(profile).azure]", ja: "[profiles.\(profile).azure] に endpoint（https://<リソース名>.cognitiveservices.azure.com）か region を書いてください"))
    }
}

/// Azure Speech の認証（API キーか、Microsoft Entra ID のアクセストークン）
public protocol AzureCredential: Sendable {
    /// リクエストに付けるヘッダー
    func headers() async throws -> [String: String]
    var summary: String { get async }
}

/// API キー（Ocp-Apim-Subscription-Key）
public struct AzureKeyCredential: AzureCredential {
    let key: String
    public let summary: String

    public init(key: String, source: String) {
        self.key = key
        self.summary = source
    }

    public func headers() async throws -> [String: String] { ["Ocp-Apim-Subscription-Key": key] }
}

/// Azure CLI（`az account get-access-token`）で取得する Microsoft Entra ID のトークン。期限の 5 分前に取り直す
public actor AzureCLICredential: AzureCredential {
    public static let resource = "https://cognitiveservices.azure.com"

    let runner: CommandRunner
    let now: @Sendable () -> Date
    private var cached: (token: String, expiry: Date)?

    public init(runner: CommandRunner = ProcessCommandRunner(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.runner = runner
        self.now = now
    }

    public nonisolated var summary: String { tr("Microsoft Entra ID (Azure CLI)", ja: "Microsoft Entra ID（Azure CLI）") }

    public func headers() async throws -> [String: String] {
        ["Authorization": "Bearer \(try await token())"]
    }

    func token() async throws -> String {
        if let c = cached, c.expiry.timeIntervalSince(now()) > 5 * 60 { return c.token }
        let r: CommandResult
        do {
            r = try await runner.run(["/usr/bin/env", "az", "account", "get-access-token",
                                      "--resource", Self.resource, "--output", "json"])
        } catch {
            throw Self.notAvailable(String(describing: error))
        }
        guard r.status == 0 else {
            throw Self.notAvailable(String(decoding: r.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        struct Output: Decodable {
            var accessToken: String
            var expires_on: Double?
        }
        guard let out = try? JSONDecoder().decode(Output.self, from: r.stdout), !out.accessToken.isEmpty else {
            throw Self.notAvailable(tr("unexpected output of az account get-access-token", ja: "az account get-access-token の出力が不正です"))
        }
        // expires_on がなければ 1 時間（Entra ID のトークンの最短の有効期間）とみなす
        let expiry = out.expires_on.map { Date(timeIntervalSince1970: $0) } ?? now().addingTimeInterval(3600)
        cached = (out.accessToken, expiry)
        return out.accessToken
    }

    static func notAvailable(_ detail: String) -> CappyError {
        CappyError.transcription(
            tr("No credentials for Azure Speech (\(AzureSettings.apiKeyVariable) is not set, no key in the keychain, and the Azure CLI could not get a token: \(detail))",
               ja: "Azure Speech の認証情報がありません（\(AzureSettings.apiKeyVariable) が未設定、キーチェーンにキーがなく、Azure CLI でもトークンを取得できません: \(detail)）"),
            hint: tr("Store the resource key with `security add-generic-password -s \(AzureSettings.keychainService) -a <endpoint host> -w`, set \(AzureSettings.apiKeyVariable), or run `az login`",
                     ja: "`security add-generic-password -s \(AzureSettings.keychainService) -a <エンドポイントのホスト名> -w` でリソースのキーをキーチェーンに保存するか、\(AzureSettings.apiKeyVariable) を設定するか、`az login` を実行してください"))
    }
}

/// 最初に使うときに AzureCredentials.resolve で認証情報を探す（設定の読み込みでは外部コマンドを動かさない）
public actor AzureDefaultCredential: AzureCredential {
    let endpoint: URL
    let variables: [String: String]
    let runner: CommandRunner
    private var resolved: AzureCredential?

    public init(endpoint: URL, variables: [String: String] = ProcessInfo.processInfo.environment,
                runner: CommandRunner = ProcessCommandRunner()) {
        self.endpoint = endpoint
        self.variables = variables
        self.runner = runner
    }

    public func credential() async -> AzureCredential {
        if let resolved { return resolved }
        let c = await AzureCredentials.resolve(endpoint: endpoint, variables: variables, runner: runner)
        resolved = c
        return c
    }

    public func headers() async throws -> [String: String] { try await credential().headers() }

    public var summary: String {
        get async { await credential().summary }
    }
}

public enum AzureCredentials {
    /// 認証情報を探す: 環境変数 AZURE_SPEECH_KEY → キーチェーン（cappy-azure-speech / エンドポイントのホスト名）→ Azure CLI
    public static func resolve(endpoint: URL, variables: [String: String] = ProcessInfo.processInfo.environment,
                               runner: CommandRunner = ProcessCommandRunner()) async -> AzureCredential {
        if let key = variables[AzureSettings.apiKeyVariable]?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            return AzureKeyCredential(key: key, source: tr("API key (\(AzureSettings.apiKeyVariable))", ja: "API キー（\(AzureSettings.apiKeyVariable)）"))
        }
        let host = endpoint.host ?? ""
        if let r = try? await runner.run(["/usr/bin/security", "find-generic-password",
                                          "-s", AzureSettings.keychainService, "-a", host, "-w"]), r.status == 0 {
            let key = String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                return AzureKeyCredential(key: key, source: tr("API key (keychain \(AzureSettings.keychainService) / \(host))", ja: "API キー（キーチェーン \(AzureSettings.keychainService) / \(host)）"))
            }
        }
        return AzureCLICredential(runner: runner)
    }
}

/// Azure の API のエラー応答
public struct AzureAPIError: RetryableError, CustomStringConvertible, Sendable {
    public var httpStatus: Int
    public var code: String?
    public var message: String

    public init(httpStatus: Int, code: String?, message: String) {
        self.httpStatus = httpStatus
        self.code = code
        self.message = message
    }

    public var description: String {
        "HTTP \(httpStatus)\(code.map { " \($0)" } ?? ""): \(message)"
    }

    public var isTransient: Bool {
        [408, 429, 500, 502, 503, 504].contains(httpStatus)
    }

    static func from(_ resp: HTTPResponse) -> AzureAPIError {
        // {"error": {"code": ..., "message": ..., "innererror": {...}}} と {"code": ..., "message": ...} の両方がある
        if let obj = try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any] {
            let e = (obj["error"] as? [String: Any]) ?? obj
            let inner = e["innererror"] as? [String: Any]
            let code = (inner?["code"] as? String) ?? (e["code"] as? String)
            if let m = (e["message"] as? String) ?? (inner?["message"] as? String) {
                return AzureAPIError(httpStatus: resp.status, code: code, message: m)
            }
        }
        let text = resp.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return AzureAPIError(httpStatus: resp.status, code: nil, message: text.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: resp.status) : String(text.prefix(500)))
    }
}
