# Troubleshooting

## Backend setup did not finish

Open Tare's Models tab and retry the download or repair. Tare automatically downloads its private pinned Python runtime, ffmpeg runtime, backend packages, and model weights; no Homebrew or manual Python installation is needed. The first download installs the backend profile needed by that model under `~/Library/Application Support/Tare/.venv`.

If installation still fails, remove that `.venv` directory and retry so a partial virtual environment is not reused.

## A cached model is shown as unusable

Open Models and read the message on the model row. Common causes are an incomplete Hugging Face snapshot, a missing backend profile, or a device memory limit. Use **Set Up Backend** when offered. If the snapshot itself is incomplete, remove it and download again.

Canary-Qwen can be completely cached but still unusable on a 16 GB Mac because its full-precision load exceeds the available Metal buffer limit. Use Parakeet v3 or Qwen3-ASR 1.7B 6-bit instead.

## Local transcription fails immediately

Confirm these items:

1. The first-run runtime download finished.
2. The selected model is usable in the Models tab.
3. The model backend finished installing.
4. The Mac is Apple Silicon; MLX local inference is not an Intel fallback.

## Gemini fails or rate-limits

Verify the key in the Cloud tab and check the Google Cloud project's quota. Multiple keys are failover only; keys from the same project do not multiply quota. Long recordings can consume many sequential requests and large audio-token budgets.

## MOSS-Diarize or Canary is blocked

This is intentional. MOSS requires Transformers `trust_remote_code=True`, and Canary executes cached Python supplied by its upstream model repository. Review the upstream repositories before opting in: MOSS uses `TARE_ALLOW_REMOTE_CODE=1`; Canary uses `TARE_ALLOW_CANARY_REMOTE_CODE=1`. They are independent and off by default; alternatively, choose another local model. Downloaded mutable model code is not treated as trusted or checksum-pinned; Canary snapshots remain mutable under explicit informed opt-in.

## Quick Actions do nothing

Re-run:

```bash
./script/install_quick_actions.sh
```

Then check the logs listed in [quick-actions.md](quick-actions.md). Make sure the selected model backend has already been installed through the app or development setup.

## Release packaging validation fails because weights are present

This guard is intentional. `.safetensors`, `.gguf`, and large binary weight files must never be shipped inside `Tare.app`. Remove the accidental file from the app bundle inputs and package again.
