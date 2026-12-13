import Foundation

/// 設定ファイル（TOML）のキーを、ほかの行（コメント・空行・ほかの節）を残したまま書き換える。
///
/// `[a.b]` の節の中の `key = value` の行を置き換え・追加・削除する。
/// 節がなければ、同じプロファイルの最後の節の後ろ（なければファイルの末尾）に作る。
/// 親の節にドット区切りで書いたキー（`[profiles.x]` の `transcribe.provider = …`）は書き換えられないため、
/// 呼び出し側は書き換えた後の内容を読み直して確かめる（`ConfigFileEditor.verify`）。
public struct ConfigFileEditor: Sendable {
    public private(set) var lines: [String]

    public init(text: String) {
        var l = text.components(separatedBy: "\n")
        // 末尾の改行で空の要素ができるので、書き出すときに付け直す
        if l.last == "" { l.removeLast() }
        lines = l
    }

    public var text: String {
        var out = lines
        while let last = out.last, last.trimmingCharacters(in: .whitespaces).isEmpty { out.removeLast() }
        return out.joined(separator: "\n") + "\n"
    }

    /// key を value（TOML の値として書く文字列。nil なら削除）にする
    public mutating func set(_ section: [String], _ key: String, _ value: String?) {
        let sections = Self.sectionRanges(lines)
        if let s = sections.first(where: { $0.path == section }) {
            if let i = s.body.first(where: { Self.keyName(lines[$0]) == key }) {
                if let value {
                    lines[i] = Self.leadingWhitespace(lines[i]) + "\(Self.quoteKey(key)) = \(value)" + Self.trailingComment(lines[i])
                } else {
                    lines.remove(at: i)
                    removeIfEmpty(section)
                }
                return
            }
            guard let value else { return }
            // 節の最後のキーの行の後ろ（キーがなければ見出しの直後）に足す
            let last = s.body.last(where: { Self.keyName(lines[$0]) != nil }) ?? s.header
            lines.insert("\(Self.quoteKey(key)) = \(value)", at: last + 1)
            return
        }
        guard let value else { return }
        let block = ["[\(section.map(Self.quoteKey).joined(separator: "."))]", "\(Self.quoteKey(key)) = \(value)"]
        // 同じプロファイル（profiles.<name>）の節があれば、その最後の節の後ろに置く
        let owner = Array(section.prefix(2))
        if section.count >= 2, let lastOwned = sections.last(where: { Array($0.path.prefix(2)) == owner }) {
            var end = lastOwned.end
            // 節の末尾のコメント・空行は次の節の説明であることが多いので、その前に入れる
            while end > lastOwned.header + 1, Self.isBlankOrComment(lines[end - 1]) { end -= 1 }
            lines.insert(contentsOf: [""] + block, at: end)
            return
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        if !lines.isEmpty { lines.append("") }
        lines += block
    }

    /// プロファイル（[profiles.<name>] と [profiles.<name>.*]）を取り除く
    public mutating func removeProfile(_ name: String) {
        self = ConfigFileEditor(text: SetupConfigFile.removingProfile(name, from: lines.joined(separator: "\n")))
    }

    /// 節にキーもコメントもなくなったら見出しごと消す
    private mutating func removeIfEmpty(_ section: [String]) {
        guard let s = Self.sectionRanges(lines).first(where: { $0.path == section }) else { return }
        guard s.body.allSatisfy({ lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }) else { return }
        var start = s.header
        // 見出しの直前の空行も 1 行消す
        if start > 0, lines[start - 1].trimmingCharacters(in: .whitespaces).isEmpty { start -= 1 }
        lines.removeSubrange(start..<s.end)
    }

    // MARK: - 行の解釈

    struct SectionRange {
        var path: [String]
        /// 見出しの行
        var header: Int
        /// 次の見出しの行（なければ行数）
        var end: Int
        var body: Range<Int> { (header + 1)..<end }
    }

    static func sectionRanges(_ lines: [String]) -> [SectionRange] {
        var result: [SectionRange] = []
        for (i, line) in lines.enumerated() {
            guard let path = SetupConfigFile.headerPath(Substring(line)) else { continue }
            if !result.isEmpty { result[result.count - 1].end = i }
            result.append(SectionRange(path: path, header: i, end: lines.count))
        }
        return result
    }

    static func isBlankOrComment(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.hasPrefix("#")
    }

    /// `key = value` の行ならキー（ドット区切りのキーは nil）
    static func keyName(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.hasPrefix("#"), !t.hasPrefix("["), let eq = t.firstIndex(of: "=") else { return nil }
        let raw = t[..<eq].trimmingCharacters(in: .whitespaces)
        if raw.count >= 2, let q = raw.first, q == "\"" || q == "'", raw.last == q {
            return String(raw.dropFirst().dropLast())
        }
        guard !raw.contains("."), !raw.isEmpty else { return nil }
        return raw
    }

    static func leadingWhitespace(_ line: String) -> String {
        String(line.prefix { $0 == " " || $0 == "\t" })
    }

    /// 値の後ろのコメント（「  # …」）。文字列の中の # は数えない
    static func trailingComment(_ line: String) -> String {
        guard let eq = line.firstIndex(of: "=") else { return "" }
        var quote: Character?
        var escaped = false
        var i = line.index(after: eq)
        while i < line.endIndex {
            let c = line[i]
            if let q = quote {
                if escaped { escaped = false } else if c == "\\" && q == "\"" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "#" {
                // コメントの前の空白も残す
                var start = i
                while start > eq, line[line.index(before: start)] == " " || line[line.index(before: start)] == "\t" {
                    start = line.index(before: start)
                }
                return String(line[start...])
            }
            i = line.index(after: i)
        }
        return ""
    }

    static func quoteKey(_ key: String) -> String {
        key.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil ? key : SetupConfigFile.quote(key)
    }

    // MARK: - 値

    public static func string(_ s: String) -> String { SetupConfigFile.quote(s) }
    public static func bool(_ b: Bool) -> String { b ? "true" : "false" }

    /// 書き換えた内容を読み直し、各キーが意図した値（nil なら未設定）になっているかを確かめる。
    /// ずれているキー（ドット区切りで書かれていたなど）の一覧を返す
    public static func verify(_ text: String, expected: [(section: [String], key: String, value: TOMLValue?)]) throws -> [String] {
        let doc = try TOML.parse(text)
        var mismatched: [String] = []
        for e in expected {
            var t: TOMLValue? = .table(doc)
            for p in e.section { t = t?[p] }
            if t?[e.key] != e.value { mismatched.append((e.section + [e.key]).joined(separator: ".")) }
        }
        return mismatched
    }
}
