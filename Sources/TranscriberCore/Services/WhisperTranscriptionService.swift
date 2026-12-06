import Foundation

public enum WhisperTranscriptionError: Error, LocalizedError {
    case pythonMissing
    case scriptMissing
    case emptyResult
    case invalidResult(String)
    case backendUnavailable(modelName: String, backendName: String)
    case modelCacheIncomplete(modelName: String)
    case modelResourceUnavailable(modelName: String, reason: String)
    case transcriptionFailed(modelName: String)

    public var errorDescription: String? {
        switch self {
        case .pythonMissing:
            return "The local transcription backend is not installed. Open Models and download a local model; Tare installs the small backend it needs on demand."
        case .scriptMissing:
            return "The local transcription bridge script is missing from the app bundle."
        case .emptyResult:
            return "Local transcription finished without transcript text."
        case .invalidResult(let reason):
            return "Local transcription returned an invalid result: \(reason)"
        case .backendUnavailable(let modelName, let backendName):
            return "Tare cannot use \(modelName) yet because the \(backendName) backend is missing. Repair Tare's local backend, then choose Retry."
        case .modelCacheIncomplete(let modelName):
            return "Tare found \(modelName) in the local cache, but its files are incomplete or incompatible. Open Models to remove it or choose another model."
        case .modelResourceUnavailable(let modelName, let reason):
            return "Tare cannot run \(modelName) on this Mac. \(reason)"
        case .transcriptionFailed(let modelName):
            return "Tare could not transcribe this file with \(modelName). Check that the local model is available, then choose Retry."
        }
    }
}

public final class WhisperTranscriptionService {
    private let runner: ProcessRunner
    private let pythonURL: URL
    private let scriptURL: URL
    private let decoder = JSONDecoder()

    public init(
        runner: ProcessRunner = ProcessRunner(),
        pythonURL: URL? = nil,
        scriptURL: URL? = nil
    ) throws {
        self.runner = runner

        guard let resolvedPythonURL = pythonURL ?? Self.resolvePythonURL() else {
            throw WhisperTranscriptionError.pythonMissing
        }

        guard let resolvedScriptURL = scriptURL ?? Self.resolveScriptURL() else {
            throw WhisperTranscriptionError.scriptMissing
        }

        self.pythonURL = resolvedPythonURL
        self.scriptURL = resolvedScriptURL
    }

    /// Progress reported while a local transcription runs.
    public struct Progress: Sendable {
        public let completedChunks: Int
        public let totalChunks: Int
        public let phase: String

        public var fraction: Double {
            guard totalChunks > 0 else { return 0 }
            return Double(completedChunks) / Double(totalChunks)
        }
    }

