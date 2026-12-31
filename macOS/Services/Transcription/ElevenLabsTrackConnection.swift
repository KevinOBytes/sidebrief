import Foundation

/// Keeps one audio track connected to ElevenLabs for a whole meeting.
///
/// Audio waits here while the connection is down and is sent when it is back, and `finish` waits for
/// the last words. Recording never depends on this: the audio itself is saved elsewhere.
actor ElevenLabsTrackConnection {
    struct Timing: Sendable {
        var finalText: Duration = .seconds(4)
        var firstRetry: Duration = .milliseconds(500)
        var longestRetry: Duration = .seconds(10)
    }

    private enum Outcome {
        case fatal(String)
        case lost(isRoutine: Bool, detail: String)
    }

    private let track: AudioTrack
    private let meetingId: String
    private let request: URLRequest
    private let connect: @Sendable (URLRequest) -> any RealtimeSocket
    private let emit: @Sendable (TranscriptionEvent) -> Void
    private let timing: Timing

    private var socket: (any RealtimeSocket)?
    private var runTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var isLive = false
    private var hasFailed = false
    private var isFinishing = false
    private var hasEnded = false
    private var isAwaitingFinalText = false
    private var hasWarnedAboutLoss = false

    /// Audio that hasn't been sent yet.
    private var pending = Data()
    private var segmentId = UUID().uuidString
    private var partialText = ""
    private var speechStartMs: Int64?
    private var latestMs: Int64 = 0
    /// Finished lines whose speakers aren't known yet, by the service's number for them.
    private var unlabeled: [Int: TranscriptSegment] = [:]
    private var speakers = SpeakerNumbers()

    private var bytesPerSecond: Int { Int(track.sampleRate) * MemoryLayout<Int16>.size }
    private static let silenceRMS = 20.0
    private static let longestOutageSeconds = 60

    init(
        track: AudioTrack,
        meetingId: String,
        request: URLRequest,
        timing: Timing = Timing(),
        connect: @escaping @Sendable (URLRequest) -> any RealtimeSocket,
        emit: @escaping @Sendable (TranscriptionEvent) -> Void
    ) {
        self.track = track
        self.meetingId = meetingId
        self.request = request
        self.timing = timing
        self.connect = connect
        self.emit = emit
    }

    func start() {
        guard runTask == nil else { return }
        runTask = Task { await self.run() }
    }

    func append(_ pcm: Data, offsetMs: Int64) {
        guard !hasFailed, !isFinishing else { return }
        latestMs = offsetMs
        if PCM16.rms(pcm) >= Self.silenceRMS {
            if speechStartMs == nil { speechStartMs = offsetMs }
        }

        pending.append(pcm)
        let limit = Self.longestOutageSeconds * bytesPerSecond
        if pending.count > limit {
            pending = Data(pending.suffix(limit))
            if !hasWarnedAboutLoss {
                hasWarnedAboutLoss = true
                emit(.error(
                    trackId: track.id,
                    message: "ElevenLabs has been unreachable for over a minute, so part of the transcript will be missing. The recording is still being saved."
                ))
            }
        }
        sendPending()
    }

    /// Sends what is left, waits for the last words, then closes.
    func finish() async {
        guard !isFinishing else { return }
        isFinishing = true
        let deadline = ContinuousClock.now + timing.finalText

        if speechStartMs != nil {
            await wait(until: deadline) { isLive || hasFailed }
            sendPending()
            await wait(until: deadline) { !isLive || (sendTask == nil && pending.isEmpty) }
            if isLive, let socket {
                isAwaitingFinalText = true
                try? await socket.send(ElevenLabsMessage.audio(Data(), sampleRate: Int(track.sampleRate), commit: true))
                await wait(until: deadline) { !isAwaitingFinalText || !isLive }
            }
        }
        // Who said the last lines can arrive a moment after the words.
        await wait(until: deadline) { unlabeled.isEmpty || !isLive }

        hasEnded = true
        isLive = false
        runTask?.cancel()
        socket?.close()
        commitUnfinishedWords()
        emit(.closed(trackId: track.id))
    }

    // MARK: - Connection

    private func run() async {
        var failures = 0
        while !hasEnded, !hasFailed {
            let socket = connect(request)
            self.socket = socket
            let startedAt = ContinuousClock.now
            let outcome = await listen(to: socket)
            socket.close()
            guard !hasEnded else { return }
            isLive = false
            commitUnfinishedWords()

            switch outcome {
            case .fatal(let message):
                hasFailed = true
                pending = Data()
                emit(.error(trackId: track.id, message: message))
            case .lost(let isRoutine, let detail):
                // A connection that held for a while was healthy, so start counting again.
                failures = ContinuousClock.now - startedAt > .seconds(30) ? 1 : failures + 1
                if !isRoutine || failures > 1 {
                    let reason = detail.isEmpty ? "" : " (\(detail))"
                    emit(.error(trackId: track.id, message: "Lost the connection to ElevenLabs\(reason). Reconnecting."))
                }
                let delay = timing.firstRetry * (1 << min(failures - 1, 6))
                try? await Task.sleep(for: min(delay, timing.longestRetry))
            }
        }
    }

    private func listen(to socket: any RealtimeSocket) async -> Outcome {
        do {
            while true {
                let text = try await socket.receive()
                guard let message = ElevenLabsMessage(text) else { continue }
                if let outcome = handle(message) { return outcome }
            }
        } catch {
            if let status = socket.refusedStatus, status == 401 || status == 403 {
                return .fatal("ElevenLabs refused the API key. Check it in Settings.")
            }
            return .lost(isRoutine: false, detail: error.localizedDescription)
        }
    }

    private func handle(_ message: ElevenLabsMessage) -> Outcome? {
        switch message {
        case .sessionStarted:
            isLive = true
            // A new session counts its lines and speakers from the start again.
            unlabeled = [:]
            speakers.startSession()
            hasWarnedAboutLoss = false
            emit(.started(trackId: track.id))
            sendPending()
        case .partial(let text):
            partialText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !partialText.isEmpty {
                emit(.provisional(segment: segment(partialText, isProvisional: true)))
            }
        case .committed(let text, let index):
            commit(text, index: index)
            isAwaitingFinalText = false
        case .diarized(let index, let words):
            label(index, words)
        case .speakersMerged(let from, let into):
            if let change = speakers.merge(from, into: into) {
                emit(.speakersMerged(from: change.from, into: change.into))
            }
        case .failure(.fatal, let detail):
            return .fatal(detail)
        case .failure(.endsSession(let isRoutine), let detail):
            return .lost(isRoutine: isRoutine, detail: detail)
        case .failure(.ignorable, _):
            isAwaitingFinalText = false
        }
        return nil
    }

    // MARK: - Sending

    /// Sends in one task at a time, which keeps the audio in order.
    private func sendPending() {
        guard isLive, sendTask == nil, let socket, pending.count >= smallestSend else { return }
        sendTask = Task { await self.drain(to: socket) }
    }

    /// A tenth of a second, or whatever is left at the end.
    private var smallestSend: Int { isFinishing ? 1 : bytesPerSecond / 10 }

    private func drain(to socket: any RealtimeSocket) async {
        while isLive, self.socket === socket, pending.count >= smallestSend {
            let size = min(pending.count, bytesPerSecond)
            let chunk = Data(pending.prefix(size))
            pending = Data(pending.dropFirst(size))
            do {
                try await socket.send(ElevenLabsMessage.audio(chunk, sampleRate: Int(track.sampleRate)))
            } catch {
                pending = chunk + pending
                socket.close()
                break
            }
        }
        sendTask = nil
    }

    // MARK: - Text

    private func commit(_ text: String, index: Int? = nil) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        partialText = ""
        guard !words.isEmpty else { return }
        let finished = segment(words, isProvisional: false)
        if let index, track.sourceType == .systemAudio { unlabeled[index] = finished }
        emit(.committed(segment: finished))
        segmentId = UUID().uuidString
        speechStartMs = nil
    }

    /// The words are shown before anyone knows who said them, and the names follow.
    private func label(_ index: Int, _ words: [ElevenLabsMessage.Word]) {
        guard let line = unlabeled.removeValue(forKey: index) else { return }
        let turns = SpeakerTurns.split(words)
        guard turns.contains(where: { $0.speaker != nil }) else { return }
        let first = turns.compactMap(\.start).first
        var pieces: [TranscriptSegment] = []
        for (position, turn) in turns.enumerated() {
            let offset = turn.start.flatMap { start in first.map { Int64((start - $0) * 1_000) } } ?? 0
            let start = min(line.endOffsetMs, max(pieces.last?.startOffsetMs ?? line.startOffsetMs, line.startOffsetMs + offset))
            if let last = pieces.indices.last { pieces[last].endOffsetMs = max(pieces[last].startOffsetMs, start) }
            let id = position == 0 ? line.id : UUID().uuidString
            pieces.append(TranscriptSegment(
                id: id, meetingId: line.meetingId, trackId: line.trackId, providerSegmentId: line.id,
                speakerLabel: turn.speaker.map { speakers.label(for: $0) } ?? SpeakerLabel.others,
                text: turn.text, startOffsetMs: start, endOffsetMs: line.endOffsetMs
            ))
        }
        emit(.relabeled(segmentId: line.id, segments: pieces))
    }

    /// Words the user already saw are kept when the connection ends before they are final.
    private func commitUnfinishedWords() {
        commit(partialText)
    }

    private func segment(_ text: String, isProvisional: Bool) -> TranscriptSegment {
        let start = speechStartMs ?? latestMs
        return TranscriptSegment(
            id: segmentId,
            meetingId: meetingId,
            trackId: track.id,
            providerSegmentId: segmentId,
            speakerLabel: track.sourceType == .microphone ? SpeakerLabel.user : SpeakerLabel.others,
            text: text,
            startOffsetMs: start,
            endOffsetMs: max(start + 500, latestMs),
            isProvisional: isProvisional
        )
    }

    private func wait(until deadline: ContinuousClock.Instant, _ condition: () -> Bool) async {
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
