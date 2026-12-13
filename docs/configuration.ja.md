# 設定

[English](./configuration.md) | 日本語

## 設定の編集（`cappy config edit`）

`cappy config edit` で、設定ファイル（`~/.config/cappy/config.toml`）を全画面で編集できます。ファイルがなければ作成します。プロファイル（または「+ 新しいプロファイル」）を選び、次の項目を設定します。

- 会議の言語と録音の保存先
- 文字起こしに使うサービス（Vertex AI の Gemini、Speech-to-Text、Amazon Transcribe、Azure の MAI-Transcribe、この Mac、使わない）
- Google Cloud のプロジェクトと Cloud Storage のバケット、AWS のプロファイル・リージョン・S3 バケット、または Azure Speech のエンドポイント
- 要約に使うサービス（Vertex AI、Amazon Bedrock、手元の LLM サーバー、要約しない）、モデルとリージョン、文字起こしの後に続けて要約するか

Google Cloud・AWS・Azure を選ぶと、そこで使える値を一覧から選べます（入力しなくて済みます）。

| 項目 | 一覧の取得元 |
| --- | --- |
| Google Cloud プロジェクト | `CLOUDSDK_CORE_PROJECT` / `GOOGLE_CLOUD_PROJECT`、`CLOUDSDK_CONFIG`（既定は `~/.config/gcloud`）の gcloud の構成、アプリケーションデフォルト認証情報で見えるプロジェクト（Cloud Resource Manager） |
| Cloud Storage バケット | 選んだプロジェクトのバケット |
| Gemini の文字起こしモデル・リアルタイム用モデル | Model Garden の `gemini-*-transcribe` のモデルと、Speech-to-Text のモデル（`chirp_3` など） |
| AWS プロファイル | `~/.aws/config` と `~/.aws/credentials`（`AWS_CONFIG_FILE` / `AWS_SHARED_CREDENTIALS_FILE`）のプロファイル。「未設定」を選ぶと、実行時の `AWS_PROFILE`（なければ `AWS_DEFAULT_PROFILE`、さらになければ `default`）を使います |
| AWS リージョン | よく使うリージョン（選んだプロファイルのリージョンが先頭）。「未設定」なら `AWS_REGION` / `AWS_DEFAULT_REGION`、なければプロファイルの `region` を使います |
| S3 バケット | AWS のプロファイルで見えるバケット（`ListBuckets`） |
| Azure のモデル | `MAI-Transcribe-2.5`、`MAI-Transcribe-2` |
| 要約モデル | 選んだプロジェクト・リージョンで呼べるモデル（`cappy tui` のモデルの一覧と同じ確認）、または手元の LLM サーバーにあるモデル |

一覧は裏で取得します。取得できない場合（ログインしていない、権限がないなど）は理由を一覧に表示します。一覧にない値は「直接入力…」で入力できます。一覧を開いている間に文字を入力すると絞り込めます。

| キー | 動作 |
| --- | --- |
| ↑ / ↓ | 移動 |
| Enter | 一覧を開く・値を編集する・切り替える |
| ← / → | 前・次の値に切り替える |
| s | 保存 |
| Esc / q | プロファイルの一覧に戻る（変更があれば破棄してよいか確認する） |
| n / d | 新しいプロファイル・プロファイルの削除（プロファイルの一覧で） |
| Ctrl-C | 保存せずに終了 |

```bash
cappy config edit                  # 画面でプロファイルを選ぶ
cappy config edit --profile aws    # プロファイル aws を直接編集する（なければ作る）
```

変更した設定だけを書き換えます。ほかの設定・ほかのプロファイル・コメントはそのまま残し、元のファイルは `config.toml.bak` に残します。認証情報は書き込みません。終了すると、保存したプロファイルごとに次の手順（`gcloud auth application-default login`、`aws sso login`、`cappy doctor` など）を表示します。バケットは作成しないので、事前に作っておいてください。

以前の `cappy init` は `cappy config edit` と同じ動作になりました。

## 設定の表示（`cappy config show`）

```bash
cappy config show                  # すべてのプロファイル
cappy config show --profile aws    # 1 つのプロファイル
cappy config show --raw            # 設定ファイルをそのまま
cappy config show --path           # 設定ファイルのパスだけ
```

`cappy config show` は、既定値や環境変数から決まる値も含めて、各プロファイルが実際に使う設定を表示します。設定ファイルに書いていない値には `# 既定値`、`# AWS_PROFILE`、`# AWS プロファイルの region` のようなコメントを付けます。先頭には、設定ファイル、gcloud のディレクトリ（`CLOUDSDK_CONFIG`）、ADC のファイル、環境変数の AWS の設定を表示します。

## 設定ファイル

`~/.config/cappy/config.toml`（環境変数 `CAPPY_CONFIG` で変更可）にプロファイル単位で書きます。`cappy config edit` で全画面で作成・編集でき、`cappy config show` で使われる設定を確認できます。すべての設定の例は [`config.example.ja.toml`](../config.example.ja.toml)（英語版は [`config.example.toml`](../config.example.toml)）を参照してください。設定ファイルがなければ `default` プロファイルの既定値（文字起こし・要約とも Vertex AI の Gemini、language = ja-JP、output_dir = ~/Recordings/cappy）を使います。