    public func transcribe(
        audioURL: URL,
        sourceName: String,
        localeIdentifier: String,
        modelIdentifier: String,
        chunkSeconds: Int = 0,
        chunkWorkerCount: Int = 1,
        wordTimestamps: Bool = false,
        progress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> Transcript {
        let resultURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Tare", isDirectory: true)
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("json")

        try FileManager.default.createDirectory(
            at: resultURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var arguments = [
            scriptURL.path,
            "--audio", audioURL.path,
            "--output", resultURL.path,
            "--model", modelIdentifier
        ]

        if let languageCode = Self.languageCode(from: localeIdentifier) {
            arguments.append(contentsOf: ["--language", languageCode])
        }

        if chunkSeconds > 0 {
            arguments.append(contentsOf: ["--chunk-seconds", String(chunkSeconds)])
        }

        if chunkWorkerCount > 1 {
            arguments.append(contentsOf: ["--chunk-workers", String(chunkWorkerCount)])
        }

        if wordTimestamps {
            arguments.append("--word-timestamps")
        }

        var environment = Self.transcriptionEnvironment()
        // Transcription must use the model already approved through the
        // Models tab; it must not turn a batch into an implicit multi-GB download.
        environment["HF_HUB_OFFLINE"] = "1"

        do {
            _ = try await runner.run(
                executableURL: pythonURL,
                arguments: arguments,
                environment: environment,
                forwardOutput: true,
                inheritEnvironment: false,
                onStandardError: { line in
                    Self.emitProgress(from: line, progress: progress)
                }
            )
        } catch {
            throw Self.userFacingError(error, modelIdentifier: modelIdentifier)
        }

        let data = try Data(contentsOf: resultURL)
        let payload: WhisperTranscriptPayload

        do {
            payload = try decoder.decode(WhisperTranscriptPayload.self, from: data)
        } catch {
            throw WhisperTranscriptionError.invalidResult(error.localizedDescription)
        }

        let fullText = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else {
            throw WhisperTranscriptionError.emptyResult
        }

        let segments = payload.segments.enumerated().map { offset, segment -> TranscriptSegment in
            let words = segment.words.enumerated().map { wordOffset, word in
                TranscriptWord(
                    index: wordOffset + 1,
                    startTime: word.start,
                    duration: max(word.end - word.start, 0.05),
                    text: word.word.trimmingCharacters(in: .whitespacesAndNewlines),
                    probability: word.probability
                )
            }

            return TranscriptSegment(
                index: offset + 1,
                startTime: segment.start,
                duration: max(segment.end - segment.start, 0.2),
                text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
                speaker: segment.speaker,
                words: words.filter { !$0.text.isEmpty }
            )
        }

        return Transcript(
            sourceName: sourceName,
            localeIdentifier: payload.language ?? localeIdentifier,
            fullText: fullText,
            segments: segments
        )
    }

    /// Extracts `i` and `N` from a `Finished chunk i/N (P%)` line.
    ///
    /// The counts are read as whole numbers, not as loose digit characters,
    /// because the line also carries a percentage and a two-digit index:
    /// `Finished chunk 12/12 (100%)` contains seven digits, and taking the
    /// first two would report 1 of 2.
    public static func parseChunkProgressLine(_ line: String) -> (completed: Int, total: Int)? {
        let prefix = "Finished chunk "
        guard line.hasPrefix(prefix) else { return nil }

        let counts = line.dropFirst(prefix.count)
            .prefix { !$0.isWhitespace }
            .split(separator: "/", omittingEmptySubsequences: false)

        guard counts.count == 2,
              let completed = Int(counts[0]),
              let total = Int(counts[1]),
              total > 0,
              // A malformed line must not rewind the bar or report a fraction
              // above one.
              completed >= 0,
              completed <= total else { return nil }

        return (completed, total)
    }

    private static func emitProgress(from line: String, progress: (@Sendable (Progress) -> Void)?) {
        guard let progress else { return }

        if let parsed = parseChunkProgressLine(line) {
            progress(Progress(
                completedChunks: parsed.completed,
                totalChunks: parsed.total,
                phase: parsed.total > 1
                    ? "Transcribing chunk \(parsed.completed) of \(parsed.total)"
                    : "Transcribing"
            ))
            return
        }

        if line.hasPrefix("MLX-Audio: loading ") {
            let model = line.replacingOccurrences(of: "MLX-Audio: loading ", with: "")
            progress(Progress(completedChunks: 0, totalChunks: 0, phase: "Loading \(model)"))
        }
    }

    public static func resolvePythonURL() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["TARE_PYTHON"], FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        if let installedPython = BackendEnvironmentService.installedPythonURL() {
            return installedPython
        }

        return candidateRootURLs()
            .map { $0.appendingPathComponent(".venv/bin/python") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func userFacingError(_ error: Error, modelIdentifier: String) -> WhisperTranscriptionError {
        let modelName = WhisperModelPreset.preset(for: modelIdentifier)?.displayName ?? modelIdentifier
        let backendName: String
        if WhisperModelPreset.isCanary(modelIdentifier) {
            backendName = "Canary-Qwen MLX"
        } else {
            switch WhisperModelPreset.preset(for: modelIdentifier)?.backend {
            case .mlxAudio:
                backendName = "MLX-Audio"
            case .canary:
                backendName = "Canary-Qwen MLX"
            case .mlxVoxtral:
                backendName = "Voxtral MLX"
            case .parakeet:
                backendName = "Parakeet"
            case .moss:
                backendName = "MOSS"
            case .geminiTranscribe:
                backendName = "Gemini 3.5 Transcribe"
            default:
                backendName = "MLX Whisper"
            }
        }

        if case let ProcessRunnerError.nonZeroExit(_, _, stderr) = error {
            let normalized = stderr.lowercased()
            if normalized.contains("dependencies are missing") || normalized.contains("modulenotfounderror") {
                return .backendUnavailable(modelName: modelName, backendName: backendName)
            }
            if normalized.contains("config not found") || normalized.contains("file not found") ||
                normalized.contains("cache is incomplete") || normalized.contains("weights are missing") ||
                normalized.contains("local hugging face cache") {
                return .modelCacheIncomplete(modelName: modelName)
            }
            if normalized.contains("maximum allowed buffer size") ||
                normalized.contains("metal buffer") ||
                normalized.contains("unified memory") {
                return .modelResourceUnavailable(
                    modelName: modelName,
                    reason: "Its full-precision load exceeds this Mac's Metal memory limit. Choose Parakeet v3 or Qwen3-ASR 1.7B 6-bit."
                )
            }
        }

        return .transcriptionFailed(modelName: modelName)
    }

    public static func resolveScriptURL() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["TARE_SCRIPT"], FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        let bundleResourceURL = Bundle.main.resourceURL?.appendingPathComponent("mlx_transcribe.py")
        if let bundleResourceURL, FileManager.default.fileExists(atPath: bundleResourceURL.path) {
            return bundleResourceURL
        }

        return candidateRootURLs()
            .map { $0.appendingPathComponent("script/mlx_transcribe.py") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public static func candidateRootURLs() -> [URL] {
        var urls: [URL] = []
        let currentDirectoryURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        urls.append(currentDirectoryURL)

        let bundleURL = Bundle.main.bundleURL
        urls.append(bundleURL.deletingLastPathComponent().deletingLastPathComponent())
        urls.append(bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())

        var seenPaths = Set<String>()
        return urls.filter { url in
            let path = url.standardizedFileURL.path
            guard !seenPaths.contains(path) else { return false }
            seenPaths.insert(path)
            return true
        }
    }

    public static func transcriptionEnvironment(
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let applicationSupportURL: URL
        if let runtimeRoot = processEnvironment["TARE_RUNTIME_ROOT"], !runtimeRoot.isEmpty {
            applicationSupportURL = URL(fileURLWithPath: runtimeRoot, isDirectory: true)
        } else {
            applicationSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        }
        let managedFFmpegBin = applicationSupportURL
            .appendingPathComponent("Tare/runtime/ffmpeg/bin")
            .path
        let fallbackPath = "\(managedFFmpegBin):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        var environment = [
            "PYTHONUNBUFFERED": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
            "PATH": fallbackPath
        ]

        if let existingPath = processEnvironment["PATH"], !existingPath.isEmpty {
            environment["PATH"] = "\(fallbackPath):\(existingPath)"
        }

        // Keep backend subprocesses on a deliberately small environment. In
        // particular, unrelated API tokens in the parent process are not
        // forwarded to model adapters or pip. The keys below are required for
        // caches, temporary files, Python/pip TLS, and explicit user opt-ins.
        let allowedKeys = [
            "HOME",
            "TMPDIR",
            "LANG",
            "LC_ALL",
            "SSL_CERT_FILE",
            "HF_HOME",
            "HF_HUB_CACHE",
            "HF_HUB_OFFLINE",
            "HF_TOKEN",
            "TARE_ALLOW_REMOTE_CODE",
            "TARE_ALLOW_CANARY_REMOTE_CODE",
            "TARE_CHUNK_SECONDS",
            "TARE_MOSS_DEVICE",
            "TARE_MOSS_DTYPE",
            "TARE_MOSS_MAX_LENGTH",
            "TARE_MOSS_MAX_NEW_TOKENS",
            "TARE_MLX_CACHE_MB",
            "TARE_PARAKEET_CHUNK_SECONDS",
            "TARE_VOXTRAL_CHUNK_SECONDS",
            "TARE_VOXTRAL_MAX_NEW_TOKENS"
        ]
        for key in allowedKeys {
            if let value = processEnvironment[key], !value.isEmpty {
                environment[key] = value
            }
        }

        return environment
    }

    public static func languageCode(from identifier: String) -> String? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowered = trimmed.lowercased()
        if ["auto", "detect", "auto-detect", "automatic"].contains(lowered) {
            return nil
        }

        if let languageCode = Locale(identifier: trimmed).language.languageCode?.identifier {
            return languageCode
        }

        return lowered
            .split(whereSeparator: { $0 == "_" || $0 == "-" })
            .first
            .map(String.init)
    }
}

private struct WhisperTranscriptPayload: Decodable {
    var text: String
    var segments: [WhisperSegmentPayload]
    var language: String?
}

private struct WhisperSegmentPayload: Decodable {
    var start: TimeInterval
    var end: TimeInterval
    var text: String
    var speaker: String?
    var words: [WhisperWordPayload] = []

    private enum CodingKeys: String, CodingKey {
        case start
        case end
        case text
        case speaker
        case words
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(TimeInterval.self, forKey: .start)
        end = try container.decode(TimeInterval.self, forKey: .end)
        text = try container.decode(String.self, forKey: .text)
        speaker = try container.decodeIfPresent(String.self, forKey: .speaker)
        words = try container.decodeIfPresent([WhisperWordPayload].self, forKey: .words) ?? []
    }
}

private struct WhisperWordPayload: Decodable {
    var word: String
    var start: TimeInterval
    var end: TimeInterval
    var probability: Double?
}
