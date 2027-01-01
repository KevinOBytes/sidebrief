import AppKit
import Combine
import SwiftUI

/// What the windows share: spaces, saved meetings and the meeting that is running.
@MainActor
public final class AppModel: ObservableObject {
    public static let shared = AppModel()

    public enum Section: Hashable {
        case live
        case meetings
        case memory
        case people
    }

    @Published public var section = Section.live
    @Published public private(set) var spaces: [ContextSpace] = []
    @Published public private(set) var activeSpace: ContextSpace
    @Published public private(set) var meetings: [Meeting] = []
    @Published public var selectedMeetingId: String?
    @Published public private(set) var summarizing: Set<String> = []
    @Published public private(set) var summaryErrors: [String: String] = [:]
    @Published public private(set) var facts: [MemoryFact] = []
    /// Saved meetings with a question that is being answered.
    @Published private(set) var answering: Set<String> = []
    @Published private(set) var answerErrors: [String: String] = [:]

    public let live: LiveMeeting
    public let memory: MemorySettings
    public let store: LocalDatabaseStore
    public let voices: VoiceLibrary
    private var settings = AppSettings()
    private var subscriptions: Set<AnyCancellable> = []

    private static let spaceKey = "selected_space_id"

    init(store: LocalDatabaseStore = .shared, memory: MemorySettings = .shared, live: LiveMeeting? = nil, voices: VoiceLibrary? = nil) {
        self.store = store
        self.voices = voices ?? VoiceLibrary(store: store)
        self.memory = memory
        self.live = live ?? LiveMeeting(store: store)

        if store.getContextSpaces().isEmpty { ContextSpace.defaultSpaces.forEach(store.saveContextSpace) }
        let spaces = store.getContextSpaces()
        let savedSpace = AppDataLocation.defaults.string(forKey: Self.spaceKey)
        self.spaces = spaces
        activeSpace = spaces.first { $0.id == savedSpace } ?? spaces.first ?? ContextSpace.defaultSpaces[0]

        closeInterruptedMeetings()
        reloadMeetings()
        reloadFacts()
        memory.reload()
        observe()
        if AppDataLocation.isLive { keepHouse() }
    }

    /// The app can stay open for weeks, so this can't happen at launch alone.
    private func keepHouse() {
        Task { [weak self] in
            while !Task.isCancelled {
                self?.deleteExpiredRecordings()
                await UpdateCheckerService.shared.checkDaily()
                try? await Task.sleep(for: .seconds(6 * 3_600))
            }
        }
    }