プロファイルは次のテーブルからなります。

| テーブル | 内容 |
| --- | --- |
| `[profiles.<name>]` | `language`（会議の言語）、`output_dir`、`disk_warn_mb`、`disk_stop_mb` |
| `[profiles.<name>.google]` | 文字起こしと要約で共通の Google Cloud のアカウント: `project_id`、`bucket`、`delete_remote_after` |
| `[profiles.<name>.aws]` | 文字起こしと要約で共通の AWS のアカウント: `profile`、`region`、`bucket`、`delete_remote_after` |
| `[profiles.<name>.azure]` | 文字起こしに使う Azure Speech のリソース: `endpoint` か `region`（[Azure の準備](./azure.ja.md)） |
| `[profiles.<name>.transcribe]` | 文字起こし: `provider`（`google` / `aws` / `azure` / `local` / `none`）、`model`、`location`、`diarization` など（`local` は[この Mac の中で完結させる](./local.ja.md)） |
| `[profiles.<name>.summary]` | 会議の要約: `provider`（`google` / `aws` / `local` / `none`）、`model`、`region`、`auto`、`prompt`（要約のテンプレート。[使い方](./usage.ja.md#要約のテンプレート)）など |
| `[profiles.<name>.speakers]` | 発言内容からの話者の名前の推定: `auto`（要約の前に自動で推定。既定 true）、`me`（自分の名前）、`model`、`effort`（[使い方](./usage.ja.md#speakers)） |
| `[profiles.<name>.screenshot]` | 録音中のスクリーンショット: `window_titles`（会議のウインドウのタイトルのパターン。[使い方](./usage.ja.md#スクリーンショット)） |

`provider` でクラウド（`[google]`・`[aws]`・`[azure]` のアカウント）を、`model` で何を使うかを選びます。

| | `provider = "google"` | `provider = "aws"` | `provider = "azure"` | `provider = "local"`（[この Mac で](./local.ja.md)） |
| --- | --- | --- | --- | --- |
| 文字起こし | `model = "gemini-*"`: Vertex AI の Gemini（既定 `gemini-3.5-transcribe`）<br>それ以外（`chirp_3` など）: Speech-to-Text v2 | Amazon Transcribe | Azure Speech の MAI-Transcribe（既定 `MAI-Transcribe-2.5`） | `model = "whisperkit"`（既定）: WhisperKit<br>`model = "apple"`: Apple SpeechTranscriber（macOS 26 以降） |
| 要約 | Vertex AI の Claude / Gemini（既定 `gemini-4-hydrogen`） | Amazon Bedrock の Claude など（既定 `claude-opus-5-5`） | 使えない（`summary.provider` で別のものを指定） | 手元の LLM サーバー（Ollama・LM Studio など。`model` は必須） |

```toml
[profiles.default]
language = "ja-JP"

[profiles.default.google]
project_id = "my-project"
bucket = "my-cappy-bucket"

[profiles.default.transcribe]
provider = "google"
model = "gemini-3.5-transcribe"

[profiles.default.summary]
provider = "google"
model = "gemini-4-hydrogen"
```

`summary.provider` を省略すると `transcribe.provider` と同じになります（`azure` のときは `none`）。`[transcribe]` の `model`・`location`・`chunk_minutes` は `model` のサービス（Gemini・Speech-to-Text・Azure）に、それ以外（`diarization`・`word_timestamps`・`max_speakers` など）はそれを持つすべてのサービスに効きます。そのため `cappy transcribe --model chirp_3` や `--provider aws` で切り替えても、そのサービスの既定値で動きます。

認証情報は設定ファイルに書かず、Google のアプリケーションデフォルト認証情報（ADC）を使います。

```bash
gcloud auth application-default login
# またはサービスアカウント鍵: export GOOGLE_APPLICATION_CREDENTIALS=/path/to/key.json
```

対応している ADC の種類は `authorized_user`、`service_account`、`impersonated_service_account` です。ユーザー認証情報の場合は、プロファイルの `project_id` を `x-goog-user-project`（課金先）として送ります。

クラウド側の準備は「[Google Cloud の準備](./google-cloud.ja.md)」「[AWS の準備](./aws.ja.md)」「[Azure の準備](./azure.ja.md)」（Azure の認証情報もこちら）を参照してください。

## 表示言語

画面の表示（ヘルプ・メッセージ・エラー・`cappy doctor`・ログ）は既定で英語です。次の環境変数を順に見て、`ja` で始まる値なら日本語にします。

1. `CAPPY_LANG`（`ja` / `en`）
2. `LC_ALL`
3. `LC_MESSAGES`
4. `LANG`

```bash
export CAPPY_LANG=ja    # 常に日本語で表示する
```

`transcript.md`・`transcript.srt`・`summary.md` の見出しや話者名、要約の依頼文は、表示言語ではなく会議の言語（プロファイルの `language`）に合わせます。`ja-JP` なら「自分」「相手 1」、それ以外なら「Me」「Remote 1」です。
