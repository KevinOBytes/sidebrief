import Testing
import Foundation
import CryptoKit
import AVFoundation
@testable import SidebriefCore

@Suite("Audio Engine & Encryption Tests")
struct AudioEngineTests {

    @Test("Keychain Key Creation and Retrieval")
    func testKeychainKey() throws {
        let meetingId = "test-meeting-\(UUID().uuidString)"
        let manager = AudioKeychainManager.shared

        let key1 = try manager.getOrCreateKey(for: meetingId)
        let key2 = try manager.getOrCreateKey(for: meetingId)

        // Same meeting ID must yield the exact same symmetric key
        let data1 = key1.withUnsafeBytes { Data($0) }
        let data2 = key2.withUnsafeBytes { Data($0) }
        #expect(data1 == data2)

        manager.deleteKey(for: meetingId)
    }

    @Test("Encrypted Chunk Writing and Decryption Roundtrip")
    func testEncryptedChunkWriter() async throws {
        let meetingId = "test-meeting-\(UUID().uuidString)"
        let trackId = "track-mic-1"
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        let writer = try EncryptedChunkWriter(
            meetingId: meetingId,
            trackId: trackId,
            journalDirectory: tempDir,
            sampleRate: 48000.0,
            channelCount: 1,
            chunkDurationSeconds: 1.0 // 1 sec chunks for quick test = 48,000 samples
        )

        // Generate 1 second of 48kHz 16-bit PCM audio (48,000 samples = 96,000 bytes)
        var testPCM = Data(count: 96000)
        testPCM.withUnsafeMutableBytes { ptr in
            let samples = ptr.bindMemory(to: Int16.self).baseAddress!
            for i in 0..<48000 {
                // 440Hz sine wave tone
                let t = Double(i) / 48000.0
                samples[i] = Int16(sin(2.0 * .pi * 440.0 * t) * 16000.0)
            }
        }

        let chunk = try await writer.append(testPCM).first
        #expect(chunk != nil)
        guard let chunk = chunk else { return }

        #expect(chunk.sequenceNumber == 0)
        #expect(chunk.sampleCount == 48000)
        #expect(FileManager.default.fileExists(atPath: chunk.localEncryptedFilePath))

        // Decrypt the chunk and verify contents
        let key = try AudioKeychainManager.shared.getOrCreateKey(for: meetingId)
        let decryptedWav = try EncryptedChunkWriter.decryptChunk(chunk: chunk, key: key)

        // Decrypted WAV should be 44-byte header + 96,000 bytes PCM = 96,044 bytes
        #expect(decryptedWav.count == 96044)

        // Verify RIFF header
        let riffHeader = String(data: decryptedWav.prefix(4), encoding: .ascii)
        #expect(riffHeader == "RIFF")

        let waveHeader = String(data: decryptedWav.subdata(in: 8..<12), encoding: .ascii)
        #expect(waveHeader == "WAVE")

        // Verify PCM payload matches original
        let payload = decryptedWav.suffix(from: 44)
        #expect(payload == testPCM)

        // Cleanup
        try? FileManager.default.removeItem(at: tempDir)
        AudioKeychainManager.shared.deleteKey(for: meetingId)
    }

    @Test("Audio Metering Accuracy")
    func testAudioMetering() {
        // Test silence: all zeros
        let silenceData = Data(count: 1000)
        let silenceMeter = AudioCaptureService.computeMeterFromPCM16(data: silenceData)
        #expect(silenceMeter.linearLevel == 0.0)
        #expect(silenceMeter.peakPower <= -60.0)

        // Test high amplitude: full scale square wave
        var loudData = Data(count: 2000)
        loudData.withUnsafeMutableBytes { ptr in
            let samples = ptr.bindMemory(to: Int16.self).baseAddress!
            for i in 0..<1000 {
                samples[i] = (i % 2 == 0) ? 30000 : -30000
            }
        }
        let loudMeter = AudioCaptureService.computeMeterFromPCM16(data: loudData)
        #expect(loudMeter.linearLevel > 0.8)
        #expect(loudMeter.peakPower > -5.0)
    }

