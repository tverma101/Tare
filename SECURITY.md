# Security policy

## Reporting a vulnerability

Do not open a public issue for a vulnerability. Use GitHub's private vulnerability reporting for this repository, or contact the maintainer through the security contact listed on the repository profile.

Include the affected version or commit, macOS version, reproduction steps, and whether API keys, local files, model downloads, or cloud providers are affected. Do not include real API keys or personal media in a report.

## Security model

- Tare never bundles model weights or a monolithic Python environment in release artifacts.
- Model weights download only after explicit user action and remain in the user's Hugging Face cache.
- Private Python and ffmpeg runtimes are downloaded on demand from pinned upstream releases and verified against SHA-256 checksums hard-coded in the signed app source.
- Python backends install incrementally in `~/Library/Application Support/Tare/.venv`; only the profile needed by the selected model is installed.
- Google Gemini and FreeLLMAPI keys are stored in the macOS Keychain. Keys are not written to transcript output, logs, preferences, or release artifacts.
- Backend subprocesses receive a minimized environment so unrelated parent-process secrets are not forwarded.
- MOSS-Diarize requires Transformers `trust_remote_code=True`, which executes repository-supplied Python code. Tare disables that path unless the user explicitly sets `TARE_ALLOW_REMOTE_CODE=1` after reviewing the upstream repository.
- Release packaging refuses to ship `.safetensors`, `.gguf`, or large binary weight files.

## Supported versions

Only the latest commit on `main` and the latest numbered release receive security fixes.
