# Contributing

## Development setup

Requirements: macOS 14+, Xcode or Command Line Tools with Swift 5.9+, Python 3.10+, and ffmpeg.

```bash
brew install ffmpeg python@3.12
./script/setup_transcription_backend.sh parakeet
swift run TranscriberCoreSmokeTests
```

Install only the backend profile you are changing: `whisper`, `parakeet`, `mlx-audio`, `voxtral`, `canary`, or `moss`. Do not commit virtual environments, model weights, transcript outputs, API keys, or release artifacts.

## Before opening a pull request

```bash
./script/validate.sh
./script/package_release.sh --dmg
```

Keep changes focused and follow the existing Swift, shell, and Python style. Update user-facing documentation when behavior, security expectations, install requirements, or model management changes.

## Security-sensitive changes

Changes touching API keys, process environments, remote downloads, `trust_remote_code`, packaging, file overwrite/delete behavior, or shell command construction need explicit scrutiny. Never weaken secret isolation or ship model weights/runtime environments in release artifacts without discussion.

GitHub Actions runs the helper tests, native Swift smoke tests and DMG packaging on pull requests and pushes to `main`. To run just the portable shell and Python checks, use `./script/validate.sh --helpers-only`.
