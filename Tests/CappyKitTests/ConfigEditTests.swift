import Foundation
import Testing
@testable import CappyKit

@Suite struct ConfigFileEditorTests {
    let path = URL(fileURLWithPath: "/tmp/cappy-config-edit-test.toml")

    static let sample = """
    # top comment
    [profiles.default]
    language = "ja-JP"  # meeting language

    [profiles.default.transcribe]
    provider = "google"
    diarization = false

    # work profile
    [profiles.work]
    language = "en-US"
    """

    @Test func replacesAddsAndRemovesKeysKeepingTheRest() throws {
        var e = ConfigFileEditor(text: Self.sample)
        e.set(["profiles", "default"], "language", "\"en-US\"")
        e.set(["profiles", "default", "transcribe"], "model", "\"chirp_3\"")
        e.set(["profiles", "default", "summary"], "auto", "true")
        e.set(["profiles", "default", "transcribe"], "diarization", nil)
        let text = e.text
        #expect(text.hasPrefix("# top comment\n"))
        // 値の後ろのコメントは残す
        #expect(text.contains("language = \"en-US\"  # meeting language"))
        #expect(!text.contains("diarization"))
        // 新しい節は同じプロファイルの最後の節の後ろ（次の節の説明のコメントの前）に入る
        let summary = try #require(text.range(of: "[profiles.default.summary]"))
        let work = try #require(text.range(of: "# work profile"))
        #expect(summary.lowerBound < work.lowerBound)
        let c = try CappyConfig.parse(text, path: path)
        let p = try c.profile(named: "default")
        #expect(p.language == "en-US")
        #expect(p.google.model == "chirp_3")
        #expect(p.summary.auto)
        #expect(p.google.diarization)
        #expect(try c.profile(named: "work").language == "en-US")
    }

    @Test func removingTheLastKeyRemovesTheSection() {
        var e = ConfigFileEditor(text: Self.sample)
        e.set(["profiles", "work"], "language", nil)
        #expect(!e.text.contains("[profiles.work]"))
        #expect(e.text.contains("[profiles.default.transcribe]"))
    }

    @Test func newSectionGoesToTheEndForANewProfile() throws {
        var e = ConfigFileEditor(text: Self.sample)
        e.set(["profiles", "client"], "language", "\"fr-FR\"")
        e.set(["profiles", "client", "transcribe"], "provider", "\"none\"")
        let text = e.text
        #expect(text.hasSuffix("[profiles.client]\nlanguage = \"fr-FR\"\n\n[profiles.client.transcribe]\nprovider = \"none\"\n"))
        #expect(try CappyConfig.parse(text, path: path).profile(named: "client").provider == "none")
    }

    @Test func quotesUnusualKeysAndKeepsStringsWithHashes() {
        #expect(ConfigFileEditor.quoteKey("my profile") == "\"my profile\"")
        #expect(ConfigFileEditor.trailingComment("bucket = \"a#b\"  # note") == "  # note")
        #expect(ConfigFileEditor.trailingComment("bucket = \"a#b\"") == "")
        #expect(ConfigFileEditor.keyName("  \"model\" = \"x\"") == "model")
        #expect(ConfigFileEditor.keyName("transcribe.model = \"x\"") == nil)
    }

    @Test func verifyReportsKeysWrittenAsDottedKeys() throws {
        let text = """
        [profiles.default]
        transcribe.provider = "aws"
        """
        let table = try #require(try TOML.parse(text)["profiles"]?["default"]?.table)
        var d = ProfileDraft(name: "default", table: table)
        #expect(d.provider == "aws")
        d.changeProvider(to: "none")
        #expect(throws: CappyError.self) { try d.apply(to: text) }
    }
}

@Suite struct ProfileDraftTests {
    let path = URL(fileURLWithPath: "/tmp/cappy-profile-draft-test.toml")

