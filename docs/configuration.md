# Configuration

English | [日本語](./configuration.ja.md)

## Editing the settings (`cappy config edit`)

`cappy config edit` edits the config file (`~/.config/cappy/config.toml`) on a full screen, and creates it if it does not exist yet. Choose a profile (or `+ New profile`), then set:

- the meeting language and where to save recordings
- where to transcribe (Gemini on Vertex AI, Speech-to-Text, Amazon Transcribe, MAI-Transcribe on Azure, this Mac, or none)
- the Google Cloud project and Cloud Storage bucket, the AWS profile, Region and S3 bucket, or the Azure Speech endpoint
- where to summarize (Vertex AI, Amazon Bedrock, a local LLM server, or none), the model and region, and whether to summarize automatically

When you choose Google Cloud, AWS or Azure, the values available there are listed so that you can pick one instead of typing it:

| Item | Where the list comes from |
| --- | --- |
| Google Cloud project | `CLOUDSDK_CORE_PROJECT` / `GOOGLE_CLOUD_PROJECT`, the gcloud configurations in `CLOUDSDK_CONFIG` (default `~/.config/gcloud`), and the projects visible to Application Default Credentials (Cloud Resource Manager) |
| Cloud Storage bucket | the buckets in the chosen project |
| Gemini transcription model / live model | the `gemini-*-transcribe` models in Model Garden, plus the Speech-to-Text models (`chirp_3`, …) |
| AWS profile | the profiles in `~/.aws/config` and `~/.aws/credentials` (`AWS_CONFIG_FILE` / `AWS_SHARED_CREDENTIALS_FILE`). Choose "not set" to use `AWS_PROFILE` (or `AWS_DEFAULT_PROFILE`, then `default`) at run time |
| AWS Region | common Regions, with the Region of the chosen profile first. "not set" uses `AWS_REGION` / `AWS_DEFAULT_REGION`, then the profile's `region` |
| S3 bucket | the buckets visible to the AWS profile (`ListBuckets`) |
| Azure model | `MAI-Transcribe-2.5`, `MAI-Transcribe-2` |
| Summary model | the models you can call in the chosen project / Region (the same check as the model list in `cappy tui`), or the models on the local LLM server |

Lists are fetched in the background; if a list cannot be fetched (not signed in, no permission, …) the reason is shown in the list, and you can still pick "Enter manually…" to type a value. Type while a list is open to filter it.

| Key | Action |
| --- | --- |
| ↑ / ↓ | Move |
| Enter | Open the list / edit the value / toggle |
| ← / → | Switch to the previous / next value |
| s | Save |
| Esc / q | Back to the profiles (asks before discarding changes) |
| n / d | New profile / delete the profile (on the profile list) |
| Ctrl-C | Quit without saving |

```bash
cappy config edit                  # choose the profile on the screen
cappy config edit --profile aws    # edit (or create) the profile "aws" directly
```

Only the settings you change are rewritten: other settings, other profiles and comments are kept, and the previous file is kept as `config.toml.bak`. Credentials are never written. After you quit, the next steps (such as `gcloud auth application-default login`, `aws sso login` or `cappy doctor`) are printed for each saved profile. The buckets themselves are not created; create them in advance.

`cappy init` (from earlier versions) does the same as `cappy config edit`.

## Showing the settings (`cappy config show`)

```bash
cappy config show                  # all profiles
cappy config show --profile aws    # one profile
cappy config show --raw            # the config file as it is
cappy config show --path           # only the path of the config file
```

`cappy config show` prints the settings each profile actually uses, including the default values and the values taken from the environment. Values that are not written in the file are marked with a comment such as `# default`, `# AWS_PROFILE` or `# region of the AWS profile`. The first lines show the config file, the gcloud directory (`CLOUDSDK_CONFIG`), the ADC file and the AWS settings in the environment.

## Config file

Write profiles in `~/.config/cappy/config.toml` (override with the `CAPPY_CONFIG` environment variable). `cappy config edit` creates and edits it on a full screen, and `cappy config show` shows the settings in use; see [`config.example.toml`](../config.example.toml) for all settings. Without a config file, cappy uses the defaults of the `default` profile (Gemini on Vertex AI for transcription and summary, language = ja-JP, output_dir = ~/Recordings/cappy).

