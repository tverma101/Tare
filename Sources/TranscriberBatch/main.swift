import Foundation
import Darwin
import TranscriberCore

@main
enum TranscriberBatch {
    static func main() async {
        do {
            try await run()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            fputs("Transcription failed: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func run() async throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var outputRootDirectory = OutputFolderPlanner.defaultRootDirectory()
        var outputWasSpecified = false
        var useSourceOutputDirectory = false
        var createBatchFolder = true
        var attachCaptionedVideoToSource = true
        var modelIdentifier = WhisperModelPreset.parakeetV3.id
        var modelWasSpecified = false
        var localeIdentifier = WhisperLanguagePreset.auto.id
        var chunkSeconds = 600
        var chunkWorkerCount = 1
        var combineOutput = false
        var formats: Set<ExportFormat> = [.text]
        var requestedBackend: Backend?
        var geminiVocabulary: [String] = []
        var geminiSpeakerDiarization = false

        func consumeValue(after option: String) throws -> String {
            guard let optionIndex = arguments.firstIndex(of: option), optionIndex + 1 < arguments.count else {
                throw BatchError.message("Missing value for \(option)")
            }

            let value = arguments.remove(at: optionIndex + 1)
            arguments.remove(at: optionIndex)
            return value
        }

        if arguments.contains("--help") || arguments.isEmpty {
            printUsage()
            return
        }

        if arguments.contains("--output") {
            outputRootDirectory = URL(fileURLWithPath: try consumeValue(after: "--output"), isDirectory: true)
            outputWasSpecified = true
        }

        if arguments.contains("--output-source-folder") {
            arguments.removeAll { $0 == "--output-source-folder" }
            useSourceOutputDirectory = true
        }

        if arguments.contains("--flat-output") {
            arguments.removeAll { $0 == "--flat-output" }
            createBatchFolder = false
        }

        if arguments.contains("--attach-to-source") {
            arguments.removeAll { $0 == "--attach-to-source" }
            attachCaptionedVideoToSource = true
        }

        if arguments.contains("--combine") {
            arguments.removeAll { $0 == "--combine" }
            combineOutput = true
        }

        if arguments.contains("--model") {
            modelIdentifier = WhisperModelPreset.normalizedIdentifier(try consumeValue(after: "--model"))
            modelWasSpecified = true
        }

        if arguments.contains("--language") {
            localeIdentifier = try consumeValue(after: "--language")
        }

        if arguments.contains("--locale") {
            localeIdentifier = try consumeValue(after: "--locale")
        }

        if arguments.contains("--chunk-seconds") {
            chunkSeconds = Int(try consumeValue(after: "--chunk-seconds")) ?? chunkSeconds
        }

        if arguments.contains("--chunk-workers") {
            chunkWorkerCount = Int(try consumeValue(after: "--chunk-workers")) ?? chunkWorkerCount
        }

        if arguments.contains("--backend") {
            let rawBackend = try consumeValue(after: "--backend")
            switch rawBackend.lowercased() {
            case "local":
                requestedBackend = .local
            case "gemini", "cloud":
                requestedBackend = .gemini
            default:
                throw BatchError.message("Unknown backend '\(rawBackend)'. Use --backend local or --backend gemini.")
            }
        }

        if arguments.contains("--gemini-vocabulary") {
            let rawVocabulary = try consumeValue(after: "--gemini-vocabulary")
            geminiVocabulary = GeminiTranscriptionOptions.vocabularyTerms(from: rawVocabulary)
            guard !geminiVocabulary.isEmpty else {
                throw BatchError.message("No usable terms in --gemini-vocabulary.")
            }
        }

        if arguments.contains("--gemini-speakers") {
            arguments.removeAll { $0 == "--gemini-speakers" }
            geminiSpeakerDiarization = true
        }

        if arguments.contains("--formats") {
            let rawFormats = try consumeValue(after: "--formats")
            let parsedFormats = Set(rawFormats.split(separator: ",").compactMap { exportFormat(from: String($0)) })
            guard !parsedFormats.isEmpty else {
                throw BatchError.message("No valid export formats in \(rawFormats)")
            }
            let textFormats = parsedFormats.intersection(textSidecarFormats)
            formats = textFormats.isEmpty ? [.text] : textFormats
        }

        let inputURLs = SupportedMedia.preferredMacCompatibleURLs(
            from: arguments.map { URL(fileURLWithPath: $0) }
        )

        guard !inputURLs.isEmpty else {
            throw BatchError.message("No supported macOS-compatible media files were provided.")
        }

        // The backend is picked from the model unless --backend forces one.
        // --model gemini-3.5-transcribe routes to the cloud backend the same
        // way the app's model picker does.
        let backend: Backend
        switch requestedBackend {
        case .some(.gemini):
            backend = .gemini
            if modelWasSpecified, !WhisperModelPreset.isGeminiTranscribe(modelIdentifier) {
                printLine("--backend gemini uses \(WhisperModelPreset.gemini35Transcribe.id); ignoring --model \(modelIdentifier).")
                modelIdentifier = WhisperModelPreset.gemini35Transcribe.id
            } else if !modelWasSpecified {
                modelIdentifier = WhisperModelPreset.gemini35Transcribe.id
            }
        case .some(.local):
            guard !WhisperModelPreset.isGeminiTranscribe(modelIdentifier) else {
                throw BatchError.message(
                    "\(WhisperModelPreset.gemini35Transcribe.id) is the cloud model; drop --backend local or choose a local --model."
                )
            }
            backend = .local
        case .none:
            backend = WhisperModelPreset.isGeminiTranscribe(modelIdentifier) ? .gemini : .local
        }

        // A bare CLI has no bundle identifier, so `UserDefaults.standard` resolves to
        // a different preferences domain than the app's. Naming the app's domain
        // reads the same key metadata the app wrote; the Keychain service string
        // stays the store default, so both find the same secrets.
        let keyStore = GeminiAPIKeyStore(
            defaults: UserDefaults(suiteName: "com.tejas.Tare") ?? .standard
        )
        let geminiCredentials: [GeminiAPIKeyCredential]
        var geminiOptions = GeminiTranscriptionOptions.default
        if backend == .gemini {
            geminiCredentials = try loadGeminiCredentials(keyStore: keyStore)
            // Google forbids combining custom vocabulary with annotated output,
            // so vocabulary silently drops word timestamps rather than failing
            // after the user asked for both.
            geminiOptions = GeminiTranscriptionOptions(
                mode: .verbatim,
                wordTimestamps: geminiVocabulary.isEmpty,
                speakerDiarization: geminiSpeakerDiarization,
                customVocabulary: geminiVocabulary
            )
            do {
                geminiOptions = try geminiOptions.validated()
            } catch {
                throw BatchError.message(error.localizedDescription)
            }
        } else {
            geminiCredentials = []
        }

        if useSourceOutputDirectory && !outputWasSpecified {
            outputRootDirectory = OutputFolderPlanner.sourceOutputRootDirectory(
                for: inputURLs,
                fallback: outputRootDirectory
            )
        }

        let transcriber: WhisperTranscriptionService?
        if backend == .local {
            transcriber = try WhisperTranscriptionService()
        } else {
            transcriber = nil
        }

        let outputDirectory: URL
        if createBatchFolder {
            outputDirectory = try OutputFolderPlanner.createBatchDirectory(
                rootDirectory: outputRootDirectory,
                sourceURLs: inputURLs
            )
        } else {
            outputDirectory = outputRootDirectory
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        }

        let extractor: FFmpegAudioExtractor
        if let existingExtractor = try? FFmpegAudioExtractor() {
            extractor = existingExtractor
        } else {
            printLine("Preparing media tools")
            let ffmpegURL = try await FFmpegAudioExtractor.ensureFFmpegAvailable()
            extractor = try FFmpegAudioExtractor(ffmpegURL: ffmpegURL)
        }
        let exporter = TranscriptExporter()
        let transcriptLinker = TranscriptLinker()
        let captionedVideoExporter = CaptionedVideoExporter()
        let audioLyricsEmbedder = AudioLyricsEmbedder()
        let geminiService = GeminiTranscriptionService()
        let batchStartedAt = Date()

        printLine("Output folder: \(outputDirectory.path)")

        // Only used with --combine: every input's transcript, waiting to be
        // written as one.
        var combinedParts: [(sourceURL: URL, transcript: Transcript)] = []

        for (offset, sourceURL) in inputURLs.enumerated() {
            let fileStartedAt = Date()
            logStep("Checking audio: \(sourceURL.lastPathComponent)", offset: offset, total: inputURLs.count, startedAt: batchStartedAt)
            let audioLevel = try await extractor.measureAudioLevel(of: sourceURL)
            let effectiveModelIdentifier = WhisperModelPreset.optimizedIdentifier(
                modelIdentifier,
                languageCode: WhisperTranscriptionService.languageCode(from: localeIdentifier)
            )

            let transcript: Transcript
            if audioLevel.isEffectivelySilent {
                let maxVolumeText = audioLevel.maxVolumeDB.map { String(format: "%.1f dB", $0) } ?? "unknown"
                logStep("No audible speech detected; exporting silence note", offset: offset, total: inputURLs.count, startedAt: batchStartedAt)
                transcript = Transcript(
                    sourceName: sourceURL.lastPathComponent,
                    localeIdentifier: localeIdentifier,
                    fullText: "No audible speech detected. Maximum audio level: \(maxVolumeText).",
                    segments: []
                )
            } else {
                logStep("Extracting audio", offset: offset, total: inputURLs.count, startedAt: batchStartedAt)
                let audioURL = try await extractor.extractAudio(from: sourceURL)
                defer { try? FileManager.default.removeItem(at: audioURL) }

                logStep("Transcribing with \(effectiveModelIdentifier)", offset: offset, total: inputURLs.count, startedAt: batchStartedAt)
                switch backend {
                case .local:
                    guard let transcriber else {
                        throw BatchError.message(ModelManagerError.pythonMissing.localizedDescription)
                    }
                    transcript = try await transcriber.transcribe(
                        audioURL: audioURL,
                        sourceName: sourceURL.lastPathComponent,
                        localeIdentifier: localeIdentifier,
                        modelIdentifier: effectiveModelIdentifier,
                        chunkSeconds: WhisperModelPreset.usesLongFormInference(effectiveModelIdentifier)
                            ? 0
                            : max(0, chunkSeconds),
                        chunkWorkerCount: max(1, chunkWorkerCount),
                        wordTimestamps: true
                    )
                case .gemini:
                    // The service plans safe chunks, uploads, and fails over
                    // across the saved keys; only labels, never keys, reach the
                    // progress output.
                    transcript = try await geminiService.transcribe(
                        audioURL: audioURL,
                        sourceName: sourceURL.lastPathComponent,
                        localeIdentifier: localeIdentifier,
                        credentials: geminiCredentials,
                        options: geminiOptions,
                        audioExtractor: extractor,
                        progress: { geminiProgress in
                            printLine("  \(geminiProgress.phase)")
                        },
                        onCredentialUsed: { credentialID in
                            keyStore.markUsed(credentialID)
                        }
                    )
                }
            }

            logStep("Exporting", offset: offset, total: inputURLs.count, startedAt: batchStartedAt)
            if combineOutput && inputURLs.count > 1 {
                // Parts are held back so the whole batch is written as one
                // transcript on a single continuous timeline.
                combinedParts.append((sourceURL, transcript))
            } else {
                var outputURLs: [URL] = []
                let exportFormats = formats.intersection(textSidecarFormats)

                if !exportFormats.isEmpty {
                    outputURLs = try await exporter.export(
                        transcript,
                        sourceURL: sourceURL,
                        to: outputDirectory,
                        formats: exportFormats
                    )
                }

                let manifestURL = transcriptLinker.manifestURL(
                    for: sourceURL,
                    outputDirectory: outputDirectory
                )
                let linkMetadata = transcriptLinker.metadata(
                    for: transcript,
                    sourceURL: sourceURL,
                    transcriptURLs: outputURLs,
                    manifestURL: manifestURL,
                    modelIdentifier: effectiveModelIdentifier
                )

                if attachCaptionedVideoToSource,
                   SupportedMedia.videoExtensions.contains(sourceURL.pathExtension.lowercased()),
                   !transcript.segments.isEmpty {
                    logStep("Embedding subtitles in source video", offset: offset, total: inputURLs.count, startedAt: batchStartedAt)
                    let attachedVideo = try await captionedVideoExporter.attachToSource(
                        sourceURL: sourceURL,
                        captions: exporter.srtDocument(for: transcript),
                        localeIdentifier: transcript.localeIdentifier
                    )
                    outputURLs.append(attachedVideo.outputURL)
                    if attachedVideo.replacedSource {
                        printLine("  attached \(attachedVideo.outputURL.path)")
                    } else {
                        printLine("  packaged \(attachedVideo.outputURL.path)")
                    }
                    if let backupURL = attachedVideo.backupURL {
                        printLine("  backup \(backupURL.path)")
                    }
                }

                if attachCaptionedVideoToSource,
                   AudioLyricsEmbedder.canAttachLyrics(to: sourceURL) {
                    logStep("Embedding lyrics in source audio", offset: offset, total: inputURLs.count, startedAt: batchStartedAt)
                    let attachedAudio = try await audioLyricsEmbedder.attachToSource(
                        sourceURL: sourceURL,
                        lyrics: exporter.appleMusicLyricsDocument(for: transcript),
                        linkMetadata: linkMetadata
                    )
                    outputURLs.append(attachedAudio.outputURL)
                    printLine("  attached lyrics \(attachedAudio.outputURL.path)")
                    printLine("  backup \(attachedAudio.backupURL.path)")
                }

                let writtenManifestURL = try transcriptLinker.write(linkMetadata)
                outputURLs.append(writtenManifestURL)

                for outputURL in outputURLs {
                    printLine("  wrote \(outputURL.path)")
                }
            }

            let fileElapsed = Date().timeIntervalSince(fileStartedAt)
            logCompleted("Completed \(sourceURL.lastPathComponent) in \(formatDuration(fileElapsed))", completed: offset + 1, total: inputURLs.count, startedAt: batchStartedAt)
        }

        if combinedParts.count > 1 {
            logStep("Writing one transcript for \(combinedParts.count) files", offset: inputURLs.count - 1, total: inputURLs.count, startedAt: batchStartedAt)
            try await writeCombinedTranscript(
                parts: combinedParts,
                to: outputDirectory,
                formats: formats,
                modelIdentifier: WhisperModelPreset.normalizedIdentifier(modelIdentifier),
                exporter: exporter,
                transcriptLinker: transcriptLinker
            )
        }
    }

    /// Writes every input as one transcript: the parts are folded onto a
    /// single continuous timeline, exported once under one name, and linked
    /// from each source so any of them rediscovers the combined result.
    private static func writeCombinedTranscript(
        parts: [(sourceURL: URL, transcript: Transcript)],
        to outputDirectory: URL,
        formats: Set<ExportFormat>,
        modelIdentifier: String,
        exporter: TranscriptExporter,
        transcriptLinker: TranscriptLinker
    ) async throws {
        let firstPart = parts[0]
        let merged = try TranscriptMerger.merge(
            parts.map { TranscriptPart(sourceName: $0.sourceURL.lastPathComponent, transcript: $0.transcript) }
        )

        let naming = TranscriptNamingService.deterministicSuggestion(for: firstPart.sourceURL)
        let transcriptDirectory = try OutputFolderPlanner.createTranscriptDirectory(
            rootDirectory: outputDirectory,
            title: naming.folderName
        )
        let baseName = OutputFolderPlanner.sanitizedBaseName(naming.title)
        var outputURLs: [URL] = []
        let exportFormats = formats.intersection(textSidecarFormats)

        if !exportFormats.isEmpty {
            outputURLs = try await exporter.export(
                merged,
                sourceURL: firstPart.sourceURL,
                to: transcriptDirectory,
                formats: exportFormats,
                baseName: baseName
            )
        }

        let sourcePaths = parts.map { $0.sourceURL.standardizedFileURL.path }
        let sourceNames = parts.map { $0.sourceURL.lastPathComponent }
        let manifestURL = transcriptLinker.manifestURL(
            for: firstPart.sourceURL,
            outputDirectory: transcriptDirectory,
            baseName: baseName
        )

        func linkMetadata(for sourceURL: URL) -> TranscriptLinkMetadata {
            transcriptLinker.metadata(
                for: merged,
                sourceURL: sourceURL,
                transcriptURLs: outputURLs,
                manifestURL: manifestURL,
                modelIdentifier: modelIdentifier,
                displayName: naming.title,
                folderName: naming.folderName,
                namingProvider: naming.provider,
                namingModelIdentifier: naming.modelIdentifier,
                namingStrategy: naming.strategy,
                transcriptDirectoryURL: transcriptDirectory,
                sourcePaths: sourcePaths,
                sourceNames: sourceNames
            )
        }

        var metadata = linkMetadata(for: firstPart.sourceURL)
        metadata.transcriptPaths = outputURLs.map { $0.standardizedFileURL.path }
        outputURLs.append(try transcriptLinker.write(metadata))

        for sourceURL in parts.dropFirst().map(\.sourceURL) {
            var memberMetadata = linkMetadata(for: sourceURL)
            memberMetadata.transcriptPaths = outputURLs.map { $0.standardizedFileURL.path }
            transcriptLinker.writeSourceSidecar(memberMetadata)
        }

        for outputURL in outputURLs {
            printLine("  wrote \(outputURL.path)")
        }
    }

    private static func printUsage() {
        print(
            """
            usage: TranscriberBatch [--backend local|gemini] [--output DIR] [--output-source-folder] [--flat-output] [--attach-to-source] [--combine] [--model MODEL] [--language auto|CODE] [--chunk-seconds N] [--chunk-workers N] [--formats text,timestampedText] [--gemini-speakers] [--gemini-vocabulary TERM,TERM,...] FILE...

            The backend follows the model: --model gemini-3.5-transcribe transcribes through Google Gemini, and every other model transcribes locally. --backend forces one; --backend gemini ignores --model, and --backend local rejects the cloud model. Gemini reads its enabled API keys from the macOS Keychain (saved by the Tare app); for one headless run, TARE_GEMINI_API_KEY supplies the key instead and is not stored.

            Supported videos and audio files are embedded automatically. Sidecar text defaults to a plain transcript; timestampedText adds the annotated text file. With --combine, several inputs become one transcript on a single continuous timeline, with a heading naming each file. --gemini-speakers adds speaker labels to Gemini output; --gemini-vocabulary biases Gemini toward the listed terms (it drops word timestamps, which Google does not allow with vocabulary).
            """
        )
    }

    /// Resolves the cloud credentials for a Gemini run without ever logging a
    /// key: the Keychain store stays the source of truth, and an environment
    /// variable supplied by the caller only covers this one run.
    private static func loadGeminiCredentials(keyStore: GeminiAPIKeyStore) throws -> [GeminiAPIKeyCredential] {
        if let environmentKey = ProcessInfo.processInfo.environment["TARE_GEMINI_API_KEY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !environmentKey.isEmpty {
            printLine("Gemini backend: using the API key from TARE_GEMINI_API_KEY for this run (it is not stored).")
            return [GeminiAPIKeyCredential(id: UUID(), apiKey: environmentKey, label: "TARE_GEMINI_API_KEY")]
        }

        let credentials: [GeminiAPIKeyCredential]
        do {
            credentials = try keyStore.activeCredentials()
        } catch {
            throw BatchError.message(
                "Could not read the Gemini API keys from the macOS Keychain: \(error.localizedDescription)"
            )
        }
        guard !credentials.isEmpty else {
            throw BatchError.message(
                "No enabled Gemini API keys were found in the macOS Keychain. Add one in Tare's Settings under Cloud, or pass this run's key in the TARE_GEMINI_API_KEY environment variable."
            )
        }
        printLine(
            "Gemini backend: using \(credentials.count) enabled API key\(credentials.count == 1 ? "" : "s") from the macOS Keychain."
        )
        return credentials
    }

    private static func exportFormat(from rawValue: String) -> ExportFormat? {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch normalized.lowercased() {
        case "plain", "plaintext", "plain-text", "plain_transcript", "plain-transcript":
            return .text
        case "timestamped", "timestampedtext", "timestamped-text", "timestamped_transcript", "timestamped-transcript", "annotated":
            return .timestampedText
        default:
            return ExportFormat(rawValue: normalized)
        }
    }

    private static var textSidecarFormats: Set<ExportFormat> { ExportFormat.sidecarFormats }

    private static func logStep(_ message: String, offset: Int, total: Int, startedAt: Date) {
        let elapsed = Date().timeIntervalSince(startedAt)
        let eta: String
        if offset > 0 {
            let average = elapsed / Double(offset)
            eta = formatDuration(average * Double(max(total - offset, 0)))
        } else {
            eta = "estimating"
        }

        printLine("[\(min(offset + 1, total))/\(total)] \(message) | elapsed \(formatDuration(elapsed)) | eta \(eta)")
    }

    private static func logCompleted(_ message: String, completed: Int, total: Int, startedAt: Date) {
        let elapsed = Date().timeIntervalSince(startedAt)
        let average = elapsed / Double(max(completed, 1))
        let eta = average * Double(max(total - completed, 0))
        printLine("[\(completed)/\(total)] \(message) | elapsed \(formatDuration(elapsed)) | eta \(formatDuration(eta))")
    }

    private static func printLine(_ message: String) {
        print(message)
        fflush(stdout)
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let rounded = max(0, Int(seconds.rounded()))
        let hours = rounded / 3600
        let minutes = (rounded % 3600) / 60
        let seconds = rounded % 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        }
        return "\(seconds)s"
    }
}

private enum Backend {
    case local
    case gemini
}

enum BatchError: Error, LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message):
            return message
        }
    }
}
