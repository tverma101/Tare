import Foundation

/// One source recording folded into a combined transcript.
public struct TranscriptPart: Hashable, Sendable {
    public var sourceName: String
    public var transcript: Transcript

    public init(sourceName: String, transcript: Transcript) {
        self.sourceName = sourceName
        self.transcript = transcript
    }
}

public enum TranscriptMergerError: Error, LocalizedError, Sendable, Equatable {
    case noParts

    public var errorDescription: String? {
        switch self {
        case .noParts:
            return "There are no recorded parts to combine."
        }
    }
}

/// Folds several transcripts into one, keeping every source's words in their
/// original order on a single continuous timeline.
///
/// This is what makes "four recordings, one transcript" possible: the second
/// file's speech starts at the second the first file ended, so the combined
/// transcript reads and cues as one uninterrupted recording instead of four
/// overlapping ones.
public enum TranscriptMerger {
    /// Combines `parts` in the given order.
    ///
    /// Each part contributes a heading naming its source file, so the plain
    /// text stays readable and a reader can tell the parts apart. Segment and
    /// word timestamps are shifted by the running total duration, and both are
    /// renumbered across the whole result.
    public static func merge(_ parts: [TranscriptPart]) throws -> Transcript {
        guard !parts.isEmpty else {
            throw TranscriptMergerError.noParts
        }

        var offset: TimeInterval = 0
        var segments: [TranscriptSegment] = []
        var textSections: [String] = []
        let sourceNames = parts.map(\.sourceName)

        for (position, part) in parts.enumerated() {
            let heading = heading(for: part.sourceName, position: position + 1)
            let text = part.transcript.fullText.trimmingCharacters(in: .whitespacesAndNewlines)
            textSections.append(text.isEmpty ? heading : "\(heading)\n\n\(text)")

            // Built in this part's own time first, so shifting a whole part onto
            // the combined timeline never moves one segment and not its
            // neighbour inside the same recording.
            var partSegments: [TranscriptSegment] = []
            var partEnd: TimeInterval = 0

            for segment in part.transcript.segments {
                let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }

                let words = segment.words
                    .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .sorted { lhs, rhs in
                        if lhs.startTime == rhs.startTime {
                            return lhs.index < rhs.index
                        }
                        return lhs.startTime < rhs.startTime
                    }
                    .enumerated()
                    .map { offsetInPart, word in
                        TranscriptWord(
                            index: offsetInPart + 1,
                            startTime: word.startTime,
                            duration: word.duration,
                            text: word.text.trimmingCharacters(in: .whitespacesAndNewlines),
                            probability: word.probability
                        )
                    }

                partSegments.append(
                    TranscriptSegment(
                        index: partSegments.count + 1,
                        startTime: segment.startTime,
                        duration: segment.duration,
                        text: text,
                        speaker: segment.speaker,
                        words: words
                    )
                )

                partEnd = max(partEnd, segment.startTime + max(segment.duration, 0))
            }

            for partSegment in partSegments {
                let startTime = partSegment.startTime + offset
                segments.append(
                    TranscriptSegment(
                        index: segments.count + 1,
                        startTime: startTime,
                        duration: partSegment.duration,
                        text: partSegment.text,
                        speaker: partSegment.speaker,
                        words: partSegment.words.map { word in
                            TranscriptWord(
                                id: word.id,
                                index: word.index,
                                startTime: word.startTime + offset,
                                duration: word.duration,
                                text: word.text,
                                probability: word.probability
                            )
                        }
                    )
                )
            }

            // The next part starts where this part's speech ended, so the
            // combined timeline has no overlaps and no repeated time.
            offset += partEnd
        }

        let fullText = textSections.joined(separator: "\n\n")
        let createdAt = parts.map { $0.transcript.createdAt }.min() ?? Date()
        let localeIdentifier = parts.first { !$0.transcript.localeIdentifier.isEmpty }
            .map(\.transcript.localeIdentifier)
            ?? parts[0].transcript.localeIdentifier

        return Transcript(
            sourceName: combinedSourceName(sourceNames),
            createdAt: createdAt,
            localeIdentifier: localeIdentifier,
            fullText: fullText,
            segments: segments,
            sourceNames: sourceNames
        )
    }

    /// The heading placed above each part's text: numbered, so the order the
    /// files were combined in is visible, and dashed so it reads as a
    /// separator rather than spoken content.
    public static func heading(for sourceName: String, position: Int) -> String {
        "--- \(position). \(sourceName) ---"
    }

    /// How the combined transcript names itself: the single name when there is
    /// one part, otherwise a count that stays short however many were combined.
    static func combinedSourceName(_ sourceNames: [String]) -> String {
        guard sourceNames.count > 1 else {
            return sourceNames.first ?? "Transcript"
        }
        return "Combined transcript (\(sourceNames.count) files)"
    }
}
