import Foundation

/// Saves one track's audio in the order it arrives, away from the thread that captures it.
final class TrackRecorder: Sendable {
    private let input: AsyncStream<(pcm: Data, startMs: Double)>.Continuation
    private let work: Task<Void, Never>

    init(
        writer: EncryptedChunkWriter,
        onSaved: @escaping @Sendable (AudioChunk) -> Void,
        onProblem: @escaping @Sendable (String?) -> Void
    ) {
        let (stream, input) = AsyncStream.makeStream(of: (pcm: Data, startMs: Double).self)
        self.input = input
        work = Task(priority: .userInitiated) {
            var isFailing = false
            func attempt(_ save: () async throws -> [AudioChunk]) async {
                do {
                    let saved = try await save()
                    saved.forEach(onSaved)
                    if isFailing, !saved.isEmpty {
                        isFailing = false
                        onProblem(nil)
                    }
                } catch {
                    if !isFailing { onProblem("Audio can't be saved. \(error.localizedDescription)") }
                    isFailing = true
                }
            }

            for await (pcm, startMs) in stream {
                await attempt { try await writer.append(pcm, startMs: startMs) }
            }
            await attempt { try await writer.flush() }
        }
    }

    func append(_ pcm: Data, startMs: Double) {
        input.yield((pcm, startMs))
    }

    /// Returns when everything received so far has been saved or has failed.
    func finish() async {
        input.finish()
        await work.value
    }
}
