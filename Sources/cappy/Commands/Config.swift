import ArgumentParser
import CappyKit
import Darwin
import Foundation

/// 設定ファイル（~/.config/cappy/config.toml）の表示と編集
struct ConfigCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: tr("Show or edit the config file", ja: "設定ファイルを表示・編集する"),
        discussion: tr("""
        Config file: ~/.config/cappy/config.toml (override with CAPPY_CONFIG)
        """, ja: """
        設定ファイル: ~/.config/cappy/config.toml（CAPPY_CONFIG で変更可）
        """),
        subcommands: [ConfigShow.self, ConfigEdit.self],
        defaultSubcommand: ConfigShow.self
    )
}

/// 各プロファイルで実際に使う設定を表示する
struct ConfigShow: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: tr("Show the settings of each profile", ja: "各プロファイルの設定を表示する"),
        discussion: tr("""
        Prints the settings that are actually used, including default values and the values taken from
        the environment (AWS_PROFILE, AWS_REGION, CLOUDSDK_CONFIG, ...), marked with a comment.
        Settings written in the file but not listed here (diarization, custom_vocabulary, ...) are printed as they are.
        """, ja: """
        既定値や環境変数（AWS_PROFILE・AWS_REGION・CLOUDSDK_CONFIG など）から決まる値も含めて、実際に使う設定を表示します。
        既定値や環境変数から決まった値には、その旨をコメントで付けます。
        ここで扱わない設定（diarization・custom_vocabulary など）も、ファイルに書いてあればそのまま表示します。
        """)
    )

    @Option(help: ArgumentHelp(tr("Show only this profile", ja: "このプロファイルだけを表示する")),
            completion: .custom { _, _, _ in CompletionCandidates.profiles() })
    var profile: String?

    @Flag(help: ArgumentHelp(tr("Print the config file as it is", ja: "設定ファイルをそのまま表示する")))
    var raw = false

    @Flag(help: ArgumentHelp(tr("Print only the path of the config file", ja: "設定ファイルのパスだけを表示する")))
    var path = false

    func run() throws {
        let file = CappyConfig.defaultPath
        if path {
            print(file.path)
            return
        }
        if raw {
            guard FileManager.default.fileExists(atPath: file.path) else {
                throw CappyError.usage(tr("No config file found: \(file.path)", ja: "設定ファイルがありません: \(file.path)"),
                                       hint: tr("Create it with `cappy config edit`", ja: "`cappy config edit` で作成できます"))
            }
            do {
                FileHandle.standardOutput.write(try Data(contentsOf: file))
            } catch {
                throw CappyError.usage(tr("Cannot read the config file: \(file.path): \(error.localizedDescription)", ja: "設定ファイルを読めません: \(file.path): \(error.localizedDescription)"))
            }
            return
        }
        let config = try CappyConfig.load()
        let text = config.fileExists ? (try? String(contentsOf: file, encoding: .utf8)) : nil
        let doc = text.flatMap { try? TOML.parse($0) }
        let env = SetupEnvironment.detect()
        var names = config.profiles.keys.sorted { a, b in
            if (a == "default") != (b == "default") { return a == "default" }
            return a < b
        }
        if let profile {
            _ = try config.profile(named: profile)
            names = [profile]
        }
        var blocks = [ConfigReport.header(config: config, environment: env).joined(separator: "\n")]
        if names.isEmpty {
            blocks.append(tr("# No profiles. Create one with `cappy config edit`.", ja: "# プロファイルがありません。`cappy config edit` で作成できます。"))
            // 設定ファイルがなくても default は既定値で使える
            blocks.append(ConfigReport.render(profile: Profile(name: "default"), table: nil, environment: env))
        }
        for name in names {
            let p = try config.profile(named: name)
            blocks.append(ConfigReport.render(profile: p, table: doc?["profiles"]?[name]?.table, environment: env))
        }
        print(blocks.joined(separator: "\n\n"))
    }
}