    @Test func newProfileInANewFile() throws {
        var d = ProfileDraft.newProfile(name: "default", environment: SetupEnvironment(gcloudProject: "proj-1"))
        d[.googleBucket] = "my-bucket"
        let text = try d.apply(to: nil)
        #expect(text.hasPrefix("# cappy config (created by `cappy config edit`"))
        let p = try CappyConfig.parse(text, path: path).profile(named: "default")
        #expect(p.provider == "google")
        #expect(p.transcriptionService == .gemini)
        #expect(p.google.projectID == "proj-1")
        #expect(p.google.bucket == "my-bucket")
        #expect(p.summary.auto)
    }

    @Test func writesOnlyTheChangedKeys() throws {
        let text = ConfigFileEditorTests.sample
        let table = try #require(try TOML.parse(text)["profiles"]?["default"]?.table)
        var d = ProfileDraft(name: "default", table: table)
        #expect(!d.isModified)
        d[.outputDir] = "~/rec"
        #expect(d.changedKeys == [.outputDir])
        let out = try d.apply(to: text)
        // ここで扱わない設定（diarization）と、ほかのプロファイルはそのまま
        #expect(out.contains("diarization = false"))
        #expect(out.contains("[profiles.work]"))
        #expect(out.contains("output_dir = \"~/rec\""))
    }

    @Test func changingTheProviderClearsSettingsOfTheOldOne() {
        var d = ProfileDraft.newProfile(name: "p", environment: SetupEnvironment())
        d[.summaryModel] = "claude-opus-5-5"
        d.changeProvider(to: "aws")
        #expect(d[.transcribeModel] == nil)
        #expect(d[.transcribeLocation] == nil)
        #expect(d[.summaryModel] == nil)
        #expect(d.summaryProvider == "aws")
        d.changeProvider(to: "azure")
        #expect(d.summaryProvider == "none")
        d.changeProvider(to: "local")
        #expect(d[.transcribeModel] == "whisperkit")
    }

    @Test func switchingBetweenGeminiAndSpeechResetsTheLocation() {
        var d = ProfileDraft.newProfile(name: "p", environment: SetupEnvironment())
        #expect(d[.transcribeLocation] == "global")
        d[.transcribeLiveModel] = "gemini-x-live"
        d.changeTranscribeModel(to: "chirp_3")
        #expect(d.transcriptionService == .speech)
        #expect(d[.transcribeLocation] == "us")
        #expect(d[.transcribeLiveModel] == nil)
        d.changeTranscribeModel(to: nil)
        #expect(d.transcriptionService == .gemini)
        #expect(d[.transcribeLocation] == "global")
    }

    @Test func changingTheSummaryProviderClearsTheModel() {
        var d = ProfileDraft.newProfile(name: "p", environment: SetupEnvironment())
        d[.summaryModel] = "gemini-4-hydrogen"
        d.changeSummaryProvider(to: "local")
        #expect(d[.summaryModel] == nil)
        d.changeSummaryProvider(to: "none")
        #expect(d.bool(.summaryAuto) == nil)
    }
}

@Suite struct ConfigEditorTests {
    private func move(_ e: inout ConfigEditor, to field: ConfigEditor.Field) throws {
        for _ in 0..<60 where e.currentRow != .field(field) { _ = e.handle(.down) }
        if e.currentRow != .field(field) {
            for _ in 0..<60 where e.currentRow != .field(field) { _ = e.handle(.up) }
        }
        try #require(e.currentRow == .field(field))
    }

    private func pick(_ e: inout ConfigEditor, _ value: String?) throws {
        let p = try #require(e.picker)
        let options = e.filteredOptions(p)
        let i = try #require(options.firstIndex { $0.kind == .value && $0.value == value })
        for _ in 0..<options.count { _ = e.handle(.up) }
        for _ in 0..<i { _ = e.handle(.down) }
        #expect(e.handle(.enter) == nil)
        #expect(e.picker == nil)
    }

