import Foundation
import Testing
@testable import CappyKit

@Suite struct SetupEnvironmentTests {
    let path = URL(fileURLWithPath: "/tmp/cappy-test-config.toml")

    @Test func removingProfileKeepsOtherProfilesAndComments() throws {
        let existing = """
        # my settings
        [profiles.default]
        language = "ja-JP"  # keep

        [profiles.default.google]
        project_id = "old"

        # client profile
        [profiles.client.transcribe]
        provider = "none"

        [profiles."default".summary]
        auto = true
        """
        let text = SetupConfigFile.removingProfile("default", from: existing)
        #expect(text.contains("# my settings"))
        #expect(text.contains("# client profile"))
        #expect(!text.contains("project_id = \"old\""))
        #expect(!text.contains("auto = true"))
        let c = try CappyConfig.parse(text, path: path)
        #expect(Set(c.profiles.keys) == ["client"])
    }

    @Test func readsTheActiveGcloudConfiguration() throws {
        let dir = try TestSupport.tempDir()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("configurations"), withIntermediateDirectories: true)
        try "work\n".write(to: dir.appendingPathComponent("active_config"), atomically: true, encoding: .utf8)
        try "[core]\naccount = a@example.com\nproject = work-proj\n".write(to: dir.appendingPathComponent("configurations/config_work"), atomically: true, encoding: .utf8)
        try "[core]\nproject = default-proj\n".write(to: dir.appendingPathComponent("configurations/config_default"), atomically: true, encoding: .utf8)
        #expect(SetupEnvironment.gcloudProject(configDir: dir.path) == "work-proj")
        let env = SetupEnvironment.detect(variables: ["CLOUDSDK_CONFIG": dir.path, "AWS_CONFIG_FILE": dir.appendingPathComponent("none").path],
                                          home: dir.path)
        #expect(env.gcloudProject == "work-proj")
        #expect(env.gcloudProjectVariable == nil)
        #expect(env.gcloudConfigDir == dir.path)
        #expect(env.gcloudConfigFromEnvironment)
        #expect(env.gcloudConfigurations == [
            .init(name: "default", project: "default-proj"),
            .init(name: "work", project: "work-proj", account: "a@example.com", isActive: true),
        ])
        let fromEnv = SetupEnvironment.detect(variables: ["GOOGLE_CLOUD_PROJECT": "env-proj", "CLOUDSDK_CONFIG": dir.path], home: dir.path)
        #expect(fromEnv.gcloudProject == "env-proj")
        #expect(fromEnv.gcloudProjectVariable == "GOOGLE_CLOUD_PROJECT")
        // CLOUDSDK_ACTIVE_CONFIG_NAME は active_config より優先する
        let named = SetupEnvironment.detect(variables: ["CLOUDSDK_CONFIG": dir.path, "CLOUDSDK_ACTIVE_CONFIG_NAME": "default"], home: dir.path)
        #expect(named.gcloudProject == "default-proj")
    }

    @Test func gcloudConfigDirDefaultsToHome() throws {
        let dir = try TestSupport.tempDir()
        let env = SetupEnvironment.detect(variables: [:], home: dir.path)
        #expect(env.gcloudConfigDir == dir.appendingPathComponent(".config/gcloud").path)
        #expect(!env.gcloudConfigFromEnvironment)
        #expect(env.gcloudConfigurations.isEmpty)
    }

    @Test func detectsAWSProfiles() throws {
        let dir = try TestSupport.tempDir()
        let config = dir.appendingPathComponent("config")
        try """
        [default]
        region = us-east-1
        [profile work]
        sso_session = corp
        region = ap-northeast-1
        """.write(to: config, atomically: true, encoding: .utf8)
        let env = SetupEnvironment.detect(variables: ["AWS_CONFIG_FILE": config.path, "AWS_PROFILE": "work"], home: dir.path)
        #expect(env.awsProfiles == [.init(name: "default", region: "us-east-1"), .init(name: "work", region: "ap-northeast-1", usesSSO: true)])
        #expect(env.awsProfileFromEnvironment == "work")
        #expect(env.awsProfileVariable == "AWS_PROFILE")
        #expect(env.implicitAWSProfile == "work")
        #expect(env.implicitAWSRegion(profile: nil) == "ap-northeast-1")
        #expect(env.implicitAWSRegion(profile: "default") == "us-east-1")
        let legacy = SetupEnvironment.detect(variables: ["AWS_CONFIG_FILE": config.path, "AWS_DEFAULT_PROFILE": "default", "AWS_REGION": "eu-west-1"], home: dir.path)
        #expect(legacy.awsProfileVariable == "AWS_DEFAULT_PROFILE")
        #expect(legacy.implicitAWSRegion(profile: "work") == "eu-west-1")
    }

    @Test func bedrockScopeFollowsTheRegion() {
        #expect(ConfigValidation.bedrockScope(for: "ap-northeast-1") == "jp")
        #expect(ConfigValidation.bedrockScope(for: "us-west-2") == "us")
        #expect(ConfigValidation.bedrockScope(for: "eu-central-1") == "eu")
        #expect(ConfigValidation.bedrockScope(for: "ap-southeast-2") == "au")
        #expect(ConfigValidation.bedrockScope(for: "ap-south-1") == "apac")
        #expect(ConfigValidation.bedrockScope(for: "sa-east-1") == "global")
    }
}

@Suite struct TranscribeConfigLayoutTests {
    let path = URL(fileURLWithPath: "/tmp/x.toml")

