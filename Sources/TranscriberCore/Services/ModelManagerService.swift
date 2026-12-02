import Foundation

public struct ModelStatus: Codable, Hashable, Sendable {
    public let modelIdentifier: String
    public let isAvailable: Bool
    public let isUsable: Bool
    public let issueMessage: String?
    public let sizeBytes: Int64
    public let cachePath: String?

    public init(
        modelIdentifier: String,
        isAvailable: Bool,
        isUsable: Bool = true,
        issueMessage: String? = nil,
        sizeBytes: Int64,
        cachePath: String?
    ) {
        self.modelIdentifier = modelIdentifier
        self.isAvailable = isAvailable
        self.isUsable = isUsable
        self.issueMessage = issueMessage
        self.sizeBytes = sizeBytes
        self.cachePath = cachePath
    }

    private enum CodingKeys: String, CodingKey {
        case modelIdentifier
        case isAvailable
        case isUsable
        case issueMessage
        case sizeBytes
        case cachePath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        modelIdentifier = try container.decode(String.self, forKey: .modelIdentifier)
        isAvailable = try container.decode(Bool.self, forKey: .isAvailable)
        isUsable = try container.decodeIfPresent(Bool.self, forKey: .isUsable) ?? isAvailable
        issueMessage = try container.decodeIfPresent(String.self, forKey: .issueMessage)
        sizeBytes = try container.decode(Int64.self, forKey: .sizeBytes)
        cachePath = try container.decodeIfPresent(String.self, forKey: .cachePath)
    }

