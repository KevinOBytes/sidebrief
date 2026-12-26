import Combine
import Foundation
import Testing
@testable import SidebriefCore

/// Measures the slow paths of a meeting with made-up data. See "Build and test" in README.md.
@Suite("Benchmarks", .serialized, .enabled(if: ProcessInfo.processInfo.environment["SIDEBRIEF_BENCHMARK"] != nil))
@MainActor
struct Benchmarks {
    /// Prints the first run apart, because it includes work that is done once, then the middle and the slow end of the rest.
    private func measure(_ name: String, runs: Int = 30, _ work: () async throws -> Void) async rethrows {
        var times: [Double] = []
        for _ in 0...runs {
            let start = ContinuousClock.now
            try await work()
            let time = (ContinuousClock.now - start).components
            times.append(Double(time.seconds) * 1_000 + Double(time.attoseconds) / 1e15)
        }
        let first = times.removeFirst()
        times.sort()
        // The 95th percentile by nearest rank.
        let slow = times[max(0, Int((Double(runs) * 0.95).rounded(.up)) - 1)]
        print(String(format: "BENCH %@ | first %.3f ms | median %.3f ms | p95 %.3f ms | n=%d", name, first, times[runs / 2], slow, runs))
    }

    @Test func voice() async {
        let rate = 48_000.0
        let samples = (0..<Int(rate) * 10).map { index -> Int16 in
            let time = Double(index) / rate
            return Int16((sin(2 * .pi * 130 * time) + 0.5 * sin(2 * .pi * 260 * time) + 0.2 * sin(2 * .pi * 2_100 * time)) * 6_000)
        }
        let pcm = samples.withUnsafeBytes { Data($0) }
        await measure("voiceprint of 10 s of audio") { _ = VoiceprintEngine.extractVoiceprint(from: pcm, sampleRate: rate) }
    }

    @Test func database() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString).sqlite")
        let store = LocalDatabaseStore(databaseURL: url)
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + end) } }
        for meeting in 0..<200 {
            let id = "m\(meeting)"
            store.saveMeeting(Meeting(id: id, spaceId: "space-work", title: "Meeting \(meeting)", state: .completed))
            store.saveTranscriptSegments((0..<500).map {
                line("Line \($0) about the release plan and the budget", track: "system-\(id)", at: Int64($0) * 1_000)
            })
        }
        var next: Int64 = 0
        await measure("save one line", runs: 200) {
            next += 1
            store.saveTranscriptSegments([line("One more line", track: "system-running", at: next)])
        }
        await measure("open a transcript") { _ = store.getTranscriptSegments(meetingId: "m100") }
        await measure("search 200 meetings, no match", runs: 5) { _ = store.getMeetings(query: "zebra") }
    }

    @Test func memory() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString)")
        let project = folder.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let words = String(repeating: "We agreed to move the release and check the budget with finance first. ", count: 8)
        for session in 0..<100 {
            let lines = (0..<200).map { index in
                #"{"type":"\#(index % 2 == 0 ? "user" : "assistant")","uuid":"\#(session)-\#(index)","cwd":"/x/demo","message":{"role":"user","content":"\#(index) \#(words)"}}"#
            }
            try Data(lines.joined(separator: "\n").utf8).write(to: project.appendingPathComponent("\(session).jsonl"))
        }
        let library = MemoryLibrary()
        let connection = MemoryConnection(id: "c", kind: .claudeSessions, name: "Claude", location: folder.path, spaceIds: ["w"])
        await measure("read 100 Claude sessions, 20,000 messages", runs: 5) { await library.refresh([connection], honchoToken: nil) }
        await measure("search them") { _ = await library.search("release budget finance", spaceId: "w") }
    }

    @Test func redraws() async {
        let audio = FakeAudio()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString).sqlite")
        let live = LiveMeeting(audio: audio, store: LocalDatabaseStore(databaseURL: url))
        await live.start(MeetingSetup(
            space: ContextSpace(id: "space-test", name: "Test"),
            settings: AppSettings(defaults: UserDefaults(suiteName: "bench-\(UUID().uuidString)")!),
            assistant: MeetingAssistant(provider: .openrouter, apiKey: "", liveModel: "m", summaryModel: "m"),
            transcriber: LateTranscriber()
        ))
        var count = 0
        let watch = live.objectWillChange.sink { count += 1 }
        for _ in 0..<50 {
            for source in [AudioSourceType.microphone, .systemAudio] { audio.input.yield(.level(source, AudioLevelMeter(linearLevel: 0.5))) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        print("BENCH whole-screen updates in 5 s of silence | \(count)")
        watch.cancel()
        await live.stop()
    }
}
