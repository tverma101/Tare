import Foundation

public struct TranscriptWord: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var index: Int
    public var startTime: TimeInterval
    public var duration: TimeInterval
    public var text: String
    public var probability: Double?

    public init(
        id: UUID = UUID(),
        index: Int,
        startTime: TimeInterval,
        duration: TimeInterval,
        text: String,
        probability: Double? = nil
    ) {
        self.id = id
        self.index = index
        self.startTime = startTime
        self.duration = duration
        self.text = text
        self.probability = probability
    }

    public var endTime: TimeInterval {
        max(startTime + duration, startTime + 0.05)
    }
}

public struct TranscriptSegment: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var index: Int
    public var startTime: TimeInterval
    public var duration: TimeInterval
    public var text: String
    public var speaker: String?
    public var words: [TranscriptWord]

    public init(
        id: UUID = UUID(),
        index: Int,
        startTime: TimeInterval,
        duration: TimeInterval,
        text: String,
        speaker: String? = nil,
        words: [TranscriptWord] = []
    ) {
        self.id = id
        self.index = index
        self.startTime = startTime
        self.duration = duration
        self.text = text
        self.speaker = speaker
        self.words = words
    }

    public var endTime: TimeInterval {
        max(startTime + duration, startTime + 0.2)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case index
        case startTime
        case duration
        case text
        case speaker
        case words
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        index = try container.decode(Int.self, forKey: .index)
        startTime = try container.decode(TimeInterval.self, forKey: .startTime)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        text = try container.decode(String.self, forKey: .text)
        speaker = try container.decodeIfPresent(String.self, forKey: .speaker)
        words = try container.decodeIfPresent([TranscriptWord].self, forKey: .words) ?? []
    }
}

public struct Transcript: Codable, Hashable, Sendable {
    public var sourceName: String
    public var createdAt: Date
    public var localeIdentifier: String
    public var fullText: String
    public var segments: [TranscriptSegment]
    /// Every source this transcript covers, in the order they were combined.
    /// Empty for a single-source transcript, which is named by `sourceName`.
    public var sourceNames: [String]

    public init(
        sourceName: String,
        createdAt: Date = Date(),
        localeIdentifier: String,
        fullText: String,
        segments: [TranscriptSegment],
        sourceNames: [String] = []
    ) {
        self.sourceName = sourceName
        self.createdAt = createdAt
        self.localeIdentifier = localeIdentifier
        self.fullText = fullText
        self.segments = segments
        self.sourceNames = sourceNames
    }

    private enum CodingKeys: String, CodingKey {
        case sourceName
        case createdAt
        case localeIdentifier
        case fullText
        case segments
        case sourceNames
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceName = try container.decode(String.self, forKey: .sourceName)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        localeIdentifier = try container.decode(String.self, forKey: .localeIdentifier)
        fullText = try container.decode(String.self, forKey: .fullText)
        segments = try container.decode([TranscriptSegment].self, forKey: .segments)
        // Optional so transcripts written before combined transcripts existed
        // still decode.
        sourceNames = try container.decodeIfPresent([String].self, forKey: .sourceNames) ?? []
    }
}