    public var sizeDescription: String {
        guard sizeBytes > 0 else { return "Size unavailable" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

public enum ModelManagerError: Error, LocalizedError {
    case pythonMissing
    case scriptMissing
    case unsupportedModel(String)
    case invalidResult
    case cacheInspectionFailed
    case operationFailed(modelName: String, action: String)

    public var errorDescription: String? {
        switch self {
        case .pythonMissing:
            return "The local transcription backend is not installed yet. Downloading a local model installs the backend profile it needs; Python 3.10 or newer must be installed first."
        case .scriptMissing:
            return "The model manager script is missing from the app bundle."
        case .unsupportedModel(let identifier):
            return "Model is not in Tare's managed catalog: \(identifier)"
        case .invalidResult:
            return "The model manager returned an invalid status."
        case .cacheInspectionFailed:
            return "Tare could not inspect the local model cache. Check the local Python backend, then choose Refresh again."
        case .operationFailed(let modelName, let action):
            if action == "remove" {
                return "Tare could not remove \(modelName) from the local cache. Nothing was changed; choose Remove again to retry."
            }
            return "Tare could not download \(modelName). Check your internet connection and choose Download again. Existing cache files are safe."
        }
    }
}

public final class ModelManagerService {
    private let runner: ProcessRunner
    private var pythonURL: URL?
    private let scriptURL: URL
    private let backendService: BackendEnvironmentService?
    private let decoder = JSONDecoder()

    public init(
        runner: ProcessRunner = ProcessRunner(),
        pythonURL: URL? = nil,
        scriptURL: URL? = nil,
        backendService: BackendEnvironmentService? = nil
    ) throws {
        self.runner = runner

        guard let resolvedScriptURL = scriptURL ?? Self.resolveScriptURL() else {
            throw ModelManagerError.scriptMissing
        }

        self.pythonURL = pythonURL ?? WhisperTranscriptionService.resolvePythonURL()
        self.scriptURL = resolvedScriptURL
        self.backendService = backendService ?? (try? BackendEnvironmentService(runner: runner))
    }

    public func status(for modelIdentifier: String) async throws -> ModelStatus {
        guard pythonURL != nil else {
            let normalized = WhisperModelPreset.normalizedIdentifier(modelIdentifier)
            return ModelStatus(
                modelIdentifier: normalized,
                isAvailable: false,
                isUsable: false,
                issueMessage: ModelManagerError.pythonMissing.localizedDescription,
                sizeBytes: 0,
                cachePath: nil
            )
        }
        return try await run(action: "status", modelIdentifier: modelIdentifier)
    }

    public func localModels() async throws -> [ModelStatus] {
        guard let pythonURL else { return [] }

        var environment = WhisperTranscriptionService.transcriptionEnvironment()
        environment["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"

        let result: ProcessResult
        do {
            result = try await runner.run(
                executableURL: pythonURL,
                arguments: [scriptURL.path, "--action", "inventory"],
                environment: environment,
                forwardOutput: false,
                inheritEnvironment: false
            )
        } catch {
            throw ModelManagerError.cacheInspectionFailed
        }

        guard let data = result.stdout.data(using: .utf8) else {
            throw ModelManagerError.invalidResult
        }

        do {
            return try decoder.decode([ModelStatus].self, from: data)
        } catch {
            throw ModelManagerError.invalidResult
        }
    }

    public func download(modelIdentifier: String) async throws -> ModelStatus {
        try await run(action: "download", modelIdentifier: modelIdentifier, installBackend: true)
    }

    public func install(modelIdentifier: String) async throws -> ModelStatus {
        try await run(action: "install", modelIdentifier: modelIdentifier, installBackend: true)
    }

    public func remove(modelIdentifier: String) async throws -> ModelStatus {
        try await run(action: "remove", modelIdentifier: modelIdentifier)
    }

    private func run(
        action: String,
        modelIdentifier: String,
        installBackend: Bool = false
    ) async throws -> ModelStatus {
        let normalized = WhisperModelPreset.normalizedIdentifier(modelIdentifier)
        guard let preset = WhisperModelPreset.preset(for: normalized), preset.isLocal else {
            throw ModelManagerError.unsupportedModel(modelIdentifier)
        }

        if installBackend {
            try await ensureBackend(for: preset)
        }

        guard let pythonURL else {
            throw ModelManagerError.pythonMissing
        }

        var environment = WhisperTranscriptionService.transcriptionEnvironment()
        environment["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"

        let result: ProcessResult
        do {
            result = try await runner.run(
                executableURL: pythonURL,
                arguments: [
                    scriptURL.path,
                    "--action", action,
                    "--model", normalized
                ],
                environment: environment,
                forwardOutput: false,
                inheritEnvironment: false
            )
        } catch {
            let modelName = preset.displayName
            throw ModelManagerError.operationFailed(modelName: modelName, action: action)
        }

        guard let data = result.stdout.data(using: .utf8) else {
            throw ModelManagerError.invalidResult
        }

        do {
            return try decoder.decode(ModelStatus.self, from: data)
        } catch {
            throw ModelManagerError.invalidResult
        }
    }

    private func ensureBackend(for preset: WhisperModelPreset) async throws {
        guard let backendService else {
            throw ModelManagerError.pythonMissing
        }
        let status = try await backendService.install(profile: preset.backendProfile)
        if let pythonPath = status.pythonPath {
            pythonURL = URL(fileURLWithPath: pythonPath)
        } else {
            pythonURL = BackendEnvironmentService.installedPythonURL()
        }
    }

    private static func resolveScriptURL() -> URL? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["TARE_MODEL_SCRIPT"], FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        let bundleResourceURL = Bundle.main.resourceURL?.appendingPathComponent("manage_models.py")
        if let bundleResourceURL, FileManager.default.fileExists(atPath: bundleResourceURL.path) {
            return bundleResourceURL
        }

        return WhisperTranscriptionService.candidateRootURLs()
            .map { $0.appendingPathComponent("script/manage_models.py") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

private extension WhisperModelPreset {
    var backendProfile: String {
        switch backend {
        case .mlxWhisper:
            return "whisper"
        case .mlxAudio:
            return "mlx-audio"
        case .canary:
            return "canary"
        case .mlxVoxtral:
            return "voxtral"
        case .parakeet:
            return "parakeet"
        case .moss:
            return "moss"
        case .geminiTranscribe:
            return "core"
        }
    }
}
