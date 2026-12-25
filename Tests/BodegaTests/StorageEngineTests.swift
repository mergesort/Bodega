@testable import Bodega
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import SQLite
import Testing

final class StorageEngineTests {
	private let directory = FileManager.Directory.temporary(appendingPath: "BodegaTests-\(UUID())")

	deinit {
		try? FileManager.default.removeItem(at: self.directory.url)
	}

	@Test(arguments: Engine.allCases)
	func singleWriteOverwritesOneRecord(_ engine: Engine) async throws {
		let storage = try self.makeStorage(for: engine)

		let key = CacheKey(verbatim: "first")
		let original = Data("original".utf8)
		let replacement = Data("replacement".utf8)

		let missing = try await storage.read(key: key)

		#expect(missing == nil)

		try await storage.write(original, key: key)
		let saved = try await storage.read(key: key)

		#expect(saved == original)

		try await storage.write(replacement, key: key)
		let updated = try await storage.read(key: key)

		#expect(updated == replacement)

		let count = try await storage.keyCount()

		#expect(count == 1)
	}

	@Test(arguments: Engine.allCases)
	func batchReadsPreserveKeyAndDataPairs(_ engine: Engine) async throws {
		let storage = try self.makeStorage(for: engine)

		let rows = self.rows(count: 4)
		let missing = CacheKey(verbatim: "missing")
		let subset = [rows[3], rows[1]]
		let keys = subset.map(\.key) + [missing]

		try await storage.write([])
		let emptyCount = try await storage.keyCount()

		#expect(emptyCount == 0)

		try await storage.write(rows)
		let count = try await storage.keyCount()

		#expect(count == rows.count)

		let allKeys = try await storage.allKeys()

		#expect(allKeys.map(\.value).sorted() == rows.map(\.key.value))

		let selected = try await storage.read(keys: keys)
		let selectedRecords = try await storage.readDataAndKeys(keys: keys)

		#expect(selected == subset.map(\.data))
		#expect(selectedRecords.map(\.key) == subset.map(\.key))

		let allData = try await storage.readAllData()

		#expect(self.sorted(allData) == self.sorted(rows.map(\.data)))

		self.expectRecords(selectedRecords, equalTo: subset)
		self.expectRecords(try await storage.readAllDataAndKeys(), equalTo: rows)

		let replacements = self.rows(count: rows.count, byteCount: 2)

		try await storage.write(replacements)
		let updatedCount = try await storage.keyCount()

		#expect(updatedCount == rows.count)

		self.expectRecords(try await storage.readAllDataAndKeys(), equalTo: replacements)
	}

	@Test(arguments: Engine.allCases)
	func batchQueriesReturnTheKeysTheyWereGiven(_ engine: Engine) async throws {
		let storage = try self.makeStorage(for: engine)
		let keys = [CacheKey("hashed"), CacheKey(url: URL(string: "https://redpanda.club")!), CacheKey(verbatim: "verbatim")]

		try await storage.write(keys.map({ (key: $0, data: Data($0.value.utf8)) }))
		let existing = try await storage.keysExist(keys + [CacheKey("missing")])
		let records = try await storage.readDataAndKeys(keys: keys)

		#expect(existing == keys)
		#expect(records.map(\.key) == keys)
	}

	@Test(arguments: Engine.allCases)
	func removalsLeaveUnrelatedRecordsIntact(_ engine: Engine) async throws {
		let storage = try self.makeStorage(for: engine)

		let rows = self.rows(count: 4)
		let key = rows[0].key
		let missing = CacheKey(verbatim: "missing")

		let exists = try await storage.keyExists(key)

		#expect(!exists)

		let initiallyPresent = try await storage.keysExist([key, missing])

		#expect(initiallyPresent.isEmpty)

		try await storage.write(rows)
		let existsAfterWrite = try await storage.keyExists(key)

		#expect(existsAfterWrite)

		let present = try await storage.keysExist([key, missing])

		#expect(present == [key])

		try await storage.remove(key: missing)
		self.expectRecords(try await storage.readAllDataAndKeys(), equalTo: rows)

		try await storage.remove(key: key)
		let existsAfterRemoval = try await storage.keyExists(key)

		#expect(!existsAfterRemoval)

		let removed = try await storage.read(key: key)

		#expect(removed == nil)

		try await storage.remove(keys: [rows[1].key, rows[2].key])
		self.expectRecords(try await storage.readAllDataAndKeys(), equalTo: [rows[3]])

		try await storage.removeAllData()
		let remaining = try await storage.readAllDataAndKeys()

		#expect(remaining.isEmpty)

		let emptyCount = try await storage.keyCount()

		#expect(emptyCount == 0)
	}

