import CryptoKit
import Foundation

public enum FFmpegAudioExtractorError: Error, LocalizedError {
    case ffmpegMissing
    case ffmpegUnavailable(String)
    case durationUnavailable
    case extractionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .ffmpegMissing:
            return "Tare could not find ffmpeg. It will download a private ffmpeg runtime automatically when transcription starts; check the network and retry if that download failed."
        case .ffmpegUnavailable(let message):
            return "Tare could not prepare its private ffmpeg runtime. \(message)"
        case .durationUnavailable:
            return "Tare could not determine the audio duration, so it cannot safely size a cloud transcription request."
        case .extractionFailed(let reason):
            return "Audio extraction failed: \(reason)"
        }
    }
}

public final class FFmpegAudioExtractor {
    private let fileManager: FileManager
    private let runner: ProcessRunner
    private let ffmpegURL: URL

    public init(
        fileManager: FileManager = .default,
        runner: ProcessRunner = ProcessRunner(),
        ffmpegURL: URL? = nil
    ) throws {
        self.fileManager = fileManager
        self.runner = runner

        guard let resolvedURL = ffmpegURL ?? Self.resolveExecutable(named: "ffmpeg") else {
            throw FFmpegAudioExtractorError.ffmpegMissing
        }

        self.ffmpegURL = resolvedURL
    }

    private func currentFFmpegURL() async throws -> URL {
        if fileManager.isExecutableFile(atPath: ffmpegURL.path),
           await Self.ffmpegWorks(at: ffmpegURL, runner: runner) {
            return ffmpegURL
        }
        return try await Self.ensureFFmpegAvailable(runner: runner)
    }

    public func extractAudio(from sourceURL: URL, preserveSourceQuality: Bool = false) async throws -> URL {
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("Tare", isDirectory: true)
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let outputURL = directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(preserveSourceQuality ? "flac" : "wav")

        var arguments = [
            "-hide_banner",
            "-loglevel", "error",
            "-nostdin",
            "-y",
            "-i", sourceURL.path,
            "-vn",
            "-map", "0:a:0"
        ]
        if preserveSourceQuality {
            arguments += ["-c:a", "flac"]
        } else {
            arguments += ["-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le"]
        }
        arguments.append(outputURL.path)
        let resolvedFFmpegURL = try await currentFFmpegURL()

        do {
            _ = try await runner.run(
                executableURL: resolvedFFmpegURL,
                arguments: arguments,
                environment: ProcessRunner.localToolEnvironment(),
                inheritEnvironment: false
            )
            try validateOutputFile(outputURL)
        } catch let error as FFmpegAudioExtractorError {
            try? fileManager.removeItem(at: outputURL)
            throw error
        } catch {
            try? fileManager.removeItem(at: outputURL)
            throw FFmpegAudioExtractorError.extractionFailed(error.localizedDescription)
        }

        return outputURL
    }