    @Test func createsTheFirstProfileWithBucketsFromTheAPI() throws {
        var e = ConfigEditor(text: nil, path: "/tmp/x.toml", environment: SetupEnvironment(gcloudProject: "proj-1"))
        #expect(e.draft?.name == "default")
        #expect(e.draft?[.googleProject] == "proj-1")
        try move(&e, to: .googleBucket)
        #expect(e.pendingLoad() == .gcsBuckets(project: "proj-1"))
        #expect(e.pendingLoad() == nil) // 取得中は頼み直さない
        _ = e.handle(.enter)
        #expect(e.options(for: .googleBucket).contains { $0.kind == .status })
        e.setList(key: ConfigListRequest.gcsBuckets(project: "proj-1").key, .success([ConfigChoice("b1", "us"), ConfigChoice("b2")]))
        try pick(&e, "b2")
        #expect(e.draft?[.googleBucket] == "b2")

        guard case .save(let text)? = e.handle(.char("s")) else {
            Issue.record("expected save")
            return
        }
        let p = try CappyConfig.parse(text, path: URL(fileURLWithPath: "/tmp/x.toml")).profile(named: "default")
        #expect(p.google.bucket == "b2")
        e.didSave(backup: nil)
        #expect(e.screen == .profiles)
        #expect(e.profileNames == ["default"])
        #expect(e.savedProfiles.map(\.name) == ["default"])
        #expect(e.text == text)
    }

    @Test func awsProfileCanBeLeftToAWS_PROFILE() throws {
        let text = """
        [profiles.p.transcribe]
        provider = "aws"

        [profiles.p.aws]
        profile = "default"
        bucket = "b"
        """
        var env = SetupEnvironment(awsProfiles: [.init(name: "default", region: "us-east-1"), .init(name: "work", region: "ap-northeast-1", usesSSO: true)],
                                   awsProfileFromEnvironment: "work")
        env.awsProfileVariable = "AWS_PROFILE"
        var e = ConfigEditor(text: text, path: "/tmp/x.toml", environment: env, initialProfile: "p")
        try move(&e, to: .awsProfile)
        _ = e.handle(.enter)
        let options = e.options(for: .awsProfile)
        #expect(options.first?.value == nil)
        #expect(options.first?.label.contains("AWS_PROFILE=work") == true)
        #expect(options.contains { $0.value == "work" && $0.label.contains("SSO") })
        try pick(&e, nil)
        #expect(e.draft?[.awsProfile] == nil)
        // 未設定なら AWS_PROFILE のプロファイルの region を候補の先頭にする
        #expect(e.presets(for: .awsRegion).first?.value == "ap-northeast-1")
        guard case .save(let out)? = e.handle(.char("s")) else {
            Issue.record("expected save")
            return
        }
        #expect(!out.contains("profile = "))
        #expect(out.contains("bucket = \"b\""))
    }

    @Test func manualEntryIsValidated() throws {
        var e = ConfigEditor(text: nil, path: "/tmp/x.toml", environment: SetupEnvironment())
        _ = e.handle(.char("x")) // 何もしない
        try move(&e, to: .provider)
        _ = e.handle(.enter)
        try pick(&e, "aws")
        try move(&e, to: .awsRegion)
        _ = e.handle(.enter)
        _ = e.handle(.end)
        #expect(e.filteredOptions(try #require(e.picker)).last?.kind == .manual)
        _ = e.handle(.enter)
        #expect(e.editing?.target == .field(.awsRegion))
        for c in "tokyo" { _ = e.handle(.char(String(c))) }
        _ = e.handle(.enter)
        #expect(e.editing?.error != nil)
        _ = e.handle(.clearLine)
        for c in "eu-west-1" { _ = e.handle(.char(String(c))) }
        _ = e.handle(.enter)
        #expect(e.editing == nil)
        #expect(e.draft?[.awsRegion] == "eu-west-1")
    }

