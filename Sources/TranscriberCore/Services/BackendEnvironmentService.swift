import CryptoKit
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
    case pythonRuntimeUnavailable(String)
    case invalidStatus
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .installerMissing:
            return "Tare's backend installer is missing from the app bundle."
        case .pythonRuntimeUnavailable(let message):
            return "Tare could not prepare its private Python runtime. \(message)"
        case .invalidStatus:
            return "Tare's backend installer returned an invalid status."
        case .installFailed(let message):
            return message
        }
    }
}

public final class BackendEnvironmentService {
    private static let pythonBuildTag = "20251202"
    private static let pythonArchiveSHA256 = {
        #if arch(arm64)
        return "4db91e1a725a72f5c46df39931875b565a7b2228857f5aae097f45a55b21c766"
        #else
        return "fcbf61b8962ec08e76d7dba8722360f8748090c4bc149f307434eb8c6ea7529b"
        #endif
    }()
    private static let pythonArchiveName = {
        #if arch(arm64)
        return "cpython-3.12.12+20251202-aarch64-apple-darwin-install_only.tar.gz"
        #else
        return "cpython-3.12.12+20251202-x86_64-apple-darwin-install_only.tar.gz"
        #endif
    }()

    private let runner: ProcessRunner
    private let scriptURL: URL
    private let requestedBootstrapPythonURL: URL?

    public init(
        runner: ProcessRunner = ProcessRunner(),
        scriptURL: URL? = nil,
        bootstrapPythonURL: URL? = nil
    ) throws {
        guard let resolvedScriptURL = scriptURL ?? Self.resolveScriptURL() else {
            throw BackendEnvironmentError.installerMissing
        }
        self.runner = runner
        self.scriptURL = resolvedScriptURL
        self.requestedBootstrapPythonURL = bootstrapPythonURL
    }

    public func install(profile: String) async throws -> BackendEnvironmentStatus {
        let bootstrapPythonURL = try await usableBootstrapPythonURL()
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
            throw BackendEnvironmentError.installFailed(error.localizedDescription)
        }

        guard let data = result.stdout.data(using: .utf8),
              let status = try? JSONDecoder().decode(BackendEnvironmentStatus.self, from: data) else {
            throw BackendEnvironmentError.invalidStatus
        }
        return status
    }

    public func pythonRuntimeURL() async throws -> URL {
        try await usableBootstrapPythonURL()
    }

    public static func backendVenvURL() -> URL {
        if let path = ProcessInfo.processInfo.environment["TARE_BACKEND_VENV"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        return applicationSupportURL().appendingPathComponent("Tare/.venv", isDirectory: true)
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

    private func usableBootstrapPythonURL() async throws -> URL {
        for candidate in bootstrapPythonCandidates() {
            if await pythonMeetsMinimumVersion(candidate) {
                return candidate
            }
        }

        let managedPython = Self.managedPythonURL()
        if await pythonMeetsMinimumVersion(managedPython) {
            return managedPython
        }

        do {
            try await installManagedPythonRuntime()
        } catch {
            throw BackendEnvironmentError.pythonRuntimeUnavailable(error.localizedDescription)
        }

        guard await pythonMeetsMinimumVersion(managedPython) else {
            throw BackendEnvironmentError.pythonRuntimeUnavailable("The downloaded runtime did not start correctly.")
        }
        return managedPython
    }

    private func bootstrapPythonCandidates() -> [URL] {
        var candidates: [String] = []
        if let requestedBootstrapPythonURL {
            candidates.append(requestedBootstrapPythonURL.path)
        }
        if let override = ProcessInfo.processInfo.environment["TARE_BOOTSTRAP_PYTHON"], !override.isEmpty {
            candidates.append(override)
        }
        if ProcessInfo.processInfo.environment["TARE_USE_SYSTEM_PYTHON"] != "0" {
            candidates.append(contentsOf: [
            "/opt/homebrew/bin/python3.13",
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3.11",
            "/opt/homebrew/bin/python3.10",
            "/usr/local/bin/python3.13",
            "/usr/local/bin/python3.12",
            "/usr/local/bin/python3.11",
            "/usr/local/bin/python3.10",
            "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.11/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.10/bin/python3"
            ])
        }

        var seen = Set<String>()
        return candidates.compactMap { path in
            guard seen.insert(path).inserted else { return nil }
            let url = URL(fileURLWithPath: path)
            return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
        }
    }

    private func pythonMeetsMinimumVersion(_ pythonURL: URL) async -> Bool {
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else { return false }
        guard let result = try? await runner.run(
            executableURL: pythonURL,
            arguments: [
                "-c",
                "import sys; raise SystemExit(0 if sys.version_info >= (3, 10) else 1)"
            ],
            environment: WhisperTranscriptionService.transcriptionEnvironment(),
            forwardOutput: false,
            inheritEnvironment: false
        ) else {
            return false
        }
        return result.exitCode == 0
    }

    private func installManagedPythonRuntime() async throws {
        let archiveURL = URL(string: "https://github.com/astral-sh/python-build-standalone/releases/download/\(Self.pythonBuildTag)/\(Self.pythonArchiveName)")!
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("tare-python-runtime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }

        let downloadedArchive: URL
        do {
            let (location, response) = try await URLSession.shared.download(from: archiveURL)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                throw BackendEnvironmentError.pythonRuntimeUnavailable("The Python runtime download was rejected by the server.")
            }
            downloadedArchive = location
        } catch let error as BackendEnvironmentError {
            throw error
        } catch {
            throw BackendEnvironmentError.pythonRuntimeUnavailable("Check the network connection and try again. \(error.localizedDescription)")
        }

        let archiveData = try Data(contentsOf: downloadedArchive)
        let digest = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        guard digest == Self.pythonArchiveSHA256 else {
            throw BackendEnvironmentError.pythonRuntimeUnavailable("The Python runtime checksum did not match the pinned release; installation was stopped.")
        }

        let archiveCopy = temporaryRoot.appendingPathComponent(Self.pythonArchiveName)
        try archiveData.write(to: archiveCopy)
        _ = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-xzf", archiveCopy.path, "-C", temporaryRoot.path],
            environment: WhisperTranscriptionService.transcriptionEnvironment(),
            forwardOutput: false,
            inheritEnvironment: false
        )

        let extractedRuntime = temporaryRoot.appendingPathComponent("python", isDirectory: true)
        guard FileManager.default.isExecutableFile(atPath: extractedRuntime.appendingPathComponent("bin/python").path) else {
            throw BackendEnvironmentError.pythonRuntimeUnavailable("The Python runtime archive did not contain the expected executable.")
        }

        let runtimeRoot = Self.managedRuntimeURL()
        try FileManager.default.createDirectory(at: runtimeRoot.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: runtimeRoot.path) {
            try FileManager.default.removeItem(at: runtimeRoot)
        }
        do {
            try FileManager.default.moveItem(at: extractedRuntime, to: runtimeRoot)
        } catch {
            guard FileManager.default.isExecutableFile(atPath: Self.managedPythonURL().path) else {
                throw error
            }
        }
    }

    private static func managedRuntimeURL() -> URL {
        applicationSupportURL().appendingPathComponent("Tare/runtime/python", isDirectory: true)
    }

    private static func managedPythonURL() -> URL {
        managedRuntimeURL().appendingPathComponent("bin/python")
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
}