    private func observe() {
        live.onFinished = { [weak self] meeting in self?.meetingFinished(meeting) }
        memory.$searchProblem
            .sink { [weak self] in self?.live.setMemoryProblem($0) }
            .store(in: &subscriptions)
        // Waits for a pause, so that a meeting, its summary and quick edits go out together.
        store.outboxChanges
            .debounce(for: .seconds(3), scheduler: RunLoop.main)
            .sink { MainActor.assumeIsolated { SyncEngine.shared.syncInBackground() } }
            .store(in: &subscriptions)
        SyncEngine.shared.syncInBackground()
        // Keys and settings can change while a meeting runs, and typing changes them once per letter.
        Publishers.Merge(
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () },
            CredentialStore.shared.objectWillChange.map { _ in () }
        )
        .debounce(for: .milliseconds(600), scheduler: RunLoop.main)
        .sink { [weak self] in MainActor.assumeIsolated { self?.applySettings() } }
        .store(in: &subscriptions)
    }

    private func applySettings() {
        let current = AppSettings()
        let assistant = MeetingSetup.assistant(settings: current, space: liveSpace)
        if live.isActive { live.apply(settings: current, assistant: assistant) }
        settings = current
    }

    private var liveSpace: ContextSpace {
        spaces.first { $0.id == live.meeting?.spaceId } ?? activeSpace
    }

    // MARK: - Meetings

    public func startMeeting(title: String = "", agenda: String = "") {
        guard !live.isActive else { return }
        section = .live
        // Recording never waits for the memory. What was read before is searched until the new notes are in.
        if !memory.isLoading { memory.reload() }
        Task {
            await live.start(.current(space: activeSpace, title: title, agenda: agenda, store: store, memory: memory, voices: voices))
            // The call is in front from now on, so the help has to be above it.
            let opensPanel = UserDefaults.standard.object(forKey: SettingsKey.opensPanel) as? Bool ?? true
            if live.phase == .recording, opensPanel { showFloatingPanel() }
        }
    }

    /// Asks for help, and makes sure that the answer can be seen.
    public func requestHelp() {
        guard live.phase == .recording || live.phase == .paused else { return }
        live.requestHelp()
        showFloatingPanel()
    }

    public func stopMeeting() {
        Task { await live.stop() }
    }

    private func meetingFinished(_ meeting: Meeting) {
        FloatingPanelController.shared.hide()
        reloadMeetings()
        selectedMeetingId = meeting.id
        learnVoices(in: meeting)
        if live.segments.isEmpty || live.isOverLimit || !AppSettings().summarizesAutomatically { return }
        summarize(meeting)
    }

    public func summarize(_ meeting: Meeting) {
        guard !summarizing.contains(meeting.id) else { return }
        summarizing.insert(meeting.id)
        summaryErrors[meeting.id] = nil
        let (assistant, guidance) = helper(for: spaces.first { $0.id == meeting.spaceId } ?? activeSpace)
        let transcript = store.getTranscriptSegments(meetingId: meeting.id)
        Task {
            do {
                let summary = try await assistant.summarize(
                    meetingId: meeting.id, transcript: transcript, agenda: meeting.agenda, guidance: guidance
                )
                var newest = summary.value
                newest.version = (store.getSummary(meetingId: meeting.id)?.version ?? 0) + 1
                store.saveSummary(newest)
                store.addCost(summary.usage, toMeeting: meeting.id)
                reloadMeetings()
            } catch {
                summaryErrors[meeting.id] = error.localizedDescription
            }
            summarizing.remove(meeting.id)
        }
    }

    private func helper(for space: ContextSpace) -> (MeetingAssistant, guidance: String) {
        let settings = AppSettings()
        let guidance = [settings.profile.text(for: settings.userName), space.customPrompt]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        return (assistantForTests ?? MeetingSetup.assistant(settings: settings, space: space), guidance)
    }

    /// Stands in for the user's AI service in tests.
    var assistantForTests: MeetingAssistant?

    /// Answers a question about a saved meeting and keeps both with it.
    func ask(_ question: String, about meeting: Meeting) async {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, answering.insert(meeting.id).inserted else { return }
        defer { answering.remove(meeting.id) }
        answerErrors[meeting.id] = nil
        store.saveChatMessage(ChatMessage(meetingId: meeting.id, sender: .user, text: question))
        let (store, space) = (store, meeting.spaceId)
        let (assistant, guidance) = helper(for: spaces.first { $0.id == space } ?? activeSpace)
        let find = memory.finder(for: space, facts: store.getMemoryFacts(for: space)) {
            PastMeetings.passages(in: store, spaceId: space, excluding: meeting.id)
        }
        do {
            let answer = try await assistant.answer(
                history: store.getChat(meetingId: meeting.id),
                transcript: store.getTranscriptSegments(meetingId: meeting.id).filter { !$0.isProvisional },
                memory: await find(question), agenda: meeting.agenda, guidance: guidance
            )
            store.saveChatMessage(ChatMessage(meetingId: meeting.id, sender: .assistant, text: answer.value))
            store.addCost(answer.usage, toMeeting: meeting.id)
            reloadMeetings()
        } catch {
            answerErrors[meeting.id] = error.localizedDescription
        }
    }

    struct MeetingsAnswer {
        let text: String
        let meetings: [Meeting]
    }

    /// Answers a question from every finished meeting of one space. Only the parts that match are sent.
    func ask(_ question: String, acrossMeetingsIn space: ContextSpace) async throws -> MeetingsAnswer {
        let store = store
        let passages = await Task.detached {
            PassageIndex(PastMeetings.passages(in: store, spaceId: space.id)).search(question, limit: 14)
        }.value
        guard !passages.isEmpty else {
            return MeetingsAnswer(text: "No meeting in \(space.name) mentions these words. Try other ones.", meetings: [])
        }
        let (assistant, guidance) = helper(for: space)
        let answer = try await assistant.answer(
            history: [ChatMessage(meetingId: "", sender: .user, text: question)], transcript: [], memory: passages, guidance: guidance
        )
        store.addSpending(answer.usage.costUSD ?? 0)
        var sources: [Meeting] = []
        for meeting in passages.compactMap({ PastMeetings.meeting(of: $0, in: meetings) }) where !sources.contains(where: { $0.id == meeting.id }) {
            sources.append(meeting)
        }
        return MeetingsAnswer(text: answer.value, meetings: sources)
    }

    public func reloadMeetings() {
        meetings = store.getMeetings()
    }

    public func renameMeeting(_ id: String, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, var meeting = store.getMeeting(id: id) else { return }
        meeting.title = title
        store.saveMeeting(meeting)
        reloadMeetings()
    }

    /// Gives a speaker a name in one meeting, and keeps the person for later meetings in the same space.
    public func nameSpeaker(_ label: String, to name: String, in meeting: Meeting) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != label else { return }
        if live.meeting?.id == meeting.id {
            live.renameSpeaker(label, to: name)
        } else {
            store.renameSpeakerInTranscript(meetingId: meeting.id, oldLabel: label, newLabel: name)
        }
        let isKnown = store.getSpeakerProfiles(spaceId: meeting.spaceId)
            .contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        if !isKnown { store.saveSpeakerProfile(SpeakerProfile(spaceId: meeting.spaceId, name: name)) }
        if meeting.state == .completed { learnVoices(in: meeting) }
    }

    /// Only for the people whose switch is on and who have no profile yet.
    private func learnVoices(in meeting: Meeting) {
        Task { await voices.learnMissing(among: store.getSpeakerProfiles(spaceId: meeting.spaceId)) }
    }

    public func deleteMeeting(_ meeting: Meeting) {
        store.deleteMeeting(id: meeting.id, spaceId: meeting.spaceId)
        MeetingRecording.delete(meetingId: meeting.id)
        if selectedMeetingId == meeting.id { selectedMeetingId = nil }
        if live.meeting?.id == meeting.id { live.clear() }
        reloadMeetings()
    }

    /// Deletes the audio for good. The transcript, the summary and the rest of the meeting stay.
    public func deleteRecording(of meeting: Meeting) {
        guard !(live.isActive && live.meeting?.id == meeting.id) else { return }
        MeetingRecording.delete(meetingId: meeting.id)
        store.deleteAudioChunks(meetingId: meeting.id)
    }

    /// The recordings that would go if `space` kept them for `days` days.
    func expiredRecordings(in space: ContextSpace, days: Int) -> [Meeting] {
        var space = space
        space.retentionDays = days
        return MeetingRecording.expired(store.getMeetings(spaceId: space.id), spaces: [space], withAudio: Set(store.recordingSizes().keys))
    }

    func deleteExpiredRecordings() {
        guard spaces.contains(where: { $0.retentionDays > 0 }) else { return }
        MeetingRecording.expired(store.getMeetings(), spaces: spaces, withAudio: Set(store.recordingSizes().keys)).forEach(deleteRecording)
    }

    /// A meeting that is still marked as running was cut short by a crash or a shutdown. What was saved is kept.
    private func closeInterruptedMeetings() {
        for var meeting in store.getMeetings() where meeting.state == .recording || meeting.state == .paused {
            let lastAudio = store.getAudioChunks(meetingId: meeting.id).map(\.endOffsetMs).max() ?? 0
            let start = meeting.actualStartTime ?? meeting.createdAt
            meeting.actualEndTime = start.addingTimeInterval(Double(lastAudio) / 1_000)
            meeting.state = .completed
            store.saveMeeting(meeting)
        }
    }

    // MARK: - Spaces

    public func activate(_ space: ContextSpace) {
        activeSpace = space
        AppDataLocation.defaults.set(space.id, forKey: Self.spaceKey)
        reloadFacts()
    }

    public func save(_ space: ContextSpace) {
        store.saveContextSpace(space)
        spaces = store.getContextSpaces()
        if space.id == activeSpace.id { activeSpace = space }
        applySettings()
    }

    /// The last space can't be deleted, because every meeting belongs to one.
    public func delete(_ space: ContextSpace) {
        guard spaces.count > 1, space.id != ContextSpace.defaultSpaces[0].id else { return }
        store.deleteContextSpace(id: space.id)
        spaces = store.getContextSpaces()
        if activeSpace.id == space.id, let first = spaces.first { activate(first) }
    }

    // MARK: - Facts

    public func reloadFacts() {
        facts = store.getMemoryFacts(for: activeSpace.id)
    }

    public func save(_ fact: MemoryFact) {
        store.saveMemoryFact(fact)
        reloadFacts()
    }

    public func deleteFact(_ fact: MemoryFact) {
        store.deleteMemoryFact(id: fact.id, spaceId: fact.spaceId)
        reloadFacts()
    }

    // MARK: - Floating panel

    public func toggleFloatingPanel() {
        if FloatingPanelController.shared.isVisible { FloatingPanelController.shared.hide() } else { showFloatingPanel() }
    }

    private func showFloatingPanel() {
        FloatingPanelController.shared.show { FloatingAssistantView().environmentObject(live) }
    }
}