/// 全画面で設定ファイルを編集する
struct ConfigEdit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "edit",
        abstract: tr("Edit the config file on a full screen (creates it if needed)", ja: "全画面で設定ファイルを編集する（なければ作成する）"),
        discussion: tr("""
        Choose a profile, then the service to transcribe and summarize with. When you choose Google Cloud, AWS or Azure,
        the projects, buckets and models available there are listed so that you can pick one
        (Google uses Application Default Credentials and the gcloud configuration in CLOUDSDK_CONFIG or ~/.config/gcloud;
        AWS uses the profiles in ~/.aws/config, and AWS_PROFILE / AWS_REGION when no profile or Region is set).
        Values that are not in a list can be entered directly.

        Only the settings you change are rewritten; other settings and comments are left as they are
        (the previous file is kept as config.toml.bak). Credentials are never written.
        """, ja: """
        プロファイルを選び、文字起こしと要約に使うサービスを選びます。Google Cloud・AWS・Azure を選ぶと、
        そこで使えるプロジェクト・バケット・モデルを一覧から選べます
        （Google はアプリケーションデフォルト認証情報と、CLOUDSDK_CONFIG または ~/.config/gcloud の gcloud の構成を、
        AWS は ~/.aws/config のプロファイルと、プロファイルやリージョンを書かなければ AWS_PROFILE / AWS_REGION を使います）。
        一覧にない値は直接入力できます。

        変更した設定だけを書き換え、ほかの設定やコメントはそのまま残します（元のファイルは config.toml.bak に残します）。
        認証情報は書き込みません。
        """)
    )

    @Option(help: ArgumentHelp(tr("Profile to edit (created if it does not exist)", ja: "編集するプロファイル（なければ作成する）")),
            completion: .custom { _, _, _ in CompletionCandidates.profiles() })
    var profile: String?

    @Flag(help: ArgumentHelp(tr("Draw the symbols with ASCII (also CAPPY_TUI_ASCII=1)", ja: "記号を ASCII で描く（CAPPY_TUI_ASCII=1 でも可）")))
    var ascii = false

    func run() async throws {
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 else {
            throw CappyError.usage(tr("cappy config edit needs a terminal", ja: "cappy config edit はターミナルで実行してください"),
                                   hint: tr("Edit \(CappyConfig.defaultPath.path) directly, or see the settings with `cappy config show`", ja: "\(CappyConfig.defaultPath.path) を直接編集するか、`cappy config show` で設定を確認してください"))
        }
        if let profile, let problem = ConfigValidation.profileName(profile) {
            throw CappyError.usage(tr("Invalid profile name: \(profile) (\(problem))", ja: "プロファイル名が不正です: \(profile)（\(problem)）"))
        }
        let path = CappyConfig.defaultPath
        var existing: String?
        if FileManager.default.fileExists(atPath: path.path) {
            do {
                existing = try String(contentsOf: path, encoding: .utf8)
            } catch {
                throw CappyError.usage(tr("Cannot read the config file: \(path.path): \(error.localizedDescription)", ja: "設定ファイルを読めません: \(path.path): \(error.localizedDescription)"))
            }
            // 書式が壊れたファイルを書き換えると、どこが悪いのか分かりにくくなるため先に直してもらう
            _ = try CappyConfig.parse(existing ?? "", path: path)
        }
        let env = SetupEnvironment.detect()
        let editor = ConfigEditor(text: existing, path: path.path, environment: env, initialProfile: profile)
        let asciiEnv = ProcessInfo.processInfo.environment["CAPPY_TUI_ASCII"] ?? ""
        let screen = ConfigEditorScreen(editor: editor, path: path,
                                        ascii: ascii || !["", "0", "false", "no"].contains(asciiEnv.lowercased()))
        let result = try await screen.run()

        // 保存したプロファイルを使い始めるまでの手順
        guard !result.savedProfiles.isEmpty else { return }
        var out = ""
        for d in result.savedProfiles {
            let steps = ConfigEditor.nextSteps(for: d, environment: env)
            out += tr("\nNext steps for profile \(d.name):\n", ja: "\nプロファイル \(d.name) の次の手順:\n")
            out += steps.enumerated().map { "  \($0.offset + 1). \($0.element)\n" }.joined()
        }
        FileHandle.standardOutput.write(Data(out.utf8))
    }
}

/// 以前の `cappy init`。`cappy config edit` に置き換えた（互換のために残す）
struct Init: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: tr("Same as `cappy config edit` (kept for compatibility)", ja: "`cappy config edit` と同じ（互換のために残しています）"),
        shouldDisplay: false
    )

    @Option(help: ArgumentHelp(tr("Profile to edit", ja: "編集するプロファイル")))
    var profile: String?

    func run() async throws {
        FileHandle.standardError.write(Data(tr("`cappy init` is now `cappy config edit`.\n", ja: "`cappy init` は `cappy config edit` になりました。\n").utf8))
        let edit = try ConfigEdit.parse(profile.map { ["--profile", $0] } ?? [])
        try await edit.run()
    }
}

// MARK: - 画面

/// 代替スクリーンで ConfigEditor を動かす。キー入力と描画は専用のスレッドで行い、一覧の取得と保存はタスクで行う
final class ConfigEditorScreen: @unchecked Sendable {
    struct Result {
        var savedProfiles: [ProfileDraft]
    }

    private let lock = NSLock()
    private var editor: ConfigEditor
    private let path: URL
    private var frameWriter: TUIFrameWriter
    private var parser = TUIKeyParser()
    private var dirty = true
    private var finished = false
    private var original = termios()
    private var termSource: DispatchSourceSignal?

    init(editor: ConfigEditor, path: URL, ascii: Bool) {
        self.editor = editor
        self.path = path
        frameWriter = TUIFrameWriter(ascii: ascii)
    }

