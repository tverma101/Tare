# Local models and backends

Tare separates four things that older builds mixed together:

1. the small macOS app and Python adapter scripts;
2. private Python and ffmpeg runtimes under `~/Library/Application Support/Tare/runtime`;
3. the Python backend packages needed by a selected model family;
4. model weights in the user's Hugging Face cache.

Release artifacts contain only the first item. Users do not install Homebrew, Python, or ffmpeg. On first use Tare downloads the runtime archives automatically, verifies their SHA-256 checksums, and keeps them outside the app. Backend packages install under `~/Library/Application Support/Tare/.venv` the first time a user downloads or repairs a model that needs them. Model weights stay in the Hugging Face cache and can be removed from the Models tab.

## Recommended first install

Parakeet v3 (`mlx-community/parakeet-tdt-0.6b-v3`) is the default because it is fast, multilingual, and uses less memory than the larger accuracy-oriented models. Its backend profile is much smaller than the Whisper profile because it does not install the Whisper dependency stack.

## Backend profiles

| Profile | Used for | Notes |
| --- | --- | --- |
| `core` | shared cache/runtime support | Always installed first; shared MLX/cache base. |
| `parakeet` | Parakeet v3 | Recommended default; about 295 MB including the shared core in validation. |
| `whisper` | MLX Whisper models | About 536 MB including the shared core because word timestamps need Numba/SciPy; the unused PyTorch dependency is deliberately omitted. |
| `mlx-audio` | Qwen3-ASR, Cohere, realtime Voxtral, Voxtral Small | Installed from the pinned upstream `mlx-audio` commit. |
| `voxtral` | Voxtral Mini 3B 8-bit dense encoder | Uses pinned `mlx-voxtral`. |
| `moss` | MOSS-Diarize | Large Transformers/PyTorch profile; requires explicit remote-code opt-in. |
| `canary` | Canary-Qwen | Executes cached upstream encoder Python; requires explicit remote-code opt-in. |

For development, install one profile explicitly:

```bash
./script/setup_transcription_backend.sh parakeet
./script/setup_transcription_backend.sh whisper
```

The script writes to the repository `.venv` by default. Set `TARE_BACKEND_VENV` to use another location. The release app does not copy this environment into the DMG.

## Model notes

- Parakeet v3: fast multilingual default, approximately 2.51 GB of weights.
- Qwen3-ASR 1.7B 6-bit: compact accuracy-focused choice, approximately 2.03 GB.
- Voxtral Mini 3B 8-bit: approximately 6.02 GB, split into memory-safe passes for 16 GB Apple Silicon Macs; no word timestamps.
- Canary-Qwen: experimental full-precision combined model. It needs about 13.3 GiB in one Metal buffer and is not runnable on Macs whose Metal limit is lower, even when fully cached.
- Voxtral Small 24B, Cohere Transcribe 2B, full-precision Qwen3-ASR, Whisper Large v3, and other large presets trade memory/storage for quality or compatibility.
- MOSS-Diarize 0.9B uses Transformers `trust_remote_code=True`, and Canary executes cached encoder Python from its model repository. Tare blocks both unless MOSS's `TARE_ALLOW_REMOTE_CODE=1` or Canary's `TARE_ALLOW_CANARY_REMOTE_CODE=1` is set deliberately after reviewing upstream; the independent consents are off by default. Mutable downloaded model code is not trusted or checksum-pinned; Canary snapshots remain mutable under informed opt-in.

The Models tab shows only usable cached models in the main picker. The collapsed catalog handles first download, incomplete-cache repair, and backend installation. The active model cannot be removed.

## Cache behavior

Tare checks backend availability, required snapshot files, weight completeness, and device memory constraints before transcription. Incomplete snapshots are labeled for repair rather than being run. Inventory scans reuse one Hugging Face cache scan instead of rescanning the cache once per repository.

Model files are user data. Uninstalling Tare does not remove the Hugging Face cache or the backend environment. Remove models from the Models tab; advanced users can remove `~/Library/Application Support/Tare/.venv` to delete the backend environment.