    @Test("Crash Recovery and Sequence Gap Detection")
    func testCrashRecovery() async throws {
        let meetingId = "test-recovery-\(UUID().uuidString)"
        let trackId = "track-sys-1"
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        let writer = try EncryptedChunkWriter(
            meetingId: meetingId,
            trackId: trackId,
            journalDirectory: tempDir.appendingPathComponent("Sidebrief/Journal/\(meetingId)/\(trackId)", isDirectory: true),
            sampleRate: 48000.0,
            channelCount: 1,
            chunkDurationSeconds: 0.5
        )

        // Write 3 chunks
        let pcm = Data(count: 48000) // 0.5s = 24000 samples = 48000 bytes
        _ = try await writer.append(pcm)
        _ = try await writer.append(pcm)
        let chunk2 = try await writer.append(pcm).first
        #expect(chunk2?.sequenceNumber == 2)

        // Now simulate deleting chunk 1 to create an artificial gap on disk
        let chunks = await writer.getFinalizedChunks()
        #expect(chunks.count == 3)
        try FileManager.default.removeItem(atPath: chunks[1].localEncryptedFilePath)

        // Run recovery
        let (recovered, gaps) = try EncryptedChunkWriter.recoverChunks(
            in: tempDir.appendingPathComponent("Sidebrief/Journal/\(meetingId)/\(trackId)")
        )

        #expect(recovered.count == 2)
        #expect(gaps.contains(1))

        // Cleanup
        try? FileManager.default.removeItem(at: tempDir)
        AudioKeychainManager.shared.deleteKey(for: meetingId)
    }

    @Test("Batch Renaming and Speaker Profile Voiceprint Storage Roundtrip")
    func testSpeakerProfileVoiceprintAndBatchRename() {
        let store = LocalDatabaseStore.shared
        let spaceId = "test-space-\(UUID().uuidString)"
        let profileId = "prof-\(UUID().uuidString)"

        let sampleVoiceprint = Voiceprint(
            meanPitchHz: 135.5,
            pitchConfidence: 0.85,
            spectralCentroidHz: 1250.0,
            subBandEnergies: [0.3, 0.25, 0.2, 0.15, 0.1],
            zeroCrossingRate: 0.08,
            sampleDurationSeconds: 1.0,
            estimatedGender: "Male"
        )
        let sampleWav = WhisperTranscriptionAdapter.createWavData(fromPCM16: Data(count: 1000), sampleRate: 16000, channels: 1)

        let profile = SpeakerProfile(
            id: profileId,
            spaceId: spaceId,
            name: "Dr. Gregory House",
            roleOrTitle: "Head of Diagnostic Medicine",
            organization: "Princeton-Plainsboro",
            notesOrContext: "Speaks with a dry tone",
            aliases: ["House", "Greg"],
            voiceprint: sampleVoiceprint,
            genderEstimate: "Male",
            voiceSampleWavData: sampleWav
        )

        store.saveSpeakerProfile(profile)

        // Fetch back and verify round-trip
        let fetched = store.getSpeakerProfiles(spaceId: spaceId)
        let found = fetched.first { $0.id == profileId }
        #expect(found != nil)
        #expect(found?.name == "Dr. Gregory House")
        #expect(found?.genderEstimate == "Male")
        #expect(found?.voiceprint?.meanPitchHz == 135.5)
        #expect(found?.voiceSampleWavData?.count == sampleWav.count)

        // Clean up
        store.deleteSpeakerProfile(id: profileId)
    }

