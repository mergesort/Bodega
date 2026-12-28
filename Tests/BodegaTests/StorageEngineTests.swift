@testable import Bodega
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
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

		if engine == .disk {
			#expect(selected == subset.map(\.data))
			#expect(selectedRecords.map(\.key) == subset.map(\.key))
		}

		#expect(self.sorted(selected) == self.sorted(subset.map(\.data)))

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
	func diskBatchesPreserveKeysWithEmbeddedNulls() async throws {
		let storage = try self.makeStorage(for: .disk)
		let stored = CacheKey("identifier\0stored")
		let samePrefix = CacheKey("identifier\0other")
		let value = Data("value".utf8)

		try await storage.write(value, key: stored)

		#expect(try await storage.keyExists(samePrefix) == false)
		#expect(try await storage.read(keys: [samePrefix, stored]) == [value])

		try await storage.remove(keys: [stored])

		#expect(try await storage.keyExists(stored) == false)
	}

	@Test
	func sqliteBatchReadsReturnEachMatchingRowOnce() async throws {
		let storage = try #require(SQLiteStorageEngine(directory: self.directory))
		let first = CacheKey("a")
		let second = CacheKey("b")
		let keys = [second, first, second]

		try await storage.write([(first, Data([1])), (second, Data([2]))])
		let values = try await storage.read(keys: keys)

		#expect(self.sorted(values) == [Data([1]), Data([2])])
	}

	@Test(arguments: [CacheKey("a\0b"), CacheKey(verbatim: "a\0b")])
	func sqliteRejectsEmbeddedNullsWithoutChangingRows(_ invalid: CacheKey) async throws {
		let prefix = CacheKey("a")
		let other = CacheKey("other")
		let keys = [other, invalid]
		let prefixData = Data("1".utf8)
		let otherData = Data("2".utf8)

		let storage = try #require(SQLiteStorageEngine(directory: self.directory))
		let engine: any StorageEngine = storage
		let objects = ObjectStorage<Int>(storage: storage)
		let error = SQLiteStorageEngine.KeyError.embeddedNUL

		try await storage.write([(prefix, prefixData), (other, otherData)])

		#expect(try await objects.objectsAndKeys(keys: [other]).map(\.object) == [2])
		#expect(try await objects.objectsAndKeys(keys: keys).isEmpty)
		#expect(try await storage.read(key: invalid) == nil)
		#expect(try await storage.read(keys: keys).isEmpty)
		#expect(try await storage.readDataAndKeys(keys: keys).isEmpty)
		#expect(try await storage.keyExists(invalid) == false)
		#expect(try await storage.keysExist(keys).isEmpty)
		#expect(try await storage.createdAt(key: invalid) == nil)
		#expect(try await storage.updatedAt(key: invalid) == nil)

		await #expect(throws: error) { try await storage.write(Data([3]), key: invalid) }
		await #expect(throws: error) { try await storage.write([(other, Data([3])), (invalid, Data([4]))]) }

		await #expect(throws: error) { try await storage.remove(key: invalid) }
		await #expect(throws: error) { try await storage.remove(keys: keys) }
		await #expect(throws: error) { try await engine.remove(keys: keys) }
		await #expect(throws: error) { try await objects.removeObject(forKeys: keys) }

		let reopened = try #require(SQLiteStorageEngine(directory: self.directory))

		#expect(try await reopened.read(key: prefix) == prefixData)
		#expect(try await reopened.read(key: other) == otherData)
		#expect(try await reopened.keyCount() == 2)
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