	@Test(arguments: Engine.allCases)
	func overwritesUpdateTimestamps(_ engine: Engine) async throws {
		let storage = try self.makeStorage(for: engine)

		let key = CacheKey(verbatim: "record")

		let initialCreation = try await storage.createdAt(key: key)

		#expect(initialCreation == nil)

		let initialUpdate = try await storage.updatedAt(key: key)

		#expect(initialUpdate == nil)

		try await storage.write(Data("original".utf8), key: key)
		let createdDate = try await storage.createdAt(key: key)
		let created = try #require(createdDate)
		let updatedDate = try await storage.updatedAt(key: key)
		let updated = try #require(updatedDate)

		// SQLite stores dates at millisecond precision.
		try await Task.sleep(nanoseconds: 10_000_000)
		try await storage.write(Data("replacement".utf8), key: key)
		let newCreationDate = try await storage.createdAt(key: key)
		let newCreation = try #require(newCreationDate)
		let newUpdateDate = try await storage.updatedAt(key: key)
		let newUpdate = try #require(newUpdateDate)

		#expect(newUpdate > updated)

		switch engine {
		case .disk: #expect(newCreation > created)
		case .sqlite: #expect(newCreation == created)
		}
	}

	@Test
	func sqliteCreationDatesBelongToEachRecord() async throws {
		let storage = try #require(SQLiteStorageEngine(directory: self.directory))
		let single = CacheKey(verbatim: "single")
		let batched = CacheKey(verbatim: "batched")

		// Creating the table must not decide when its records were created.
		try await Task.sleep(nanoseconds: 50_000_000)
		let firstWrite = Date()
		try await storage.write(Data("original".utf8), key: single)
		try await storage.write([(key: batched, data: Data("original".utf8))])

		let singleDate = try #require(try await storage.createdAt(key: single))
		let batchedDate = try #require(try await storage.createdAt(key: batched))

		// SQLite stores dates at millisecond precision.
		#expect(singleDate.timeIntervalSince(firstWrite) > -0.002)
		#expect(batchedDate.timeIntervalSince(firstWrite) > -0.002)

		try await Task.sleep(nanoseconds: 10_000_000)
		try await storage.write([single, batched].map({ (key: $0, data: Data("replacement".utf8)) }))

		let singleDateAfterOverwriting = try await storage.createdAt(key: single)
		let batchedDateAfterOverwriting = try await storage.createdAt(key: batched)

		#expect(singleDateAfterOverwriting == singleDate)
		#expect(batchedDateAfterOverwriting == batchedDate)
	}

	@Test
	func sqliteReadsBatchesInTheOrderTheyWereWritten() async throws {
		let storage = try #require(SQLiteStorageEngine(directory: self.directory))
		let rows = self.rows(count: 3)

		try await storage.write(rows)
		try await storage.write(rows[0].data, key: rows[0].key)
		let updated = try await storage.readAllDataAndKeys()

		#expect(updated.map(\.key) == rows.map(\.key))

		// Boutique relies on this to restore a store that was replaced with reordered items.
		try await storage.write(rows.reversed())
		let reordered = try await storage.readAllDataAndKeys()

		#expect(reordered.map(\.key) == rows.map(\.key).reversed())
	}

	@Test
	func sqliteBatchWritesSaveEverythingOrNothing() async throws {
		let storage = try #require(SQLiteStorageEngine(directory: self.directory))
		let rows = self.rows(count: 3)

		let connection = try Connection(self.directory.url.appendingPathComponent("data.sqlite3").path)
		try connection.execute("""
		CREATE TRIGGER rejectLastRecord BEFORE INSERT ON data WHEN NEW.key = 'key-2'
		BEGIN SELECT RAISE(ABORT, 'rejected'); END
		""")

		await #expect(throws: (any Error).self) {
			try await storage.write(rows)
		}

		let count = try await storage.keyCount()

		#expect(count == 0)

		try await storage.write([rows[0], rows[1]])
		let records = try await storage.readAllDataAndKeys()

