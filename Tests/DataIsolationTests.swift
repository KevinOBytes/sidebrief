import Testing
import Foundation
@testable import SidebriefCore

@Suite("Data Isolation Tests")
struct DataIsolationTests {
    @Test("Tests never open the person's real Sidebrief data")
    func testsUseTemporaryData() throws {
        let support = try #require(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        )

        #expect(AppDataLocation.isLive == false)
        #expect(!AppDataLocation.directory.path.hasPrefix(support.path))
        #expect(AppDataLocation.directory == AppDataLocation.directory)
        #expect(FullAudioRecordingStore.shared.recordingsDirectory.path.hasPrefix(AppDataLocation.directory.path))
        #expect(AppDataLocation.secretStorage(service: "test") is InMemorySecretStorage)

        _ = LocalDatabaseStore.shared
        let database = AppDataLocation.directory.appendingPathComponent("sidebrief_local.sqlite")
        #expect(FileManager.default.fileExists(atPath: database.path))
    }
}
