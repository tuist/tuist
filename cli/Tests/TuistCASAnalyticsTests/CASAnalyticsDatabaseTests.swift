import CASAnalyticsDatabase
import FileSystem
import FileSystemTesting
import Foundation
import Testing
import TuistEnvironment
import TuistTesting
@testable import TuistCASAnalytics

struct CASAnalyticsDatabaseTests {
    @Test
    func database_path_is_shared_with_the_proxy_when_client_state_is_overridden() {
        let proxy = Environment(variables: [:])
        let client = Environment(variables: ["TUIST_XDG_STATE_HOME": "/isolated-client-state"])
        let expected = proxy.casProxySocketPath().parentDirectory.appending(component: CASAnalyticsDatabase.databaseName)
        #expect(client.stateDirectory != proxy.stateDirectory)
        Environment.$current.withValue(client) {
            #expect(CASAnalyticsDatabase.path == expected)
        }
    }

    @Test(.inTemporaryDirectory)
    func snapshot_includes_committed_wal_rows_while_another_reader_keeps_its_snapshot() throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let source = directory.appending(component: "source.db")
        let destination = directory.appending(component: "snapshot.db")
        let writer = try Connection(source.pathString)
        try writer.execute("PRAGMA journal_mode=WAL; CREATE TABLE samples (value INTEGER); INSERT INTO samples VALUES (1)")
        let reader = try Connection(source.pathString, readonly: true)
        try reader.execute("BEGIN")
        #expect(try reader.scalar("SELECT count(*) FROM samples") as? Int64 == 1)
        try writer.execute("INSERT INTO samples VALUES (2)")

        try CASAnalyticsDatabase.snapshot(from: source, to: destination)

        let snapshot = try Connection(destination.pathString, readonly: true)
        #expect(try snapshot.scalar("SELECT count(*) FROM samples") as? Int64 == 2)
        #expect(try reader.scalar("SELECT count(*) FROM samples") as? Int64 == 1)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func open_creates_database() async throws {
        let database = try CASAnalyticsDatabase()
        try await database.migrate()

        database.storeNode(key: "test-node", checksum: "abc123")
        let checksum = try await database.node(for: "test-node")
        #expect(checksum == "abc123")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func storeCASOutput_and_retrieve() async throws {
        let database = try CASAnalyticsDatabase()
        try await database.migrate()

        database.storeCASOutput(
            key: "test-key",
            size: 1024,
            duration: 5.0,
            compressedSize: 512,
            transferDuration: 3.0,
            codecDuration: 1.5
        )
        let output = try await database.casOutput(for: "test-key")
        #expect(output?.size == 1024)
        #expect(output?.duration == 5.0)
        #expect(output?.compressedSize == 512)
        #expect(output?.transferDuration == 3.0)
        #expect(output?.codecDuration == 1.5)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func storeKeyValueMetadata_and_retrieve() async throws {
        let database = try CASAnalyticsDatabase()
        try await database.migrate()

        database.storeKeyValueMetadata(key: "cache-key", operationType: "read", duration: 3.5)
        let metadata = try await database.keyValueMetadata(for: "cache-key", operationType: "read")
        #expect(metadata?.duration == 3.5)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func removeOldEntries() async throws {
        let database = try CASAnalyticsDatabase()
        try await database.migrate()

        database.storeNode(key: "old-node", checksum: "old")
        try await database.removeOldEntries(olderThan: Date().addingTimeInterval(1))

        let checksum = try await database.node(for: "old-node")
        #expect(checksum == nil)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func buffered_writes_survive_threshold_flushes_and_reads() async throws {
        let database = try CASAnalyticsDatabase()
        try await database.migrate()

        // Crosses the buffered writer's flush threshold several times: rows
        // must land through both threshold-triggered batch flushes and the
        // read-triggered flush.
        for index in 0 ..< 300 {
            database.storeCASOutput(
                key: "key-\(index)",
                size: index,
                duration: 1.0,
                compressedSize: index / 2,
                transferDuration: 0.5,
                codecDuration: 0.1
            )
        }

        #expect(try await database.casOutput(for: "key-0")?.size == 0)
        #expect(try await database.casOutput(for: "key-150")?.size == 150)
        #expect(try await database.casOutput(for: "key-299")?.size == 299)
    }
}
