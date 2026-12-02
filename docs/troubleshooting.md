# Troubleshooting

## Python or backend missing

Install Python 3.10+ and ffmpeg:

```bash
brew install python@3.12 ffmpeg
```

Then open Tare's Models tab and download or repair a model. The first download installs the backend profile needed by that model under `~/Library/Application Support/Tare/.venv`.

If installation still fails, remove that `.venv` directory and retry so a partial virtual environment is not reused.

## A cached model is shown as unusable

Open Models and read the message on the model row. Common causes are an incomplete Hugging Face snapshot, a missing backend profile, or a device memory limit. Use **Repair installation** when offered. If the snapshot itself is incomplete, remove it and download again.

Canary-Qwen can be completely cached but still unusable on a 16 GB Mac because its full-precision load exceeds the available Metal buffer limit. Use Parakeet v3 or Qwen3-ASR 1.7B 6-bit instead.

## Local transcription fails immediately

Confirm these items:

1. `ffmpeg` and `ffprobe` are installed.
2. Python 3.10+ is installed.
3. The selected model is usable in the Models tab.
4. The model backend finished installing.
5. The Mac is Apple Silicon; MLX local inference is not an Intel fallback.

## Gemini fails or rate-limits

Verify the key in the Cloud tab and check the Google Cloud project's quota. Multiple keys are failover only; keys from the same project do not multiply quota. Long recordings can consume many sequential requests and large audio-token budgets.

## MOSS-Diarize is blocked

This is intentional. MOSS requires Transformers `trust_remote_code=True`, which executes repository-supplied Python code. Review the upstream repository and set `TARE_ALLOW_REMOTE_CODE=1` only if you accept that risk, or choose another local model.

## Quick Actions do nothing

Re-run:

```bash
./script/install_quick_actions.sh
```

Then check the logs listed in [quick-actions.md](quick-actions.md). Make sure the selected model backend has already been installed through the app or development setup.

## Release packaging validation fails because weights are present

This guard is intentional. `.safetensors`, `.gguf`, and large binary weight files must never be shipped inside `Tare.app`. Remove the accidental file from the app bundle inputs and package again.