    public func extractAudioChunk(
        from audioURL: URL,
        startTime: TimeInterval,
        duration: TimeInterval,
        preserveSourceQuality: Bool = false
    ) async throws -> URL {
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("Tare", isDirectory: true)
            .appendingPathComponent("GeminiChunks", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let outputURL = directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(preserveSourceQuality ? "flac" : "wav")
        let boundedStart = max(0, startTime)
        let boundedDuration = max(0.2, duration)

        var arguments = [
            "-hide_banner",
            "-loglevel", "error",
            "-nostdin",
            "-y",
            "-ss", String(format: "%.3f", boundedStart),
            "-i", audioURL.path,
            "-t", String(format: "%.3f", boundedDuration),
            "-vn",
            "-map", "0:a:0"
        ]
        if preserveSourceQuality {
            arguments += ["-c:a", "flac"]
        } else {
            arguments += ["-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le"]
        }
        arguments.append(outputURL.path)
        let resolvedFFmpegURL = try await currentFFmpegURL()

        do {
            _ = try await runner.run(
                executableURL: resolvedFFmpegURL,
                arguments: arguments,
                environment: ProcessRunner.localToolEnvironment(),
                inheritEnvironment: false
            )
            try validateOutputFile(outputURL)
        } catch let error as FFmpegAudioExtractorError {
            try? fileManager.removeItem(at: outputURL)
            throw error
        } catch {
            try? fileManager.removeItem(at: outputURL)
            throw FFmpegAudioExtractorError.extractionFailed(error.localizedDescription)
        }

        return outputURL
    }

    public func duration(of audioURL: URL) async throws -> TimeInterval {
        let resolvedFFmpegURL = try await currentFFmpegURL()

        do {
            let result = try await runner.run(
                executableURL: resolvedFFmpegURL,
                arguments: [
                    "-hide_banner",
                    "-nostdin",
                    "-i", audioURL.path,
                    "-f", "null",
                    "-"
                ],
                environment: ProcessRunner.localToolEnvironment(),
                inheritEnvironment: false
            )
            guard let duration = Self.parseDuration(from: result.stderr),
                  duration.isFinite,
                  duration > 0 else {
                throw FFmpegAudioExtractorError.durationUnavailable
            }
            return duration
        } catch let error as FFmpegAudioExtractorError {
            throw error
        } catch {
            throw FFmpegAudioExtractorError.extractionFailed(error.localizedDescription)
        }
    }

    public func silenceBoundaries(of audioURL: URL) async throws -> [TimeInterval] {
        let resolvedFFmpegURL = try await currentFFmpegURL()
        let result: ProcessResult
        do {
            result = try await runner.run(
                executableURL: resolvedFFmpegURL,
                arguments: [
                    "-hide_banner",
                    "-nostats",
                    "-nostdin",
                    "-i", audioURL.path,
                    "-map", "0:a:0",
                    "-af", "silencedetect=noise=-35dB:d=0.35",
                    "-f", "null",
                    "-"
                ],
                environment: ProcessRunner.localToolEnvironment(),
                inheritEnvironment: false
            )
        } catch {
            throw FFmpegAudioExtractorError.extractionFailed(error.localizedDescription)
        }

        return Self.parseSilenceBoundaries(from: result.stderr)
    }

    public func measureAudioLevel(of sourceURL: URL) async throws -> AudioLevelReport {
        let resolvedFFmpegURL = try await currentFFmpegURL()

        do {
            let result = try await runner.run(
                executableURL: resolvedFFmpegURL,
                arguments: [
                    "-hide_banner",
                    "-nostats",
                    "-nostdin",
                    "-i", sourceURL.path,
                    "-map", "0:a:0",
                    "-af", "volumedetect",
                    "-f", "null",
                    "-"
                ],
                environment: ProcessRunner.localToolEnvironment(),
                inheritEnvironment: false
            )

            return AudioLevelReport(stderr: result.stderr)
        } catch {
            throw FFmpegAudioExtractorError.extractionFailed(error.localizedDescription)
        }
    }

    public static func resolveExecutable(named executableName: String) -> URL? {
        var candidatePaths = [managedMediaToolURL(named: executableName).path]

        if ProcessInfo.processInfo.environment["TARE_USE_SYSTEM_FFMPEG"] != "0" {
            candidatePaths.append(contentsOf: [
                "/opt/homebrew/bin/\(executableName)",
                "/usr/local/bin/\(executableName)",
                "/usr/bin/\(executableName)",
                "/bin/\(executableName)"
            ])
            if let path = ProcessInfo.processInfo.environment["PATH"] {
                candidatePaths.append(contentsOf: path.split(separator: ":").map { "\($0)/\(executableName)" })
            }
        }

        var seen = Set<String>()
        return candidatePaths
            .filter { seen.insert($0).inserted }
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public static func ensureFFmpegAvailable(runner: ProcessRunner = ProcessRunner()) async throws -> URL {
        if let existing = resolveExecutable(named: "ffmpeg"),
           await ffmpegWorks(at: existing, runner: runner) {
            return existing
        }

        let managedFFmpeg = managedMediaToolURL(named: "ffmpeg")
        if FileManager.default.isExecutableFile(atPath: managedFFmpeg.path),
           await ffmpegWorks(at: managedFFmpeg, runner: runner) {
            return managedFFmpeg
        }

        do {
            try await installManagedFFmpeg(runner: runner)
        } catch let error as FFmpegAudioExtractorError {
            throw error
        } catch {
            throw FFmpegAudioExtractorError.ffmpegUnavailable(error.localizedDescription)
        }

        guard FileManager.default.isExecutableFile(atPath: managedFFmpeg.path) else {
            throw FFmpegAudioExtractorError.ffmpegUnavailable("The downloaded ffmpeg executable did not install correctly.")
        }
        return managedFFmpeg
    }

    private static func ffmpegWorks(at executableURL: URL, runner: ProcessRunner) async -> Bool {
        guard let result = try? await runner.run(
            executableURL: executableURL,
            arguments: ["-version"],
            environment: ProcessRunner.localToolEnvironment(),
            forwardOutput: false,
            inheritEnvironment: false
        ) else {
            return false
        }
        return result.exitCode == 0 && result.stdout.contains("ffmpeg version")
    }

    private static func installManagedFFmpeg(runner: ProcessRunner) async throws {
        #if arch(arm64)
        let wheelName = "imageio_ffmpeg-0.8.2-py3-none-macosx_12_0_arm64.whl"
        let wheelSHA256 = "113f7c0b6ea4bbc67005ddb0d8b63ed27a35b01c13c79ea9c459442f627aa4f3"
        let wheelURLString = "https://files.pythonhosted.org/packages/dc/4d/6dd3d55215c69761ffcdd5042ac761cc8b70f2777f363e0e7850336523d0/imageio_ffmpeg-0.8.2-py3-none-macosx_12_0_arm64.whl"
        #else
        let wheelName = "imageio_ffmpeg-0.8.2-py3-none-macosx_10_13_x86_64.whl"
        let wheelSHA256 = "f9cbd6416cf0238f0e94167d91b3326b22d4588eeae1fd788c2e7cac9fc0c7c5"
        let wheelURLString = "https://files.pythonhosted.org/packages/9a/ba/3fec33193ac1ac28eb1a096d753955fa1db6cb09affc9eb935f3f6abbb2f/imageio_ffmpeg-0.8.2-py3-none-macosx_10_13_x86_64.whl"
        #endif

        guard let wheelURL = URL(string: wheelURLString) else {
            throw FFmpegAudioExtractorError.ffmpegUnavailable("The pinned ffmpeg download URL is invalid.")
        }

        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("tare-ffmpeg-runtime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }

        let location: URL
        do {
            let (downloadedURL, response) = try await URLSession.shared.download(from: wheelURL)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                throw FFmpegAudioExtractorError.ffmpegUnavailable("The ffmpeg runtime download was rejected by the server.")
            }
            location = downloadedURL
        } catch let error as FFmpegAudioExtractorError {
            throw error
        } catch {
            throw FFmpegAudioExtractorError.ffmpegUnavailable("Check the network connection and try again. \(error.localizedDescription)")
        }

        let wheelData = try Data(contentsOf: location)
        let digest = SHA256.hash(data: wheelData).map { String(format: "%02x", $0) }.joined()
        guard digest == wheelSHA256 else {
            throw FFmpegAudioExtractorError.ffmpegUnavailable("The ffmpeg runtime checksum did not match the pinned release; installation was stopped.")
        }

        let wheelCopy = temporaryRoot.appendingPathComponent(wheelName)
        try wheelData.write(to: wheelCopy)
        _ = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-q", wheelCopy.path, "-d", temporaryRoot.path],
            environment: ProcessRunner.localToolEnvironment(),
            forwardOutput: false,
            inheritEnvironment: false
        )

        let binariesDirectory = temporaryRoot.appendingPathComponent("imageio_ffmpeg/binaries", isDirectory: true)
        let children = try FileManager.default.contentsOfDirectory(atPath: binariesDirectory.path)
        guard let binaryName = children.first(where: { $0.hasPrefix("ffmpeg-macos-") }) else {
            throw FFmpegAudioExtractorError.ffmpegUnavailable("The ffmpeg runtime archive did not contain a macOS executable.")
        }

        let managedFFmpeg = managedMediaToolURL(named: "ffmpeg")
        try FileManager.default.createDirectory(at: managedFFmpeg.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: managedFFmpeg.path) {
            try FileManager.default.removeItem(at: managedFFmpeg)
        }
        do {
            try FileManager.default.moveItem(
                at: binariesDirectory.appendingPathComponent(binaryName),
                to: managedFFmpeg
            )
        } catch {
            guard FileManager.default.isExecutableFile(atPath: managedFFmpeg.path) else {
                throw error
            }
        }
        let licenseSource = temporaryRoot.appendingPathComponent("imageio_ffmpeg-0.8.2.dist-info/licenses/LICENSE")
        if FileManager.default.fileExists(atPath: licenseSource.path) {
            let licenseDestination = managedFFmpeg.deletingLastPathComponent().appendingPathComponent("FFMPEG-LICENSE.txt")
            try? FileManager.default.removeItem(at: licenseDestination)
            try? FileManager.default.copyItem(at: licenseSource, to: licenseDestination)
        }
    }

    private static func managedMediaToolURL(named executableName: String) -> URL {
        applicationSupportURL()
            .appendingPathComponent("Tare/runtime/ffmpeg/bin", isDirectory: true)
            .appendingPathComponent(executableName)
    }

    private static func applicationSupportURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["TARE_RUNTIME_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    }

    private func validateOutputFile(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path),
              let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.int64Value > 0 else {
            throw FFmpegAudioExtractorError.extractionFailed("ffmpeg produced an empty audio file")
        }
    }

    static func parseDuration(from text: String) -> TimeInterval? {
        guard let range = text.range(of: #"Duration: ([0-9]+):([0-9]+):([0-9]+(?:\.[0-9]+)?)"#, options: .regularExpression) else {
            return nil
        }
        let pieces = text[range]
            .replacingOccurrences(of: "Duration: ", with: "")
            .components(separatedBy: ":")
        guard pieces.count == 3,
              let hours = Double(pieces[0]),
              let minutes = Double(pieces[1]),
              let seconds = Double(pieces[2]) else {
            return nil
        }
        return hours * 3_600 + minutes * 60 + seconds
    }

    static func parseSilenceBoundaries(from text: String) -> [TimeInterval] {
        let startPattern = try? NSRegularExpression(pattern: #"silence_start:\s*([0-9]+(?:\.[0-9]+)?)"#)
        let endPattern = try? NSRegularExpression(pattern: #"silence_end:\s*([0-9]+(?:\.[0-9]+)?)"#)
        var currentStart: TimeInterval?
        var boundaries: [TimeInterval] = []

        for line in text.components(separatedBy: .newlines) {
            if let startPattern,
               let match = startPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line),
               let start = Double(line[range]) {
                currentStart = start
            }

            if let endPattern,
               let match = endPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line),
               let end = Double(line[range]),
               let start = currentStart,
               end > start {
                boundaries.append((start + end) / 2)
                currentStart = nil
            }
        }

        return boundaries
    }
}

public struct AudioLevelReport: Hashable, Sendable {
    public var meanVolumeDB: Double?
    public var maxVolumeDB: Double?

    public init(meanVolumeDB: Double? = nil, maxVolumeDB: Double? = nil) {
        self.meanVolumeDB = meanVolumeDB
        self.maxVolumeDB = maxVolumeDB
    }

    init(stderr: String) {
        meanVolumeDB = Self.parseVolume(named: "mean_volume", in: stderr)
        maxVolumeDB = Self.parseVolume(named: "max_volume", in: stderr)
    }

    public var isEffectivelySilent: Bool {
        guard let maxVolumeDB else { return false }
        return maxVolumeDB <= -70
    }

    private static func parseVolume(named name: String, in text: String) -> Double? {
        for line in text.components(separatedBy: .newlines) where line.contains(name) {
            let pieces = line.components(separatedBy: "\(name):")
            guard pieces.count > 1 else { continue }
            let valueText = pieces[1]
                .replacingOccurrences(of: "dB", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Double(valueText) {
                return value
            }
        }

        return nil
    }
}