    private func parse(_ text: String) throws -> Profile {
        try CappyConfig.parse(text, path: path).profile(named: "p")
    }

    @Test func serviceFollowsProviderAndModel() {
        #expect(Profile.transcriptionService(provider: "google", model: nil) == .gemini)
        #expect(Profile.transcriptionService(provider: "google", model: "gemini-3.5-transcribe") == .gemini)
        #expect(Profile.transcriptionService(provider: "google", model: "chirp_3") == .speech)
        #expect(Profile.transcriptionService(provider: "aws", model: nil) == .amazon)
        #expect(Profile.transcriptionService(provider: "none", model: nil) == .none)
    }

    @Test func speechToTextSettings() throws {
        let p = try parse("""
        [profiles.p.google]
        project_id = "proj"
        bucket = "b1"
        delete_remote_after = false

        [profiles.p.transcribe]
        provider = "google"
        model = "chirp_2"
        location = "eu"
        chunk_minutes = 30
        live_model = "live-x"
        diarization = false
        word_timestamps = false
        min_speakers = 2
        max_speakers = 4
        custom_vocabulary = ["cappy"]
        """)
        #expect(p.transcriptionService == .speech)
        #expect(p.google.projectID == "proj" && p.google.bucket == "b1" && !p.google.deleteRemoteAfter)
        #expect(p.google.model == "chirp_2")
        #expect(p.google.location == "eu")
        #expect(p.google.chunkMinutes == 30)
        #expect(p.google.minSpeakers == 2 && p.google.maxSpeakers == 4)
        // model / location / chunk_minutes はそのモデルのサービスだけに当てる
        #expect(p.gemini.model == "gemini-3.5-transcribe")
        #expect(p.gemini.location == "global")
        #expect(p.gemini.chunkMinutes == 14)
        // diarization などは、それを持つすべてのサービスに当てる
        #expect(!p.google.diarization && !p.gemini.diarization && !p.awsTranscribe.diarization)
        #expect(!p.google.wordTimestamps && !p.gemini.wordTimestamps)
        #expect(p.awsTranscribe.maxSpeakers == 4)
        #expect(p.gemini.liveModel == "live-x")
        #expect(p.gemini.customVocabulary == ["cappy"])
    }

    @Test func amazonTranscribeSettings() throws {
        let p = try parse("""
        [profiles.p.aws]
        region = "ap-northeast-1"
        bucket = "b2"
        delete_remote_after = false

        [profiles.p.transcribe]
        provider = "aws"
        diarization = false
        max_speakers = 5
        vocabulary_name = "terms"
        language_model_name = "lm"
        """)
        #expect(p.provider == "aws")
        #expect(p.transcriptionService == .amazon)
        #expect(p.aws == AWSSettings(profile: nil, region: "ap-northeast-1", bucket: "b2", deleteRemoteAfter: false))
        #expect(!p.awsTranscribe.diarization)
        #expect(p.awsTranscribe.maxSpeakers == 5)
        #expect(p.awsTranscribe.vocabularyName == "terms")
        #expect(p.awsTranscribe.languageModelName == "lm")
        // 要約は省略すると文字起こしと同じクラウド（Bedrock の既定のモデル）
        #expect(p.summaryProvider == "aws")
        #expect(p.summary.model == SummarySettings.defaultBedrockModel)
    }

    @Test func rejectsSettingsThatDoNotApply() {
        #expect(throws: CappyError.self) { try parse("[profiles.p.transcribe]\nprovider = \"aws\"\nmodel = \"chirp_3\"\n") }
        #expect(throws: CappyError.self) { try parse("[profiles.p.transcribe]\nprovider = \"aws\"\nlocation = \"us\"\n") }
        #expect(throws: CappyError.self) { try parse("[profiles.p.transcribe]\nprovider = \"aws\"\nmax_speakers = 31\n") }
        #expect(throws: CappyError.self) { try parse("[profiles.p.summary]\nprovider = \"vertex\"\n") }
        #expect {
            try parse("[profiles.p.transcribe]\nprovider = \"gemini\"\n")
        } throws: { error in
            (error as? CappyError)?.message.contains("google / aws / azure / local / none") == true
        }
    }
}

@Suite struct ExampleConfigTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// 設定例をそのまま読み込める
    @Test(arguments: ["config.example.toml", "config.example.ja.toml"])
    func examplesLoad(_ file: String) throws {
        let url = Self.root.appendingPathComponent(file)
        let c = try CappyConfig.load(from: url)
        #expect(c.profiles.count == 7)
        #expect(try c.profile(named: "default").transcriptionService == .gemini)
        #expect(try c.profile(named: "default").gemini.location == "global")
        #expect(try c.profile(named: "aws").transcriptionService == .amazon)
        #expect(try c.profile(named: "aws").summaryProvider == "aws")
        #expect(try c.profile(named: "client-a").google.location == "eu")
        #expect(try c.profile(named: "azure").transcriptionService == .azure)
        #expect(try c.profile(named: "azure").azureTranscribe.model == "MAI-Transcribe-2.5")
        #expect(try c.profile(named: "azure").summaryProvider == "google")
        #expect(try c.profile(named: "local-only").summaryProvider == "none")
        let onDevice = try c.profile(named: "on-device")
        #expect(onDevice.transcriptionService == .whisperKit)
        #expect(onDevice.summaryProvider == "local")
        #expect(onDevice.summary.model == "qwen3:30b")
    }
}
