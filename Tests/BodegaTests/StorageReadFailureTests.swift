@testable import Bodega
import Foundation
import SQLite
import SQLite3
import Testing

struct StorageReadFailureTests {
	@Test
	func sqliteMissingValuesDifferFromQueryFailures() async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "SQLiteReadFailures-\(UUID())")

		defer {
			try? FileManager.default.removeItem(at: directory.url)
		}

		let storage = try #require(SQLiteStorageEngine(directory: directory))

		let key = CacheKey(verbatim: "saved")

		try await self.expectMissingValues(in: storage, key: key)

		let object = TestObject(value: "saved")

		let bytes = try JSONEncoder().encode(object)
		try await storage.write(bytes, key: key)

		let saved = try await storage.read(key: key)

		#expect(saved == bytes)

		let objects = ObjectStorage<TestObject>(storage: storage)

		let savedObject = try await objects.object(forKey: key)

		#expect(savedObject == object)

		let connection = try Connection(directory.url.appendingPathComponent("data.sqlite3").path)
		try connection.run("DROP TABLE data")

		await self.expectQueriesToFail(in: storage, key: key)
		await #expect(throws: (any Error).self) {
			try await objects.object(forKey: key)
		}

		await #expect(throws: (any Error).self) {
			try await objects.allObjects()
		}

		await #expect(throws: (any Error).self) {
			try await objects.allObjectsAndKeys()
		}
	}

	@Test
	func sqliteFullReadsExceedTheSQLParameterLimit() async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "SQLiteFullReads-\(UUID())")

		defer {
			try? FileManager.default.removeItem(at: directory.url)
		}

		let engine = try #require(SQLiteStorageEngine(directory: directory))
		let connection = try Connection(directory.url.appendingPathComponent("data.sqlite3").path)

		let rowCount = Int(sqlite3_limit(connection.handle, SQLITE_LIMIT_VARIABLE_NUMBER, -1)) + 1

		let insert = try connection.prepare("INSERT INTO data (key, value) VALUES (?, ?)")

		try connection.transaction(block: {
			for index in 0..<rowCount {
				try insert.run(String(index), Blob(bytes: Array(String(index).utf8)))
			}
		})

		// Exercise both concrete and protocol dispatch: an async default must not
		// replace the full-table query with an IN clause containing every key.
		let concreteRecords = try await engine.readAllDataAndKeys()

		let storage: any StorageEngine = engine

		let values = try await storage.readAllData()
		let records = try await storage.readAllDataAndKeys()

		let objects = ObjectStorage<Int>(storage: engine)

		let allObjects = try await objects.allObjects()
		let keyedObjects = try await objects.allObjectsAndKeys()

		#expect(concreteRecords.count == rowCount)
		#expect(values.count == rowCount)
		#expect(records.count == rowCount)
		#expect(Set(allObjects) == Set(0..<rowCount))
		#expect(Set(keyedObjects.map(\.object)) == Set(0..<rowCount))
	}

	@Test
	func diskMissingDirectoryDiffersFromInvalidStoragePath() async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "DiskReadFailures-\(UUID())")

		defer {
			try? FileManager.default.removeItem(at: directory.url)
		}

		let storage = DiskStorageEngine(directory: directory)
		let key = CacheKey(verbatim: "saved")

		try await self.expectMissingValues(in: storage, key: key)
		let missingAccessDate = try await storage.lastAccessed(key: key)

		#expect(missingAccessDate == nil)

		let bytes = Data("A file cannot serve as the storage directory.".utf8)

		try bytes.write(to: directory.url)

		await self.expectQueriesToFail(in: storage, key: key)
		await #expect(throws: (any Error).self) {
			try await storage.lastAccessed(key: key)
		}

		let contents = try Data(contentsOf: directory.url)

		#expect(contents == bytes)
	}

	@Test(arguments: [".dat.nosync51C.3dT7Wv", ".DS_Store"])
	func diskIgnoresFilesLeftByTheSystem(_ filename: String) async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "DiskSystemFiles-\(UUID())")

		defer {
			try? FileManager.default.removeItem(at: directory.url)
		}

		let engine = DiskStorageEngine(directory: directory)
		let storage = ObjectStorage<TestObject>(storage: engine)
		let key = CacheKey(verbatim: ".saved")
		let object = TestObject(value: "saved")

		try await storage.store(object, forKey: key)
		try Data("{\"val".utf8).write(to: directory.url.appendingPathComponent(filename))

		let keys = try await engine.allKeys()
		let count = try await engine.keyCount()
		let objects = try await storage.allObjects()

		#expect(keys == [key])
		#expect(count == 1)
		#expect(objects == [object])
	}

	@Test
	func diskCollectionReadPropagatesAnIndividualReadFailure() async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "DiskItemReadFailures-\(UUID())")

		defer {
			try? FileManager.default.removeItem(at: directory.url)
		}

		let storage = DiskStorageEngine(directory: directory)
		let goodKey = CacheKey(verbatim: "good")
		let badKey = CacheKey(verbatim: "bad")
		let bytes = Data("Keep the valid item.".utf8)

		try await storage.write(bytes, key: goodKey)
		try FileManager.default.createDirectory(
			at: directory.url.appendingPathComponent(badKey.value),
			withIntermediateDirectories: false
		)

		await #expect(throws: (any Error).self) {
			try await storage.read(key: badKey)
		}

		// Disk uses StorageEngine's default read(keys:), which must not return a partial array.
		await #expect(throws: (any Error).self) {
			try await storage.read(keys: [goodKey, badKey])
		}

		await #expect(throws: (any Error).self) {
			try await storage.readDataAndKeys(keys: [goodKey, badKey])
		}

		let saved = try await storage.read(key: goodKey)

		#expect(saved == bytes)
	}

	@Test
	func objectStoragePropagatesCorruptJSONInsteadOfMissingOrPartialObjects() async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "ObjectReadFailures-\(UUID())")

		defer {
			try? FileManager.default.removeItem(at: directory.url)
		}

		let engine = DiskStorageEngine(directory: directory)
		let storage = ObjectStorage<TestObject>(storage: engine)
		let goodKey = CacheKey(verbatim: "good")
		let badKey = CacheKey(verbatim: "bad")
		let object = TestObject(value: "Keep this object")

		try await storage.store(object, forKey: goodKey)
		let missing = try await storage.object(forKey: badKey)

		#expect(missing == nil)

		let corruptBytes = Data("invalid JSON".utf8)

		try await engine.write(corruptBytes, key: badKey)

		await #expect(throws: DecodingError.self) {
			try await storage.object(forKey: badKey)
		}

		await #expect(throws: DecodingError.self) {
			try await storage.objects(forKeys: [goodKey, badKey])
		}

		await #expect(throws: DecodingError.self) {
			try await storage.objectsAndKeys(keys: [goodKey, badKey])
		}

		await #expect(throws: DecodingError.self) {
			try await storage.allObjects()
		}

		await #expect(throws: DecodingError.self) {
			try await storage.allObjectsAndKeys()
		}

		let savedBytes = try await engine.read(key: badKey)

		#expect(savedBytes == corruptBytes)

		try await engine.remove(key: badKey)

		let recovered = try await storage.allObjects()

		#expect(recovered == [object])
	}
}

