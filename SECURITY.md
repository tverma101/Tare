# Security policy

## Reporting a vulnerability

Do not open a public issue for a vulnerability. Use GitHub's private vulnerability reporting for this repository, or contact the maintainer through the security contact listed on the repository profile.

Include the affected version or commit, macOS version, reproduction steps, and whether API keys, local files, model downloads, or cloud providers are affected. Do not include real API keys or personal media in a report.

## Security model

- Tare never bundles model weights or a monolithic Python environment in release artifacts.
- Model weights download only after explicit user action and remain in the user's Hugging Face cache.
- Private Python and ffmpeg runtime archives are downloaded on demand from pinned upstream releases and verified against SHA-256 checksums hard-coded in the signed app source. First-party backend selection uses pinned direct requirements, except pip itself; transitive dependencies and pip use normal package-index resolution and trust rather than a hermetic or hash-locked dependency closure.
- Python backends install incrementally in `~/Library/Application Support/Tare/.venv`; only the profile needed by the selected model is installed.
- Google Gemini and FreeLLMAPI keys are stored in the macOS Keychain. Keys are not written to transcript output, logs, preferences, or release artifacts.
- Python backends, local filename cleanup and FFmpeg subprocesses receive allow-listed environments instead of inheriting every parent-process variable. Only the model/backend environment includes explicitly configured model credentials and flags.
- Remote-assisted naming is disabled until explicitly enabled. It can send a source filename and a transcript excerpt to the configured FreeLLMAPI endpoint, which may forward them to a remote provider even if transcription used a local model. An old naming preference does not grant this consent. Automation can explicitly consent with `TARE_ALLOW_REMOTE_NAMING=1` after reviewing the configured endpoint and provider; `TARE_SMART_NAMING=0` still disables the feature.
- New Gemini parse-failure diagnostics contain only fixed failure labels, HTTP status and reply length, with private file permissions. They never persist raw response content or headers. Older Tare versions wrote raw replies; review existing logs privately before sharing them.
- MOSS-Diarize uses Transformers `trust_remote_code=True`, and Canary executes cached encoder Python supplied by its upstream model repository. Both are disabled by default and use independent opt-ins: MOSS requires `TARE_ALLOW_REMOTE_CODE=1`; Canary requires `TARE_ALLOW_CANARY_REMOTE_CODE=1`. Set either only after reviewing the relevant upstream repository. Downloaded mutable model code is not treated as trusted or checksum-pinned; Canary git snapshots remain mutable under explicit informed opt-in.
- Release packaging refuses to ship `.safetensors`, `.gguf`, or large binary weight files.

## Supported versions

Only the latest commit on `main` and the latest numbered release receive security fixes.