    @Test func typingFiltersThePicker() throws {
        var e = ConfigEditor(text: nil, path: "/tmp/x.toml", environment: SetupEnvironment())
        try move(&e, to: .language)
        _ = e.handle(.enter)
        _ = e.handle(.char("e"))
        _ = e.handle(.char("n"))
        let values = e.filteredOptions(try #require(e.picker)).filter { $0.kind == .value }.compactMap(\.value)
        #expect(values.contains("en-US"))
        #expect(!values.contains("ja-JP"))
        _ = e.handle(.enter)
        #expect(e.draft?[.language] == values.first)
    }

    @Test func summaryModelsComeFromTheCatalog() throws {
        let text = """
        [profiles.default.google]
        project_id = "p1"
        bucket = "b1"
        """
        var e = ConfigEditor(text: text, path: "/tmp/x.toml", environment: SetupEnvironment(), initialProfile: "default")
        try move(&e, to: .summaryModel)
        guard case .summaryModels(let profile)? = e.pendingLoad() else {
            Issue.record("expected a summary model request")
            return
        }
        #expect(profile.summaryProjectID == "p1")
        let key = ConfigListRequest.summaryModels(profile).key
        e.setList(key: key, .success([ConfigChoice("claude-opus-5-5", "Claude Opus 5.5")]))
        _ = e.handle(.enter)
        try pick(&e, "claude-opus-5-5")
        #expect(e.draft?[.summaryModel] == "claude-opus-5-5")
        // 取得に失敗したら、開き直したときに取り直す
        e.setList(key: key, .failure(CappyError.transcription("boom")))
        #expect(e.options(for: .summaryModel).contains { $0.kind == .status && $0.label.contains("boom") })
        _ = e.handle(.enter)
        #expect(e.pendingLoad() != nil)
    }

    @Test func deletesAProfileAfterConfirmation() throws {
        let text = ConfigFileEditorTests.sample
        var e = ConfigEditor(text: text, path: "/tmp/x.toml", environment: SetupEnvironment())
        #expect(e.screen == .profiles)
        #expect(e.profileNames == ["default", "work"])
        _ = e.handle(.down)
        _ = e.handle(.char("d"))
        #expect(e.confirm != nil)
        guard case .save(let out)? = e.handle(.char("y")) else {
            Issue.record("expected save")
            return
        }
        #expect(!out.contains("[profiles.work]"))
        e.didSave(backup: "config.toml.bak")
        #expect(e.profileNames == ["default"])
    }

    @Test func leavingWithChangesAsksFirst() throws {
        var e = ConfigEditor(text: ConfigFileEditorTests.sample, path: "/tmp/x.toml", environment: SetupEnvironment())
        _ = e.handle(.enter) // default を開く
        #expect(e.screen == .form)
        try move(&e, to: .summaryAuto)
        _ = e.handle(.enter)
        #expect(e.draft?.bool(.summaryAuto) == true)
        _ = e.handle(.escape)
        #expect(e.confirm != nil)
        _ = e.handle(.char("n"))
        #expect(e.screen == .form)
        _ = e.handle(.escape)
        _ = e.handle(.char("y"))
        #expect(e.screen == .profiles)
        #expect(e.draft == nil)
    }

    @Test func newProfileNeedsAnUnusedName() throws {
        var e = ConfigEditor(text: ConfigFileEditorTests.sample, path: "/tmp/x.toml", environment: SetupEnvironment())
        _ = e.handle(.char("n"))
        for c in "work" { _ = e.handle(.char(String(c))) }
        _ = e.handle(.enter)
        #expect(e.editing?.error != nil)
        _ = e.handle(.char("2"))
        _ = e.handle(.enter)
        #expect(e.screen == .form)
        #expect(e.draft?.name == "work2")
        #expect(e.draft?.isNew == true)
    }

    @Test func rendersWithinTheScreen() throws {
        var e = ConfigEditor(text: nil, path: "/tmp/x.toml", environment: SetupEnvironment())
        try move(&e, to: .language)
        _ = e.handle(.enter)
        let (lines, _) = e.render(width: 80, height: 20)
        #expect(lines.count == 20)
        #expect(lines.allSatisfy { DisplayWidth.of($0.text) <= 80 })
    }
}

@Suite struct ConfigReportTests {
    @Test func marksDefaultsAndEnvironmentValues() throws {
        let text = """
        [profiles.p.transcribe]
        provider = "aws"
        diarization = false
        """
        let table = try TOML.parse(text)["profiles"]?["p"]?.table
        let p = try CappyConfig.parse(text, path: URL(fileURLWithPath: "/tmp/x.toml")).profile(named: "p")
        var env = SetupEnvironment(awsProfiles: [.init(name: "work", region: "ap-northeast-1")], awsProfileFromEnvironment: "work")
        env.awsProfileVariable = "AWS_PROFILE"
        let entries = ConfigReport.entries(profile: p, table: table, environment: env)
        func entry(_ k: String) -> ConfigReport.Entry? { entries.first { $0.key == k } }
        #expect(entry("transcribe.provider")?.note == nil)
        #expect(entry("language")?.note != nil)
        #expect(entry("aws.profile")?.value == "\"work\"")
        #expect(entry("aws.profile")?.note == "AWS_PROFILE")
        #expect(entry("aws.region")?.value == "\"ap-northeast-1\"")
        #expect(entry("aws.bucket")?.value == nil)
        #expect(entry("transcribe.diarization")?.value == "false")
        let rendered = ConfigReport.render(profile: p, table: table, environment: env)
        #expect(rendered.hasPrefix("[profiles.p]"))
    }
}

@Suite struct ConfigCatalogTests {
    @Test func parsesGoogleProjectsAndBuckets() throws {
        let projects = try ConfigCatalog.parseProjects(Data("""
        {"projects":[{"projectId":"a-1","name":"Alpha"},{"projectId":"b-2","name":"b-2"}],"nextPageToken":"t"}
        """.utf8))
        #expect(projects.projects == [ConfigChoice("a-1", "Alpha"), ConfigChoice("b-2")])
        #expect(projects.next == "t")
        let buckets = try ConfigCatalog.parseGCSBuckets(Data("""
        {"items":[{"name":"rec","location":"US"}]}
        """.utf8))
        #expect(buckets.buckets == [ConfigChoice("rec", "us")])
        #expect(buckets.next == nil)
    }

