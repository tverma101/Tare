# Gemini cloud transcription

Gemini 3.5 Transcribe is a separate cloud provider path. It is not part of the local Hugging Face model catalog and does not require the local MLX backend. Tare automatically provisions its private ffmpeg runtime for duration measurement and safe audio chunk preparation.

## API keys

Add at least one Google Gemini API key in the Cloud tab before starting. Keys are stored as secrets in the macOS Keychain. Tare stores only non-secret metadata such as label, enabled state, ordering, last four characters, and usage information.

Keys are tried in order after authentication, rate-limit, transient-service, or network failures. Google applies quota per Cloud project, so multiple keys provide failover but do not multiply quota.

## Long recordings

Tare measures duration before upload and plans request-sized lossless FLAC chunks. Unannotated requests use conservative 55-minute chunks; requests with word timestamps or speaker labels use conservative 28-minute chunks. Interior boundaries prefer detected silence and include a small context overlap. Every chunk must succeed before Tare exports text; partial cloud transcripts are not exported as successful results.

Uploaded Files API objects are deleted after their interaction completes. Interactions use `store=false`. API keys are sent in Google API headers only—not in upload URLs, transcript files, or logs.

## Modes and validation

Verbatim mode is the default and preserves spoken content. Smart mode is optional readability-oriented output. Tare validates provider-incompatible combinations locally, including smart mode with annotations and custom vocabulary combined with word timestamps or speaker diarization.

When a language is selected, Tare sends a supported BCP-47 hint. Auto Detect sends the documented empty language list. Vocabulary terms are trimmed, de-duplicated, and capped before upload.

Consult Google's current documentation for provider-side privacy, quota, retention, and model behavior:

- [Audio transcription guide](https://ai.google.dev/gemini-api/docs/transcribe)
- [Files API](https://ai.google.dev/gemini-api/docs/files)
- [Rate limits](https://ai.google.dev/gemini-api/docs/rate-limits)
