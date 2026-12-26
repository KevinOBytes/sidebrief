import Foundation
import Testing
@testable import SidebriefCore

@Suite("When suggestions are asked for")
@MainActor
struct AssistanceCoordinatorTests {
    /// Each request searches the memory once, so counting searches counts requests.
    private actor Requests {
        var count = 0
        func add() { count += 1 }
    }

    private final class Clock { var now = Date(timeIntervalSince1970: 1_000) }

    private let answer = #"{"topic":"Plan","response":{"label":"Answer","text":"Yes.","reason":null},"alternatives":[],"evidence":[],"uncertainty":null,"followUps":[]}"#

    private func coordinator(_ requests: Requests, _ clock: Clock, key: String) -> AssistanceCoordinator {
        AssistanceCoordinator(
            meetingId: "m",
            assistant: MeetingAssistant(
                provider: .openrouter, apiKey: key, liveModel: "m", summaryModel: "m",
                session: LLMStub.session(key: key, reply: LLMStub.chat(answer))
            ),
            now: { clock.now },
            findMemory: { _ in await requests.add(); return [] }
        )
    }

    private func settle(_ requests: Requests, at count: Int) async -> Bool {
        for _ in 0..<100 {
            if await requests.count == count { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        // Long enough for an answer, and for a request that shouldn't be there to show up.
        try? await Task.sleep(for: .milliseconds(150))
        return await requests.count == count
    }

    @Test("Finishing a sentence that was already sent doesn't cost another request, and new words do")
    func sendsWordsOnce() async {
        let requests = Requests(), clock = Clock()
        let assistance = coordinator(requests, clock, key: "once")
        assistance.handleProvisionalSegment(line("We should ship the export button", track: "system-m", at: 0, id: "a", isProvisional: true))
        assistance.checkPeriodicCadence()
        #expect(await settle(requests, at: 1))

        clock.now += 20
        assistance.handleCommittedSegment(line("We should ship the export button.", track: "system-m", at: 0, id: "a"))
        assistance.checkPeriodicCadence()
        #expect(await settle(requests, at: 1))

        clock.now += 20
        assistance.handleCommittedSegment(line("The search page can wait until March.", track: "system-m", at: 2_000, id: "b"))
        #expect(await settle(requests, at: 2))
        assistance.stop()
    }

    @Test("Old lines go in steps, so requests keep the same beginning")
    func trimsInSteps() {
        let assistance = coordinator(Requests(), Clock(), key: "steps")
        for index in 0..<61 { assistance.handleCommittedSegment(line("ok", track: "system-m", at: Int64(index), id: "\(index)")) }
        #expect(assistance.transcript.count == 41)
        #expect(assistance.transcript.first?.id == "20")
        #expect(AssistanceCoordinator.windowStep % MeetingPrompts.groupSize == 0)
    }
}