    @Test func picksTheGeminiTranscriptionModels() throws {
        let data = Data("""
        {"publisherModels":[
          {"name":"publishers/google/models/gemini-3.5-transcribe","displayName":"Gemini 3.5 Transcribe"},
          {"name":"publishers/google/models/gemini-3.5-transcribe-live"},
          {"name":"publishers/google/models/gemini-4-hydrogen"},
          {"name":"publishers/google/models/gemini-2.5-transcribe","launchStage":"DEPRECATED"}
        ]}
        """.utf8)
        #expect(try ConfigCatalog.parseTranscribeModels(data, live: false).models == [ConfigChoice("gemini-3.5-transcribe", "Gemini 3.5 Transcribe")])
        #expect(try ConfigCatalog.parseTranscribeModels(data, live: true).models.map(\.value) == ["gemini-3.5-transcribe-live"])
    }

    @Test func parsesS3Buckets() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ListAllMyBucketsResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
          <Owner><ID>x</ID></Owner>
          <Buckets>
            <Bucket><Name>rec-tokyo</Name><CreationDate>2025-01-01T00:00:00.000Z</CreationDate><BucketRegion>ap-northeast-1</BucketRegion></Bucket>
            <Bucket><Name>other</Name><CreationDate>2025-01-01T00:00:00.000Z</CreationDate></Bucket>
          </Buckets>
          <ContinuationToken>next-page</ContinuationToken>
        </ListAllMyBucketsResult>
        """
        let page = ConfigCatalog.parseS3Buckets(Data(xml.utf8))
        #expect(page.buckets == [ConfigChoice("rec-tokyo", "ap-northeast-1"), ConfigChoice("other")])
        #expect(page.next == "next-page")
    }
}
