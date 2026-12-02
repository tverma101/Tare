# Finder Quick Actions

Install or refresh the Quick Actions from a source checkout:

```bash
./script/install_quick_actions.sh
```

The installer builds a release `TranscriberBatch` helper and stages it with Tare's transcription adapters and deterministic filename cleaner in `~/Library/Application Support/Tare`. It installs three Finder services in `~/Library/Services`:

- **Clean Name**
- **Transcribe with Tare**
- **Clean Names then Transcribe**

The filename cleaner is part of this repository. It is deterministic and local; it does not depend on another private app or send filenames to a service.

## Behavior

Transcription actions read the saved Tare preferences for model, language, output format, batch-folder behavior, and source attachment behavior. Environment variables can override those preferences for automation:

- `TARE_MODEL`
- `TARE_LANGUAGE` or `TARE_LOCALE`
- `TARE_FORMATS`
- `TARE_OUTPUT_DIR`
- `TARE_CHUNK_SECONDS`
- `TARE_CREATE_BATCH_FOLDER`
- `TARE_ATTACH_TO_SOURCE`

`TARE_CHUNK_WORKERS` is accepted for compatibility, but MLX chunk transcription remains serialized to avoid competing Metal jobs and memory pressure.

Quick Actions require the same local backend as the app. Open Tare's Models tab and download a model first, or use a development backend created with `script/setup_transcription_backend.sh`.

## Logs

- `~/Library/Logs/Tare/quick-action-clean.log`
- `~/Library/Logs/Tare/quick-action-transcribe.log`
- `~/Library/Logs/Tare/quick-action-clean-then-transcribe.log`