// MARK: Private

private extension StorageReadFailureTests {
	func expectMissingValues(in storage: any StorageEngine, key: CacheKey) async throws {
		let data = try await storage.read(key: key)
		let values = try await storage.read(keys: [key])
		let keyedValues = try await storage.readDataAndKeys(keys: [key])
		let allData = try await storage.readAllData()
		let allKeyedData = try await storage.readAllDataAndKeys()
		let exists = try await storage.keyExists(key)
		let existingKeys = try await storage.keysExist([key])
		let count = try await storage.keyCount()
		let keys = try await storage.allKeys()
		let createdAt = try await storage.createdAt(key: key)
		let updatedAt = try await storage.updatedAt(key: key)

		#expect(data == nil)
		#expect(values.isEmpty)
		#expect(keyedValues.isEmpty)
		#expect(allData.isEmpty)
		#expect(allKeyedData.isEmpty)
		#expect(!exists)
		#expect(existingKeys.isEmpty)
		#expect(count == 0)
		#expect(keys.isEmpty)
		#expect(createdAt == nil)
		#expect(updatedAt == nil)
	}

	func expectQueriesToFail(in storage: any StorageEngine, key: CacheKey) async {
		await #expect(throws: (any Error).self) {
			try await storage.read(key: key)
		}

		await #expect(throws: (any Error).self) {
			try await storage.read(keys: [key])
		}

		await #expect(throws: (any Error).self) {
			try await storage.readDataAndKeys(keys: [key])
		}

		await #expect(throws: (any Error).self) {
			try await storage.readAllData()
		}

		await #expect(throws: (any Error).self) {
			try await storage.readAllDataAndKeys()
		}

		await #expect(throws: (any Error).self) {
			try await storage.keyExists(key)
		}

		await #expect(throws: (any Error).self) {
			try await storage.keysExist([key])
		}

		await #expect(throws: (any Error).self) {
			try await storage.keyCount()
		}

		await #expect(throws: (any Error).self) {
			try await storage.allKeys()
		}

		await #expect(throws: (any Error).self) {
			try await storage.createdAt(key: key)
		}

		await #expect(throws: (any Error).self) {
			try await storage.updatedAt(key: key)
		}
	}
}

// MARK: StorageReadFailureTests.TestObject

private extension StorageReadFailureTests {
	struct TestObject: Codable, Equatable {
		let value: String
	}
}
