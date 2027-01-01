import Foundation

/// Translates finished lines in small batches, one request at a time, so that a fast talker doesn't cause a request per line.
@MainActor
final class LiveTranslator {
    var onTranslated: (([String: String]) -> Void)?
    var onUsage: ((LLMUsage) -> Void)?
    /// Called with a line that isn't finished and what it means so far.
    var onPreview: ((String, String) -> Void)?
    /// Called with what went wrong, or nil when translation works again.
    var onProblem: ((String?) -> Void)?

    private let translate: @Sendable ([TranscriptSegment], String) async throws -> Billed<[String: String]>
    private var language: String?
    private var waiting: [TranscriptSegment] = []
    private var task: Task<Void, Never>?
    private var hasProblem = false
    private let retryDelay: Duration
    private let preview: (@Sendable ([TranscriptSegment], String) async throws -> Billed<[String: String]>)?
    private let previewGap: Duration
    private var previewTask: Task<Void, Never>?
    private var lastPreview: (id: String, words: Int, at: ContinuousClock.Instant)?
    /// Fewer words seldom mean anything yet, and each preview is a request.
    static let wordsForPreview = 5

    static let batchSize = 8
    /// Older lines aren't worth catching up on once this many are waiting.
    static let longestQueue = 40

    init(
        retryDelay: Duration = .seconds(5),
        previewGap: Duration = .milliseconds(2_500),
        preview: (@Sendable ([TranscriptSegment], String) async throws -> Billed<[String: String]>)? = nil,
        translate: @escaping @Sendable ([TranscriptSegment], String) async throws -> Billed<[String: String]>
    ) {
        self.retryDelay = retryDelay
        self.previewGap = previewGap
        self.preview = preview
        self.translate = translate
    }

    /// Nil turns translation off. A new language starts again with the lines given.
    func setLanguage(_ language: String?, backlog: [TranscriptSegment]) {
        guard language != self.language else { return }
        self.language = language
        task?.cancel()
        task = nil
        previewTask?.cancel()
        previewTask = nil
        lastPreview = nil
        waiting = []
        report(nil)
        if language != nil { backlog.suffix(Self.longestQueue).forEach(add) }
    }

    func add(_ segment: TranscriptSegment) {
        guard language != nil, !segment.isProvisional else { return }
        waiting.append(segment)
        waiting = Array(waiting.suffix(Self.longestQueue))
        startIfIdle()
    }

    /// Shows what a long sentence means while it is still being said. One request at a time, and only for enough new words.
    /// A failure isn't reported, because the finished line is translated anyway and reports its own.
    func addUnfinished(_ segment: TranscriptSegment) {
        guard let language, let preview, previewTask == nil, segment.isProvisional else { return }
        let words = segment.text.split(separator: " ").count
        let known = lastPreview.flatMap { $0.id == segment.id ? $0.words : nil } ?? 0
        if let lastPreview, ContinuousClock.now - lastPreview.at < previewGap { return }
        guard words >= known + Self.wordsForPreview else { return }
        lastPreview = (segment.id, words, .now)
        previewTask = Task { [weak self] in
            let result = try? await preview([segment], LanguageChoice.name(for: language))
            guard !Task.isCancelled, let self else { return }
            self.previewTask = nil
            guard let result else { return }
            self.onUsage?(result.usage)
            if let text = result.value[segment.id] { self.onPreview?(segment.id, text) }
        }
    }

    /// Translates the parts of a line that was cut where the speaker changed, in place of the whole line.
    func replace(_ id: String, with lines: [TranscriptSegment]) {
        remove([id])
        lines.forEach(add)
    }

    func remove(_ ids: [String]) {
        waiting.removeAll { ids.contains($0.id) }
    }

    /// Lets the last lines finish, but not for longer than the user wants to wait.
    func finish(within limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while task != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        task?.cancel()
        task = nil
        previewTask?.cancel()
        previewTask = nil
        waiting = []
    }

    private func startIfIdle() {
        guard task == nil, let language, !waiting.isEmpty else { return }
        task = Task { [weak self] in await self?.run(into: language) }
    }

    private func run(into language: String) async {
        while !Task.isCancelled, !waiting.isEmpty {
            let batch = Array(waiting.prefix(Self.batchSize))
            do {
                let result = try await translate(batch, LanguageChoice.name(for: language))
                onUsage?(result.usage)
                guard !Task.isCancelled else { return }
                // A line that was cut in the meantime keeps its ID but has other words, and still has to be translated.
                waiting.removeAll { line in batch.contains { $0.id == line.id && $0.text == line.text } }
                report(nil)
                if !result.value.isEmpty { onTranslated?(result.value) }
            } catch {
                guard !Task.isCancelled else { return }
                report(error.localizedDescription)
                if (error as? LLMError)?.needsUser == true {
                    waiting = []
                } else {
                    try? await Task.sleep(for: retryDelay)
                }
            }
        }
        if !Task.isCancelled { task = nil }
    }

    private func report(_ problem: String?) {
        guard problem != nil || hasProblem else { return }
        hasProblem = problem != nil
        onProblem?(problem)
    }
}
