# Azure setup

English | [日本語](./azure.ja.md)

## Transcription (MAI-Transcribe)

With `provider = "azure"` in `[transcribe]`, cappy uses MAI-Transcribe on Azure Speech (Microsoft Foundry Tools). The default model is `MAI-Transcribe-2.5`.

```toml
[profiles.default.azure]
endpoint = "https://my-speech.cognitiveservices.azure.com"   # endpoint of the Speech (Foundry / AI Services) resource
# region = "eastus"           # a region instead of endpoint (API key authentication only)

[profiles.default.transcribe]
provider = "azure"
# model = "MAI-Transcribe-2.5"  # model name for enhancedMode.model (MAI-Transcribe-2 and so on also work)
# chunk_minutes = 30          # length of one request in minutes (1-120)
# diarization = true          # speaker diarization on the remote track
# max_speakers = 6            # maximum number of speakers (left to the service if omitted)
# word_timestamps = true      # word timestamps (used to split long utterances)
# custom_vocabulary = ["cappy", "Foundry"]  # words and phrases to favor (phraseList)
# transcribe_style = "verbatim"             # verbatim (keeps fillers, the default) / clean (tidied for reading)

[profiles.default.summary]
provider = "google"           # summaries use google, aws or local. Omit it for no summary (Azure does not summarize)
```

- Create a Speech or AI Services (Foundry) resource in a region where MAI-Transcribe is available (a region that supports LLM Speech). No model deployment is needed.
- cappy sends the audio (`remote.flac`, ...) directly to `speechtotext/transcriptions:transcribe` (api-version `2025-10-15`) as multipart, choosing MAI-Transcribe with `enhancedMode`. The API is synchronous, so there are no jobs to wait for and no bucket, and no audio is left in the cloud (`--keep-remote` has no effect).
- One request can be up to 300 MB. Speaker diarization in the preview is meant for shorter audio and can time out on long audio, so cappy splits the audio every `chunk_minutes` (30 minutes by default). Results of each part are saved in the session directory, so `cappy transcribe` resumes where it stopped. Speaker numbers do not carry over between parts.
- `language` (for example `ja-JP`) is sent as the single entry of `locales` (a strong hint).
- Speaker diarization is enabled on the remote track (the mix with `--mix`). If it is rejected, the audio is sent again without it.
- Long utterances (over 30 seconds) are split at sentence ends and pauses using the word timestamps, and also where the speaker changes.
- MAI-Transcribe can return a confidence of 0, which cappy treats as "no value".
- `record --live` (live transcription) and summaries are not available with Azure. Set `summary.provider` to `google`, `aws` or `local` for summaries.

## Authentication

Credentials are not written in the config file. cappy looks for them in this order:

1. The `AZURE_SPEECH_KEY` environment variable (the resource key)
2. The macOS keychain (service `cappy-azure-speech`, account = the host name of the endpoint)
3. A Microsoft Entra ID token from the Azure CLI (`az account get-access-token --resource https://cognitiveservices.azure.com`)

To store the key in the keychain (with nothing after `-w`, you are asked for the value):

```bash
security add-generic-password -s cappy-azure-speech -a my-speech.cognitiveservices.azure.com -w
```

With Microsoft Entra ID:

- Sign in with `az login`.
- Use the custom domain endpoint (`https://<resource>.cognitiveservices.azure.com`); the regional endpoint from `region` does not accept Entra ID.
- The `Cognitive Services User` role on the resource is required.

## Checking

`cappy doctor` checks the endpoint and credentials, then sends one second of silence to confirm that the API and the model are available (this costs a tiny amount).
