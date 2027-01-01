import CryptoKit
import Foundation

/// The voices the user allowed Sidebrief to recognize. A profile exists only for a person whose switch is on. It is
/// encrypted with a key in this Mac's Keychain, and is never copied to a server.
@MainActor
public final class VoiceLibrary: ObservableObject {
    public enum State: Equatable, Sendable {
        case off
        case learning
        /// On, but there was no recording to learn from yet, or it didn't work.
        case waiting(String)
        case ready
    }

    @Published public private(set) var states: [String: State] = [:]

    private let store: LocalDatabaseStore
    private let model: any VoiceEmbedding
    private let secrets: SecretStorage
    private static let account = "voice-profiles"

    init(store: LocalDatabaseStore, model: any VoiceEmbedding = VoiceModel.shared, secrets: SecretStorage? = nil) {
        self.store = store
        self.model = model
        self.secrets = secrets ?? AppDataLocation.secretStorage(service: "com.sidebrief.voices")
        for (id, sealed) in store.voiceProfiles() {
            states[id] = sealed == nil ? .waiting(VoiceError.tooLittle.localizedDescription) : .ready
        }
    }

    func state(of person: SpeakerProfile) -> State { states[person.id] ?? .off }

    /// Turning it off deletes the profile at once.
    func setAllowed(_ isAllowed: Bool, for person: SpeakerProfile) async {
        guard isAllowed else {
            store.deleteVoiceProfile(person: person.id)
            states[person.id] = nil
            return
        }
        store.saveVoiceProfile(nil, person: person.id)
        await learn(person)
    }

    func forget(_ person: SpeakerProfile) {
        store.deleteVoiceProfile(person: person.id)
        states[person.id] = nil
    }

    /// Makes the profiles that are still missing, after a meeting or after someone got a name.
    func learnMissing(among people: [SpeakerProfile]) async {
        for person in people { if case .waiting = state(of: person) { await learn(person) } }
    }

    private func learn(_ person: SpeakerProfile) async {
        guard states[person.id] != .learning else { return }
        states[person.id] = .learning
        do {
            let (store, model) = (store, model)
            let profile = try await Task.detached(priority: .utility) { try await Self.profile(of: person, in: store, with: model) }.value
            // The switch can have been turned off in the meantime.
            guard states[person.id] == .learning else { return }
            store.saveVoiceProfile(try seal(profile), person: person.id)
            states[person.id] = .ready
        } catch {
            if states[person.id] == .learning { states[person.id] = .waiting(error.localizedDescription) }
        }
    }

    /// Learns from the newest meetings in which the user gave this person their name.
    private nonisolated static func profile(
        of person: SpeakerProfile, in store: LocalDatabaseStore, with model: any VoiceEmbedding
    ) async throws -> [Float] {
        var voices: [[Float]] = []
        for meeting in store.getMeetings(spaceId: person.spaceId).prefix(30) where voices.count < 6 {
            let lines = store.getTranscriptSegments(meetingId: meeting.id).filter { $0.speakerLabel == person.name && !$0.isProvisional }
            guard !lines.isEmpty else { continue }
            for piece in (try? VoiceAudio.pieces(of: lines, chunks: store.getAudioChunks(meetingId: meeting.id))) ?? [] {
                voices.append(try await model.profile(of: piece))
            }
        }
        guard voices.count >= 2 else { throw VoiceError.tooLittle }
        guard let profile = VoiceMatcher.profile(from: voices) else { throw VoiceError.mixed }
        return profile
    }

    /// Compares speakers in a running meeting with the allowed people of its space, or nil when there are none.
    func matcher(for people: [SpeakerProfile]) -> (@Sendable ([TranscriptSegment]) async -> String?)? {
        let sealed = store.voiceProfiles()
        let known = people.compactMap { person -> (name: String, profile: [Float])? in
            guard let data = sealed[person.id] ?? nil, let profile = try? open(data) else { return nil }
            return (person.name, profile)
        }
        guard !known.isEmpty else { return nil }
        let (store, model) = (store, model)
        return { lines in
            guard let meeting = lines.first?.meetingId,
                  let pieces = try? VoiceAudio.pieces(of: lines, chunks: store.getAudioChunks(meetingId: meeting), limit: 4) else { return nil }
            var voices: [[Float]] = []
            for piece in pieces { if let voice = try? await model.profile(of: piece) { voices.append(voice) } }
            return VoiceMatcher.profile(from: voices).flatMap { VoiceMatcher.best(for: $0, among: known) }
        }
    }

    private func key() throws -> SymmetricKey {
        if let data = try secrets.read(account: Self.account) { return SymmetricKey(data: data) }
        let key = SymmetricKey(size: .bits256)
        try secrets.write(key.withUnsafeBytes { Data($0) }, account: Self.account)
        return key
    }

    private func seal(_ profile: [Float]) throws -> Data {
        let box = try AES.GCM.seal(profile.withUnsafeBytes { Data($0) }, using: key())
        guard let data = box.combined else { throw VoiceError.model }
        return data
    }

    private func open(_ sealed: Data) throws -> [Float] {
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key())
        return data.withUnsafeBytes { raw in (0..<raw.count / 4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
    }
}
