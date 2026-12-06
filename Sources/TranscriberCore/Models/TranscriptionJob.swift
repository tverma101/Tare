import Foundation

public enum JobStatus: String, CaseIterable, Codable, Hashable {
    case queued
    case extractingAudio
    case transcribing
    case exporting
    case completed
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled:
            return true
        case .queued, .extractingAudio, .transcribing, .exporting:
            return false
        }
    }

    package var isRetryable: Bool {
        self == .failed || self == .cancelled
    }

    public var displayName: String {
        switch self {
        case .queued:
            return "Queued"
        case .extractingAudio:
            return "Extracting audio"
        case .transcribing:
            return "Transcribing"
        case .exporting:
            return "Exporting"
        case .completed:
            return "Completed"
        case .failed:
            return "Failed"
        case .cancelled:
            return "Cancelled"
        }
    }
}

/// How far through a chunked transcription a job is.
public struct ChunkProgress: Hashable, Sendable {
    public let completed: Int
    public let total: Int

    public init(completed: Int, total: Int) {
        self.completed = completed
        self.total = total
    }
}

public struct TranscriptionJob: Identifiable, Hashable {
    public let id: UUID
    public var sourceURL: URL
    public var status: JobStatus
    public var progress: Double
    public var chunkProgress: ChunkProgress?
    public var transcript: Transcript?
    public var linkedTranscriptURL: URL?
    public var outputURLs: [URL]
    public var errorMessage: String?
    public var createdAt: Date
    public var startedAt: Date?
    public var completedAt: Date?
    /// The combined transcript this file is one part of, when the user has
    /// grouped it with other files. Files sharing a group identifier are
    /// transcribed together and written as a single transcript.
    public var groupID: UUID?

    public init(
        id: UUID = UUID(),
        sourceURL: URL,
        status: JobStatus = .queued,
        progress: Double = 0,
        chunkProgress: ChunkProgress? = nil,
        transcript: Transcript? = nil,
        linkedTranscriptURL: URL? = nil,
        outputURLs: [URL] = [],
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        startedAt: Date? = nil,
        completedAt: Date? = nil,
        groupID: UUID? = nil
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.status = status
        self.progress = progress
        self.chunkProgress = chunkProgress
        self.transcript = transcript
        self.linkedTranscriptURL = linkedTranscriptURL
        self.outputURLs = outputURLs
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.groupID = groupID
    }

    public var displayName: String {
        sourceURL.deletingPathExtension().lastPathComponent
    }

    public var fileExtension: String {
        sourceURL.pathExtension.uppercased()
    }

    package mutating func finishCombinedPartAfterFailure(failedID: ID, message: String, at date: Date) {
        let wasFailure = id == failedID
        status = wasFailure ? .failed : .cancelled
        chunkProgress = nil
        errorMessage = wasFailure ? message : "Cancelled because another file in this combined transcript failed"
        completedAt = date
    }

    package static func retryIDs(in jobs: [Self], selecting id: ID) -> [ID] {
        guard let selected = jobs.first(where: { $0.id == id }), selected.status.isRetryable else { return [] }
        guard let groupID = selected.groupID else { return [id] }
        return jobs.filter { $0.groupID == groupID && $0.status.isRetryable }.map(\.id)
    }
}