		#expect(records.map(\.key) == [rows[0].key, rows[1].key])
	}

	@Test
	func sqliteBatchRemovalsRemoveEverythingOrNothing() async throws {
		let storage = try self.makeStorage(for: .sqlite)
		let rows = self.rows(count: 3)

		try await storage.write(rows)
		let connection = try Connection(self.directory.url.appendingPathComponent("data.sqlite3").path)
		try connection.execute("""
		CREATE TRIGGER keepLastRecord BEFORE DELETE ON data WHEN OLD.key = 'key-2'
		BEGIN SELECT RAISE(ABORT, 'rejected'); END
		""")

		await #expect(throws: (any Error).self) {
			try await storage.remove(keys: rows.map(\.key))
		}

		self.expectRecords(try await storage.readAllDataAndKeys(), equalTo: rows)
	}

	@Test
	func clearingSQLiteReclaimsSpace() async throws {
		let database = self.directory.url.appendingPathComponent("data.sqlite3")

		let storage = try #require(SQLiteStorageEngine(directory: self.directory))

		try await storage.write(self.rows(count: 100, byteCount: 4_096))
		let filledSize = try self.fileSize(at: database)

		try await storage.removeAllData()
		let clearedSize = try self.fileSize(at: database)

		#expect(clearedSize < filledSize)
	}

	@Test
	func diskExposesLastAccessDate() async throws {
		let storage = DiskStorageEngine(directory: self.directory)
		let key = CacheKey(verbatim: "record")
		let file = self.directory.url.appendingPathComponent(key.value)
		let bytes = Data("saved".utf8)

		let missing = try await storage.lastAccessed(key: key)

		#expect(missing == nil)

		try await storage.write(bytes, key: key)

		let knownAccessTime = Date(timeIntervalSince1970: 1_000_000_000)
		let times = [
			timeval(tv_sec: Int(knownAccessTime.timeIntervalSince1970), tv_usec: 0),
			timeval(tv_sec: Int(Date().timeIntervalSince1970), tv_usec: 0)
		]

		try file.withUnsafeFileSystemRepresentation { path in
			guard let path else { throw CocoaError(.fileWriteInvalidFileName) }

			if utimes(path, times) != 0 {
				throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
			}
		}

		let initialAccess = try await storage.lastAccessed(key: key)

		#expect(initialAccess == knownAccessTime)

		let accessAfterQuery = try URL(fileURLWithPath: file.path)
			.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate

		#expect(accessAfterQuery == knownAccessTime)

		let saved = try await storage.read(key: key)

		#expect(saved == bytes)

		let filesystemDate = try URL(fileURLWithPath: file.path)
			.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate
		let afterRead = try await storage.lastAccessed(key: key)

		#expect(afterRead != nil)
		#expect(afterRead == filesystemDate)

		let repeatedAccess = try await storage.lastAccessed(key: key)

		#expect(repeatedAccess == afterRead)
	}
}

// MARK: StorageEngineTests.Engine

extension StorageEngineTests {
	enum Engine: CaseIterable, Sendable {
		case disk
		case sqlite
	}
}

// MARK: Private

private extension StorageEngineTests {
	typealias Record = (key: CacheKey, data: Data)

	func makeStorage(for engine: Engine) throws -> any StorageEngine {
		switch engine {
		case .disk: DiskStorageEngine(directory: self.directory)
		case .sqlite: try #require(SQLiteStorageEngine(directory: self.directory))
		}
	}

	func rows(count: Int, byteCount: Int = 1) -> [Record] {
		(0..<count).map({ index in
			(key: CacheKey(verbatim: "key-\(index)"), data: Data(repeating: UInt8(index), count: byteCount))
		})
	}

	func sorted(_ values: [Data]) -> [Data] {
		values.sorted(by: { $0.lexicographicallyPrecedes($1) })
	}

	func fileSize(at url: URL) throws -> Int64 {
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)

		return try #require(attributes[.size] as? NSNumber).int64Value
	}

	func expectRecords(_ actual: [Record], equalTo expected: [Record], location: SourceLocation = #_sourceLocation) {
		let actual = actual.sorted(by: { $0.key.value < $1.key.value })
		let expected = expected.sorted(by: { $0.key.value < $1.key.value })

		#expect(actual.map(\.key) == expected.map(\.key), sourceLocation: location)
		#expect(actual.map(\.data) == expected.map(\.data), sourceLocation: location)
	}
}
