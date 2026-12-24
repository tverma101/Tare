import Foundation

public enum FilenameCleanerError: Error, LocalizedError {
    case cleanerMissing
    case pythonMissing
    case invalidJSON(String)

    public var errorDescription: String? {
        switch self {
        case .cleanerMissing:
            return "Tare's filename cleaner was not found."
        case .pythonMissing:
            return "Tare could not prepare the private Python runtime used for filename cleaning."
        case .invalidJSON(let message):
            return "The filename cleaner returned unreadable JSON: \(message)"
        }
    }
}

public struct FilenameCleanResult: Decodable, Hashable, Sendable {
    public var path: String
    public var oldName: String
    public var newName: String
    public var targetPath: String
    public var changed: Bool
    public var renamed: Bool
    public var reason: String
    public var category: String
    public var confidence: Double
    public var elapsedSeconds: Double

    public var originalURL: URL {
        URL(fileURLWithPath: path)
    }

    public var targetURL: URL {
        URL(fileURLWithPath: targetPath)
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case oldName = "old_name"
        case newName = "new_name"
        case targetPath = "target_path"
        case changed
        case renamed
        case reason
        case category
        case confidence
        case elapsedSeconds = "elapsed_seconds"
    }
}

public final class FilenameCleanerService {
    private let cleanerURL: URL?
    private let runner: ProcessRunner

    public init(
        cleanerURL: URL? = FilenameCleanerService.defaultCleanerURL(),
        runner: ProcessRunner = ProcessRunner()
    ) {
        self.cleanerURL = cleanerURL
        self.runner = runner
    }

    public static func defaultCleanerURL(
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        var candidates: [String] = []
        if let override = environment["TARE_CLEANER"], !override.isEmpty {
            candidates.append(override)
        }

        if let bundledCleaner = Bundle.main.resourceURL?.appendingPathComponent("clean_names.py"),
           fileManager.fileExists(atPath: bundledCleaner.path) {
            candidates.append(bundledCleaner.path)
        }

        candidates.append("~/Library/Application Support/Tare/clean_names.py")
        candidates.append(contentsOf: WhisperTranscriptionService.candidateRootURLs().map {
            $0.appendingPathComponent("script/clean_names.py").path
        })

        return candidates
            .map(expandedURL)
            .first { fileManager.fileExists(atPath: $0.path) }
    }

    public static func decodeResults(from json: String) throws -> [FilenameCleanResult] {
        guard let data = json.data(using: .utf8) else {
            throw FilenameCleanerError.invalidJSON("stdout was not UTF-8")
        }

        do {
            return try JSONDecoder().decode([FilenameCleanResult].self, from: data)
        } catch {
            throw FilenameCleanerError.invalidJSON(error.localizedDescription)
        }
    }

    public func clean(urls: [URL]) async throws -> [FilenameCleanResult] {
        guard let cleanerURL else {
            throw FilenameCleanerError.cleanerMissing
        }

        var pythonURL = Self.python3URL()
        if pythonURL == nil,
           let backendService = try? BackendEnvironmentService(runner: runner) {
            pythonURL = try? await backendService.pythonRuntimeURL()
        }
        guard let pythonURL else {
            throw FilenameCleanerError.pythonMissing
        }

        let arguments = [cleanerURL.path, "--json", "--progress", "--no-table-of-contents"] + urls.map(\.path)
        var environment = ProcessRunner.localToolEnvironment()
        environment["PYTHONUNBUFFERED"] = "1"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        let result = try await runner.run(
            executableURL: pythonURL,
            arguments: arguments,
            environment: environment,
            inheritEnvironment: false
        )
        return try Self.decodeResults(from: result.stdout)
    }

    private static func python3URL(fileManager: FileManager = .default) -> URL? {
        var candidates = [String]()
        if let runtimeRoot = ProcessInfo.processInfo.environment["TARE_RUNTIME_ROOT"], !runtimeRoot.isEmpty {
            candidates.append("\(runtimeRoot)/Tare/runtime/python/bin/python")
        }
        candidates.append("\(NSHomeDirectory())/Library/Application Support/Tare/runtime/python/bin/python")
        candidates.append(contentsOf: [
            "/usr/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3"
        ])

        return candidates
            .map { URL(fileURLWithPath: $0) }
            .first {
                fileManager.isExecutableFile(atPath: $0.path)
            }
    }
}

private func expandedURL(_ path: String) -> URL {
    let expanded = (path as NSString).expandingTildeInPath
    return URL(fileURLWithPath: expanded)
}
