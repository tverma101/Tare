# Tare

Tare is a native macOS batch transcriber for video and audio. It extracts audio locally, transcribes with Apple-silicon MLX models or Google Gemini 3.5 Transcribe, embeds captions/lyrics where supported, and writes transcripts beside the source or into an organized output folder.

## What it does

- Batch-process common video and audio files with visible progress, elapsed time, and ETA.
- Groups recordings into one transcript on a continuous timeline and provides a Library for reopening previous transcripts.
- Uses efficient local models on demand; Parakeet v3 is the default fast, lower-memory choice.
- Supports additional local Whisper, Qwen3-ASR, Voxtral, Cohere, Canary, Parakeet, and optional MOSS backends.
- Offers optional Gemini 3.5 Transcribe cloud transcription with Keychain-backed API keys, safe long-file chunking, word timestamps, speaker labels, language detection, and key failover.
- Organizes MKV television/movie files, cleans release-style filenames, writes transcript manifests, embeds MKV subtitles, embeds audio lyrics, and creates player-friendly captioned video copies.
- Provides Finder Quick Actions for cleaning names and transcribing selected files.

## Install and first run

Requirements:

- macOS 14 or newer.
- Apple Silicon for local MLX transcription. Intel Macs can use the cloud path, subject to provider support.
- An internet connection for the first backend/model setup. Tare downloads its own Python and ffmpeg runtime archives automatically; users do not need Homebrew, Python, or ffmpeg preinstalled.

Install the release DMG when one is available, or build locally:

```bash
swift build
./script/build_and_run.sh --verify
```

Then open **Models** in Tare and download a model. Parakeet v3 is the recommended first install. The first download also installs only the Python backend profile needed by that model in `~/Library/Application Support/Tare/.venv`.

Tare does **not** ship model weights or a monolithic Python environment in `Tare.app` or the DMG. Model weights are downloaded only after user action and stay in the normal Hugging Face cache. Backend profiles are incremental: Whisper dependencies are installed for Whisper models, Parakeet dependencies for Parakeet, and large optional backends such as MOSS are not installed merely because the app was installed.

## Using Tare

1. Drag audio/video files into the app or add them with the file picker.
2. Choose a local model or explicitly configure Gemini cloud transcription.
3. Choose the output location and text-transcript options.
4. Start the batch.

By default, output goes to `~/Documents/Tare Transcripts`. Finder Quick Actions default to writing beside each source file. Supported embedding behavior depends on the container: audio files can receive lyrics, MKV files can receive subtitle tracks, and MP4/MOV/M4V inputs can produce `.captioned.mkv` copies.

See:

- [Local models and backends](docs/local-models.md)
- [Gemini cloud transcription](docs/gemini-cloud.md)
- [Finder Quick Actions](docs/quick-actions.md)
- [Troubleshooting](docs/troubleshooting.md)
- [Product troubleshooting note](docs/troubleshooting/ux-overhaul-20260927.md)

## Privacy and security

- Local transcription runs on the Mac after model files are downloaded. Remote-assisted transcript naming is a separate **off-by-default** opt-in: when enabled, Tare sends the source filename and up to 8,000 characters of transcript text to the configured FreeLLMAPI endpoint during export. The endpoint may route them to a remote model. Disable this feature to keep naming local, using the source filename instead.
- Gemini transcription uploads audio chunks to Google only after the user selects the cloud model and configures an API key.
- API keys are stored in the macOS Keychain, not in preferences, transcript files, logs, or release artifacts.
- New Gemini failure diagnostics contain only a fixed failure label, HTTP status and response byte count, not the response text. Older versions wrote raw replies under `~/Library/Logs/Tare`; review such files privately before sharing diagnostics.
- Transcription, model setup, local filename cleanup and FFmpeg subprocesses use allow-listed environments rather than inheriting every parent-process variable. Explicit backend settings, including Hugging Face cache/authentication settings where configured, remain available to the model backend; local filename and multimedia tools do not receive those credentials or model flags.
- MOSS-Diarize and Canary consume Python supplied by their upstream model repositories. Each is blocked by default unless its own independent opt-in is enabled after review. See [SECURITY.md](SECURITY.md).

Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## Development

```bash
swift run TranscriberCoreSmokeTests
./script/setup_transcription_backend.sh parakeet   # optional development backend
./script/build_and_run.sh --dmg
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for validation commands and security-sensitive review expectations.

## License

MIT. See [LICENSE](LICENSE). Model weights are governed by their upstream repositories and licenses; Tare never redistributes them.
