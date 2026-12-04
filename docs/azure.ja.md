# Azure の準備

[English](./azure.md) | 日本語

## 文字起こし（MAI-Transcribe）の準備

`[transcribe]` の `provider = "azure"` で、Azure Speech（Microsoft Foundry Tools）の MAI-Transcribe を使います。既定のモデルは `MAI-Transcribe-2.5` です。

```toml
[profiles.default.azure]
endpoint = "https://my-speech.cognitiveservices.azure.com"   # Speech（Foundry / AI Services）リソースのエンドポイント
# region = "eastus"           # endpoint の代わりにリージョンでも指定できる（API キーで認証するときだけ）

[profiles.default.transcribe]
provider = "azure"
# model = "MAI-Transcribe-2.5"  # enhancedMode.model に渡すモデル名（MAI-Transcribe-2 なども可）
# chunk_minutes = 30          # 1 リクエストの長さ（分、1〜120）
# diarization = true          # remote トラックで話者分離
# max_speakers = 6            # 話者分離の最大人数（省略時はサービスに任せる）
# word_timestamps = true      # 単語タイムスタンプ（長い発言を分けるのに使う）
# custom_vocabulary = ["cappy", "Foundry"]  # 認識を寄せたい語句（phraseList）
# transcribe_style = "verbatim"             # verbatim（言いよどみも残す、既定）/ clean（読みやすく整える）

[profiles.default.summary]
provider = "google"           # 要約は google・aws・local。省略すると要約しない（Azure では要約しない）
```

- MAI-Transcribe を使える地域（Speech サービスの LLM Speech に対応するリージョン）に、Speech か AI Services（Foundry）のリソースを作ってください。モデルのデプロイは不要です。
- 音声（`remote.flac` など）を `speechtotext/transcriptions:transcribe`（api-version `2025-10-15`）に multipart で直接送り、`enhancedMode` で MAI-Transcribe を選びます。同期 API なので、ジョブの待ち合わせやバケットは不要で、クラウドに音声は残りません（`--keep-remote` は意味を持ちません）。
- 1 リクエストは 300 MB までです。プレビュー中の話者分離は短い音声向けで、長い音声では時間切れになることがあるため、`chunk_minutes`（既定 30 分）ごとに分けて送ります。分割ごとの結果はセッションディレクトリに一時保存し、途中で止まっても `cappy transcribe` で続きから再開します。分割をまたぐと話者の番号はつながりません。
- `language`（例: `ja-JP`）は `locales` に 1 つだけ渡します（強いヒントとして使われます）。
- 話者分離は remote トラック（`--mix` ならミックス）で有効にします。拒否された場合は話者分離なしで送り直します。
- 長い発言（30 秒を超えるもの）は、単語のタイムスタンプを使って文の終わり・間で分けます。途中で話者が変わる場合も分けます。
- MAI-Transcribe は信頼度に 0 を返すことがあるため、0 は「値なし」として扱います。
- `record --live`（リアルタイム文字起こし）と要約には対応していません。要約は `summary.provider` に `google`・`aws`・`local` のいずれかを指定してください。

## 認証

認証情報は設定ファイルに書きません。次の順に探します。

1. 環境変数 `AZURE_SPEECH_KEY`（リソースのキー）
2. macOS のキーチェーン（サービス名 `cappy-azure-speech`、アカウント名はエンドポイントのホスト名）
3. Azure CLI（`az account get-access-token --resource https://cognitiveservices.azure.com`）の Microsoft Entra ID のトークン

キーチェーンに保存するには次を実行します（`-w` の後に値を書かなければ入力を求められます）。

```bash
security add-generic-password -s cappy-azure-speech -a my-speech.cognitiveservices.azure.com -w
```

Microsoft Entra ID で認証する場合:

- `az login` でログインしておきます。
- エンドポイントはカスタムドメイン（`https://<リソース名>.cognitiveservices.azure.com`）にしてください（`region` からの地域のエンドポイントでは Entra ID を使えません）。
- リソースに対して `Cognitive Services User` ロールが必要です。

## 確認

`cappy doctor` で、エンドポイント・認証情報を確かめたうえで、1 秒の無音を送って API とモデルを使えるかを確認します（ごくわずかな料金がかかります）。