    @Test("Batch Speaker Renaming in Transcripts and Unique Speakers Query")
    func testTranscriptBatchRenaming() {
        let store = LocalDatabaseStore.shared
        let meetingId = "meet-batch-\(UUID().uuidString)"
        let spaceId = "space-batch-\(UUID().uuidString)"

        let meeting = Meeting(
            id: meetingId,
            spaceId: spaceId,
            title: "Batch Rename Test Meeting",
            state: .completed
        )
        store.saveMeeting(meeting)

        let seg1 = TranscriptSegment(
            id: UUID().uuidString,
            meetingId: meetingId,
            trackId: "track-mic",
            providerSegmentId: "prov-1",
            speakerLabel: "Speaker 1 (Male)",
            text: "Hello everyone, let us begin.",
            startOffsetMs: 0,
            endOffsetMs: 2500
        )
        let seg2 = TranscriptSegment(
            id: UUID().uuidString,
            meetingId: meetingId,
            trackId: "track-sys",
            providerSegmentId: "prov-2",
            speakerLabel: "Speaker 2 (Female)",
            text: "I am ready with the presentation.",
            startOffsetMs: 2600,
            endOffsetMs: 5000
        )
        let seg3 = TranscriptSegment(
            id: UUID().uuidString,
            meetingId: meetingId,
            trackId: "track-mic",
            providerSegmentId: "prov-3",
            speakerLabel: "Speaker 1 (Male)",
            text: "Great, please share your screen.",
            startOffsetMs: 5100,
            endOffsetMs: 7000
        )

        store.saveTranscriptSegments([seg1, seg2, seg3])

        let unique = store.getUniqueSpeakersInMeeting(meetingId: meetingId)
        #expect(unique.contains("Speaker 1 (Male)"))
        #expect(unique.contains("Speaker 2 (Female)"))
        #expect(unique.count == 2)

        // Perform batch renaming
        store.batchRenameSpeakersInTranscript(meetingId: meetingId, renames: [
            "Speaker 1 (Male)": "Alex Vance",
            "Speaker 2 (Female)": "Elena Rostova"
        ])

        // Verify segments updated
        let updatedSegments = store.getTranscriptSegments(meetingId: meetingId)
        let alexSegs = updatedSegments.filter { $0.speakerLabel == "Alex Vance" }
        let elenaSegs = updatedSegments.filter { $0.speakerLabel == "Elena Rostova" }
        #expect(alexSegs.count == 2)
        #expect(elenaSegs.count == 1)

        let updatedUnique = store.getUniqueSpeakersInMeeting(meetingId: meetingId)
        #expect(updatedUnique.contains("Alex Vance"))
        #expect(updatedUnique.contains("Elena Rostova"))
        #expect(!updatedUnique.contains("Speaker 1 (Male)"))
    }

}

@Suite("Recording clock and voice comparison")
struct RecordingClockTests {
    @Test("Paused time is left out, and audio never starts before the recording resumed")
    func pausedTime() {
        let start = ContinuousClock.now
        var clock = RecordingClock(startedAt: start)
        clock.setPaused(true, at: start + .seconds(10))
        #expect(clock.isPaused)
        #expect(clock.elapsedMs(at: start + .seconds(25)) == 10_000)
        clock.setPaused(false, at: start + .seconds(40))
        #expect(!clock.isPaused)
        #expect(clock.elapsedMs(at: start + .seconds(45)) == 15_000)
        #expect(clock.startMs(ofAudioEndingAt: start + .seconds(40) + .milliseconds(50), lengthMs: 100) == 10_000)
        #expect(clock.startMs(ofAudioEndingAt: start + .seconds(45), lengthMs: 100) == 14_900)
    }

}

private enum PCM16Fixture {
    /// A steady tone with overtones, which is enough for the voice comparison.
    static func voice(pitch: Double, seconds: Double, rate: Double) -> Data {
        let samples = (0..<Int(seconds * rate)).map { index -> Int16 in
            let time = Double(index) / rate
            let wave = (1...8).reduce(0.0) { $0 + sin(2 * .pi * pitch * Double($1) * time) / Double($1) }
            return Int16(wave * 6_000)
        }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