A profile is made of these tables:

| Table | Contents |
| --- | --- |
| `[profiles.<name>]` | `language` (meeting language), `output_dir`, `disk_warn_mb`, `disk_stop_mb` |
| `[profiles.<name>.google]` | Google Cloud account shared by transcription and summary: `project_id`, `bucket`, `delete_remote_after` |
| `[profiles.<name>.aws]` | AWS account shared by transcription and summary: `profile`, `region`, `bucket`, `delete_remote_after` |
| `[profiles.<name>.azure]` | Azure Speech resource for transcription: `endpoint` or `region` (see [Azure setup](./azure.md)) |
| `[profiles.<name>.transcribe]` | Transcription: `provider` (`google` / `aws` / `azure` / `local` / `none`), `model`, `location`, `diarization`, ... (`local`: see [keeping everything on this Mac](./local.md)) |
| `[profiles.<name>.summary]` | Meeting summary: `provider` (`google` / `aws` / `local` / `none`), `model`, `region`, `auto`, `prompt` (summary template; see [usage](./usage.md#summary-templates)), ... |
| `[profiles.<name>.speakers]` | Naming the speakers from what was said: `auto` (infer before summarizing; default true), `me` (your own name), `model`, `effort` (see [usage](./usage.md#speakers)) |
| `[profiles.<name>.screenshot]` | Screenshots while recording: `window_titles` (title patterns of the meeting window; see [usage](./usage.md#screenshots)) |

`provider` chooses the cloud (the account in `[google]`, `[aws]` or `[azure]`), and `model` chooses what to use:

| | `provider = "google"` | `provider = "aws"` | `provider = "azure"` | `provider = "local"` ([on this Mac](./local.md)) |
| --- | --- | --- | --- | --- |
| Transcription | `model = "gemini-*"`: Gemini on Vertex AI (default `gemini-3.5-transcribe`)<br>other models (`chirp_3`, ...): Speech-to-Text v2 | Amazon Transcribe | MAI-Transcribe on Azure Speech (default `MAI-Transcribe-2.5`) | `model = "whisperkit"` (default): WhisperKit<br>`model = "apple"`: Apple SpeechTranscriber (macOS 26 or later) |
| Summary | Claude / Gemini on Vertex AI (default `gemini-4-hydrogen`) | Claude and other models on Amazon Bedrock (default `claude-opus-5-5`) | not available (set `summary.provider` to another one) | A local LLM server (Ollama, LM Studio, ...; `model` is required) |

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

`summary.provider` defaults to `transcribe.provider` (`none` when it is `azure`). In `[transcribe]`, `model`, `location` and `chunk_minutes` apply to the service of `model` (Gemini, Speech-to-Text or Azure), and the other settings (`diarization`, `word_timestamps`, `max_speakers`, ...) apply to every service that has them, so `cappy transcribe --model chirp_3` or `--provider aws` keep working with the defaults of that service.

Credentials are not written in the config file; cappy uses Google Application Default Credentials (ADC).

```bash
gcloud auth application-default login
# or a service account key: export GOOGLE_APPLICATION_CREDENTIALS=/path/to/key.json
```

Supported ADC types are `authorized_user`, `service_account` and `impersonated_service_account`. With user credentials, `project_id` of the profile is sent as `x-goog-user-project` (the billing project).

For the cloud side, see [Google Cloud setup](./google-cloud.md), [AWS setup](./aws.md) and [Azure setup](./azure.md) (which also covers the Azure credentials).

## UI language

The UI (help, messages, errors, `cappy doctor`, logs) is in English by default. cappy checks the following environment variables in order and uses Japanese when the value starts with `ja`:

1. `CAPPY_LANG` (`ja` / `en`)
2. `LC_ALL`
3. `LC_MESSAGES`
4. `LANG`

```bash
export CAPPY_LANG=ja    # always show Japanese
```

The headings and speaker names in `transcript.md`, `transcript.srt` and `summary.md`, and the summary prompt, follow the meeting language (`language` of the profile), not the UI language: "自分" / "相手 1" for `ja-JP`, and "Me" / "Remote 1" otherwise.