    func run() async throws -> Result {
        try open()
        defer { close() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let t = Thread { [self] in
                loop()
                c.resume()
            }
            t.name = "dev.cappy.config"
            t.start()
        }
        return lock.withLock { Result(savedProfiles: editor.savedProfiles) }
    }

    private func open() throws {
        guard tcgetattr(STDIN_FILENO, &original) == 0 else {
            throw CappyError.usage(tr("Cannot configure the terminal", ja: "端末を設定できません"))
        }
        var raw = original
        // 行単位の入力・エコー・Ctrl-C のシグナルをやめる（Ctrl-C はキーとして読み、保存せずに終える）
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else {
            throw CappyError.usage(tr("Cannot configure the terminal", ja: "端末を設定できません"))
        }
        // 代替スクリーンに切り替え、カーソルを隠し、行末での折り返しを止める
        write("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?7l")
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        src.setEventHandler { [weak self] in self?.lock.withLock { self?.finished = true } }
        src.resume()
        termSource = src
    }

    private func close() {
        termSource?.cancel()
        termSource = nil
        write("\u{1B}[0m\u{1B}[?7h\u{1B}[?25h\u{1B}[?1049l")
        tcsetattr(STDIN_FILENO, TCSANOW, &original)
    }

    private func loop() {
        var buffer = [UInt8](repeating: 0, count: 256)
        var lastSize = (0, 0)
        while !lock.withLock({ finished }) {
            let size = Self.terminalSize()
            let redraw = lock.withLock { () -> Bool in
                if size != lastSize { dirty = true }
                defer { dirty = false }
                return dirty
            }
            lastSize = size
            if redraw { draw(width: size.0, height: size.1) }

            var fds = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&fds, 1, 50)
            if ready > 0 {
                let n = read(STDIN_FILENO, &buffer, buffer.count)
                if n <= 0 { return } // 端末が閉じられた
                for b in buffer[0..<n] {
                    if let key = lock.withLock({ parser.feed(b) }) { dispatch(key) }
                }
            } else if ready == 0 {
                if let key = lock.withLock({ parser.timeout() }) { dispatch(key) }
            }
        }
    }

    private func dispatch(_ key: TUIKey) {
        let (action, load): (ConfigEditor.Action?, ConfigListRequest?) = lock.withLock {
            dirty = true
            let a = editor.handle(key)
            return (a, editor.pendingLoad())
        }
        if let load { fetch(load) }
        switch action {
        case .quit?:
            lock.withLock { finished = true }
        case .load(let r)?:
            fetch(r)
        case .save(let text)?:
            save(text)
        case nil:
            break
        }
    }

    /// 一覧を取得して、終わったら画面に反映する（取得中も操作できる）
    private func fetch(_ request: ConfigListRequest) {
        Task.detached { [weak self] in
            let result: Swift.Result<[ConfigChoice], Error>
            do {
                result = .success(try await ConfigCatalog.fetch(request))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.lock.withLock {
                self.editor.setList(key: request.key, result)
                self.dirty = true
            }
        }
    }

    /// 設定ファイルを書き込む（元のファイルは .bak に残す）
    private func save(_ text: String) {
        let path = self.path
        var backup: String?
        do {
            try FileSecurity.createPrivateDirectory(path.deletingLastPathComponent())
            if FileManager.default.fileExists(atPath: path.path) {
                let b = path.appendingPathExtension("bak")
                try? FileManager.default.removeItem(at: b)
                try FileManager.default.copyItem(at: path, to: b)
                FileSecurity.makePrivate(b)
                backup = b.lastPathComponent
            }
            try FileSecurity.writeAtomically(Data(text.utf8), to: path)
        } catch {
            let message = tr("Cannot write the config file: \(path.path): \(error.localizedDescription)", ja: "設定ファイルを書き込めません: \(path.path): \(error.localizedDescription)")
            lock.withLock {
                editor.didFailSave(message)
                dirty = true
            }
            return
        }
        lock.withLock {
            editor.didSave(backup: backup)
            dirty = true
        }
    }

    private func draw(width terminalWidth: Int, height: Int) {
        let width = TUIFrameWriter.contentWidth(terminalWidth)
        let screen = lock.withLock { editor.render(width: width, height: height) }
        let frame = frameWriter.frame(screen.lines, cursor: screen.cursor.map { TUIFrameWriter.Cursor(row: $0.row, column: $0.column) },
                                      width: terminalWidth, height: height)
        if let frame { write(frame) }
    }

    private static func terminalSize() -> (Int, Int) {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 {
            return (Int(ws.ws_col), Int(ws.ws_row))
        }
        return (80, 24)
    }

    private func write(_ s: String) {
        FileHandle.standardOutput.write(Data(s.utf8))
    }
}
