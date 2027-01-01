import Foundation

/// One request to `POST /api/v1/sync`. The server applies all of it or none of it.
struct SyncPayload: Encodable, Sendable {
    let spaceId: String
    let spaceName: String?
    var meetings: [MeetingCopy] = []
    var facts: [MemoryFact] = []
    var tombstones: [Tombstone] = []

    struct Tombstone: Encodable, Sendable {
        let id: String
        let type: String
    }

    struct Track: Encodable, Sendable {
        let id: String
        let sourceType: AudioSourceType
    }

    struct Line: Encodable, Sendable {
        let id: String
        let trackId: String
        let speakerLabel: String
        let text: String
        let translation: String?
        let startOffsetMs: Int64
        let endOffsetMs: Int64
        let revision: Int
    }

    struct MeetingCopy: Encodable, Sendable {
        let id: String
        let title: String
        let scheduledStartTime: Date?
        let actualStartTime: Date?
        let actualEndTime: Date?
        let state: MeetingState
        let agenda: String
        let sensitivity: String
        let version: Int
        let tracks: [Track]
        let segments: [Line]
        let summary: MeetingSummary?

        init(_ meeting: Meeting, segments: [TranscriptSegment], summary: MeetingSummary?) {
            id = meeting.id
            title = meeting.title
            scheduledStartTime = meeting.scheduledStartTime
            actualStartTime = meeting.actualStartTime
            actualEndTime = meeting.actualEndTime
            state = meeting.state
            agenda = meeting.agenda
            sensitivity = meeting.sensitivity
            version = max(0, meeting.version)
            let final = segments.filter { !$0.isProvisional }
            tracks = Set(final.map(\.trackId)).sorted().map {
                Track(id: $0, sourceType: MeetingRecording.source(ofTrack: $0))
            }
            self.segments = final.map {
                Line(
                    id: $0.id, trackId: $0.trackId, speakerLabel: $0.speakerLabel,
                    text: $0.text, translation: $0.translation,
                    startOffsetMs: max(0, $0.startOffsetMs), endOffsetMs: max(0, $0.endOffsetMs),
                    revision: max(0, $0.revision)
                )
            }
            self.summary = summary
        }
    }

    /// Reads what the entries stand for as it is now. Items that no longer exist are left out:
    /// deleting them put their own entry in the outbox.
    init(entries: [LocalDatabaseStore.OutboxEntry], spaceId: String, store: LocalDatabaseStore) {
        self.spaceId = spaceId
        spaceName = store.getContextSpace(id: spaceId)?.name
        let storedFacts = entries.contains { $0.kind == .fact }
            ? Dictionary(uniqueKeysWithValues: store.getMemoryFacts(for: spaceId).map { ($0.id, $0) })
            : [:]
        for entry in entries {
            switch entry.kind {
            case .meeting:
                guard let meeting = store.getMeeting(id: entry.entityId) else { continue }
                meetings.append(MeetingCopy(
                    meeting,
                    segments: store.getTranscriptSegments(meetingId: meeting.id),
                    summary: store.getSummary(meetingId: meeting.id)
                ))
            case .fact:
                if let fact = storedFacts[entry.entityId] { facts.append(fact) }
            case .deletedMeeting: tombstones.append(Tombstone(id: entry.entityId, type: "meeting"))
            case .deletedFact: tombstones.append(Tombstone(id: entry.entityId, type: "memory"))
            case .deletedSpace: tombstones.append(Tombstone(id: entry.entityId, type: "space"))
            }
        }
    }

    var isEmpty: Bool { meetings.isEmpty && facts.isEmpty && tombstones.isEmpty }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}
