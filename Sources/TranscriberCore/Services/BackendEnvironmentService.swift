import Foundation

public struct BackendEnvironmentStatus: Codable, Hashable, Sendable {
    public let isInstalled: Bool
    public let pythonPath: String?
    public let profiles: [String]
    public let sizeBytes: Int64
    public let venvPath: String

    public var sizeDescription: String {
        guard sizeBytes > 0 else { return "Not installed" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

public enum BackendEnvironmentError: Error, LocalizedError {
    case installerMissing
    case pythonMissing
    case invalidStatus
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .installerMissing:
            return "Tare's backend installer is missing from the app bundle."
        case .pythonMissing:
            return "Python 3.10 or newer was not found. Install it with `brew install python@3.12`, then retry. Tare keeps this runtime outside the app so the DMG stays small."
        case .invalidStatus:
            return "Tare's backend installer returned an invalid status."
        case .installFailed(let message):
            return message
        }
    }
}

public final class BackendEnvironmentService {
    private let runner: ProcessRunner
    private let scriptURL: URL
    private let bootstrapPythonURL: URL

    public init(
        runner: ProcessRunner = ProcessRunner(),
        scriptURL: URL? = nil,
        bootstrapPythonURL: URL? = nil
    ) throws {
        guard let resolvedScriptURL = scriptURL ?? Self.resolveScriptURL() else {
            throw BackendEnvironmentError.installerMissing
        }
        guard let resolvedPythonURL = bootstrapPythonURL ?? Self.resolveBootstrapPythonURL() else {
            throw BackendEnvironmentError.pythonMissing
        }
        self.runner = runner
        self.scriptURL = resolvedScriptURL
        self.bootstrapPythonURL = resolvedPythonURL
    }

    public func install(profile: String) async throws -> BackendEnvironmentStatus {
        let result: ProcessResult
        do {
            result = try await runner.run(
                executableURL: bootstrapPythonURL,
                arguments: [
                    scriptURL.path,
                    "--action", "install",
                    "--profile", profile,
                    "--venv", Self.backendVenvURL().path
                ],
                environment: WhisperTranscriptionService.transcriptionEnvironment(),
                forwardOutput: true,
                inheritEnvironment: false
            )
        } catch {
            if case let ProcessRunnerError.nonZeroExit(_, _, stderr) = error,
               stderr.contains("Python 3.10 or newer") {
                throw BackendEnvironmentError.pythonMissing
            }
            throw BackendEnvironmentError.installFailed(error.localizedDescription)
        }

        guard let data = result.stdout.data(using: .utf8),
              let status = try? JSONDecoder().decode(BackendEnvironmentStatus.self, from: data) else {
            throw BackendEnvironmentError.invalidStatus
        }
        return status
    }

    public static func backendVenvURL() -> URL {
        if let path = ProcessInfo.processInfo.environment["TARE_BACKEND_VENV"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        let applicationSupportDirectory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return applicationSupportDirectory.appendingPathComponent("Tare/.venv", isDirectory: true)
    }

    public static func installedPythonURL() -> URL? {
        let pythonURL = backendVenvURL().appendingPathComponent("bin/python")
        return FileManager.default.isExecutableFile(atPath: pythonURL.path) ? pythonURL : nil
    }

    public static func resolveScriptURL() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["TARE_BACKEND_INSTALLER"], FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        if let bundleResourceURL = Bundle.main.resourceURL?.appendingPathComponent("backend_environment.py"),
           FileManager.default.fileExists(atPath: bundleResourceURL.path) {
            return bundleResourceURL
        }

        return WhisperTranscriptionService.candidateRootURLs()
            .map { $0.appendingPathComponent("script/backend_environment.py") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func resolveBootstrapPythonURL() -> URL? {
        var candidates: [String] = []
        if let override = ProcessInfo.processInfo.environment["TARE_BOOTSTRAP_PYTHON"], !override.isEmpty {
            candidates.append(override)
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/python3.13",
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3.11",
            "/usr/local/bin/python3.13",
            "/usr/local/bin/python3.12",
            "/usr/local/bin/python3.11",
            "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.11/bin/python3",
            "/usr/bin/python3"
        ])
        return candidates
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
