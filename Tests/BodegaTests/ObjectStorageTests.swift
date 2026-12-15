@testable import Bodega
import XCTest

class ObjectStorageTests: XCTestCase {
	fileprivate var storage: ObjectStorage<CodableObject>!

	// XCTest runs the shared suite directly as well as through each engine-specific subclass.
	override func setUp() async throws {
		let diskStorageEngine = DiskStorageEngine(directory: .temporary(appendingPath: "FileSystemTests"))

		let sqliteStorageEngine = try XCTUnwrap(SQLiteStorageEngine(directory: .temporary(appendingPath: "SQLiteTests")))

		let engines: [any StorageEngine] = [diskStorageEngine, sqliteStorageEngine]

		let engine = try XCTUnwrap(engines.randomElement())

		self.storage = ObjectStorage(storage: engine)

		try await self.storage.removeAllObjects()
	}

	func testWritingObjectSucceeds() async throws {
		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let readObject = try await self.storage.object(forKey: Self.testCacheKey)

		XCTAssertEqual(readObject, Self.testObject)

		let updatedTestObject = CodableObject(value: "updated-value")

		try await self.storage.store(updatedTestObject, forKey: Self.testCacheKey)
		let updatedObject = try await self.storage.object(forKey: Self.testCacheKey)

		XCTAssertNotEqual(readObject, updatedObject)
	}

	func testWritingObjectsAndKeysSucceeds() async throws {
		try await self.storage.store(Self.storedKeysAndObjects)

		let objectCount = try await self.storage.keyCount()

		XCTAssertEqual(objectCount, 4)

		let readKeysAndObjects = try await self.storage.allObjectsAndKeys()
			.sorted(by: { $0.object.value < $1.object.value })

		XCTAssertEqual(Self.storedKeysAndObjects.map(\.key), readKeysAndObjects.map(\.key))
		XCTAssertEqual(Self.storedKeysAndObjects.map(\.object), readKeysAndObjects.map(\.object))
	}

	func testReadingObjectSucceeds() async throws {
		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let readObject = try await self.storage.object(forKey: Self.testCacheKey)

		XCTAssertEqual(readObject, Self.testObject)
	}

	func testReadingArrayOfObjectsSucceeds() async throws {
		try await self.writeObjectsToDisk(count: 10)
		let keyCount = try await self.storage.keyCount()

		XCTAssertEqual(keyCount, 10)

		let objects = try await self.storage.objects(forKeys: [CacheKey(verbatim: "0"), CacheKey(verbatim: "1")])

		let objectValues = objects.map(\.value)

		XCTAssertEqual(objectValues, ["Value 0", "Value 1"])
	}

	func testReadingObjectsAndKeysSucceeds() async throws {
		try await self.writeObjectsToDisk(count: 10)

		let allKeys = try await self.storage.allKeys().sorted(by: { $0.value < $1.value })

		let lastTwoKeys = Array(allKeys.suffix(2))

		let lastTwoCacheKeysAndObjects = try await self.storage.objectsAndKeys(keys: lastTwoKeys)

		XCTAssertEqual(lastTwoCacheKeysAndObjects.map(\.key), [CacheKey(verbatim: "8"), CacheKey(verbatim: "9")])

		XCTAssertEqual(lastTwoCacheKeysAndObjects.map(\.object.value), ["Value 8", "Value 9"])
	}

	func testReadingObjectsAndNonExistentKeys() async throws {
		try await self.writeObjectsToDisk(count: 5)
		let allDataAndKeys = try await self.storage.allObjectsAndKeys()
			.sorted(by: { $0.key.value > $1.key.value })

		let goodAndBadKeys = (0..<10).reversed().map({ CacheKey(verbatim: "\($0)") })

		let validObjectsAndKeys = try await self.storage.objectsAndKeys(keys: goodAndBadKeys)
			.sorted(by: { $0.key.value > $1.key.value })

		XCTAssertEqual(allDataAndKeys.map(\.key), validObjectsAndKeys.map(\.key))
		XCTAssertEqual(allDataAndKeys.map(\.object), validObjectsAndKeys.map(\.object))
	}

	func testReadingAllObjectsSucceeds() async throws {
		try await self.writeObjectsToDisk(count: 10)

		let allObjects = try await self.storage.allObjects().sorted(by: { $0.value < $1.value })

		XCTAssertEqual(allObjects.count, 10)
		XCTAssertEqual(
			[
				allObjects[0].value,
				allObjects[3].value,
				allObjects[6].value,
				allObjects[9].value
			],
			[
				"Value 0",
				"Value 3",
				"Value 6",
				"Value 9"
			]
		)
	}

	func testReadingAllObjectsAndKeysSucceeds() async throws {
		try await self.writeObjectsToDisk(count: 10)

		let allKeysAndObjects = try await self.storage.allObjectsAndKeys()

		XCTAssertEqual(allKeysAndObjects.count, 10)

		let keysDerivedFromKeysAndObjects = allKeysAndObjects.map(\.key)
			.sorted(by: { $0.value < $1.value })

		let objectsDerivedFromKeysAndObjects = allKeysAndObjects.map(\.object)
			.sorted(by: { $0.value < $1.value })

		XCTAssertEqual(
			[
				keysDerivedFromKeysAndObjects[0],
				keysDerivedFromKeysAndObjects[5],
				keysDerivedFromKeysAndObjects[9]
			],
			[
				CacheKey(verbatim: "0"),
				CacheKey(verbatim: "5"),
				CacheKey(verbatim: "9")
			]
		)

		XCTAssertEqual(
			[
				objectsDerivedFromKeysAndObjects[1].value,
				objectsDerivedFromKeysAndObjects[4].value,
				objectsDerivedFromKeysAndObjects[7].value
			],
			[
				"Value 1",
				"Value 4",
				"Value 7"
			]
		)
	}

	func testReadingMissingObject() async throws {
		let readObject = try await self.storage.object(forKey: Self.testCacheKey)

		XCTAssertNil(readObject)
	}

	func testRemoveObjectSucceeds() async throws {
		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let readObject = try await self.storage.object(forKey: Self.testCacheKey)

		XCTAssertNotNil(readObject)

		try await self.storage.removeObject(forKey: Self.testCacheKey)
		let updatedObject = try await self.storage.object(forKey: Self.testCacheKey)

		XCTAssertNil(updatedObject)

		let storedKeysAndData = Self.storedKeysAndObjects

		try await self.storage.store(storedKeysAndData)

		try await self.storage.removeObject(forKeys: storedKeysAndData.prefix(3).map(\.key))

		let allData = try await self.storage.allObjectsAndKeys()

		XCTAssertEqual(allData[0].key, storedKeysAndData[3].key)
		XCTAssertEqual(allData[0].object, storedKeysAndData[3].object)
	}

	func testInvalidRemoveErrors() async throws {
		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		try await self.storage.removeObject(forKey: CacheKey("alternative-test-key"))

		let readObject = try await self.storage.object(forKey: Self.testCacheKey)

		XCTAssertEqual(readObject, Self.testObject)
	}

	func testRemoveAllObjects() async throws {
		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let keyCount = try await self.storage.allKeys().count

		XCTAssertEqual(keyCount, 1)

		try await self.storage.removeAllObjects()
		let updatedKeyCount = try await self.storage.allKeys().count

		XCTAssertEqual(updatedKeyCount, 0)
	}

	func testKeyCount() async throws {
		let keyCount = try await self.storage.keyCount()

		XCTAssertEqual(keyCount, 0)

		try await self.writeObjectsToDisk(count: 10)
		let updatedKeyCount = try await self.storage.keyCount()

		XCTAssertEqual(updatedKeyCount, 10)

		try await self.writeObjectsToDisk(count: 10)
		let overwrittenKeyCount = try await self.storage.keyCount()

		XCTAssertEqual(overwrittenKeyCount, 10)
	}

	func testAllKeys() async throws {
		try await self.writeObjectsToDisk(count: 10)
		let allKeys = try await self.storage.allKeys().sorted(by: { $0.value < $1.value })

		XCTAssertEqual(allKeys[0].value, "0")
		XCTAssertEqual(allKeys[3].value, "3")
		XCTAssertEqual(allKeys.count, 10)
	}

	func testUpdatedAtDate() async throws {
		let initialUpdatedAt = try await self.storage.updatedAt(forKey: Self.testCacheKey)

		XCTAssertNil(initialUpdatedAt)

		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let firstWriteDate = try await self.storage.updatedAt(forKey: Self.testCacheKey)

		try await Task.sleep(nanoseconds: 1_000_000)

		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let secondWriteDate = try await self.storage.updatedAt(forKey: Self.testCacheKey)

		XCTAssertNotEqual(firstWriteDate, secondWriteDate)
	}
}

// MARK: Private

private extension ObjectStorageTests {
	static let testObject = CodableObject(value: "default-value")
	static let testCacheKey = CacheKey("test-key")

	static let storedKeysAndObjects: [(key: CacheKey, object: CodableObject)] = [
		(CacheKey(verbatim: "1"), CodableObject(value: "Value 1")),
		(CacheKey(verbatim: "2"), CodableObject(value: "Value 2")),
		(CacheKey(verbatim: "3"), CodableObject(value: "Value 3")),
		(CacheKey(verbatim: "4"), CodableObject(value: "Value 4"))
	]

	func writeObjectsToDisk(count: Int) async throws {
		for index in 0..<count {
			try await self.storage.store(CodableObject(value: "Value \(index)"), forKey: CacheKey(verbatim: "\(index)"))
		}
	}
}

// MARK: SQLiteBackedObjectStorageTests

final class SQLiteBackedObjectStorageTests: ObjectStorageTests {
	override func setUp() async throws {
		let engine = try XCTUnwrap(SQLiteStorageEngine(directory: .temporary(appendingPath: "SQLiteTests")))

		self.storage = ObjectStorage(storage: engine)

		try await self.storage.removeAllObjects()
	}

	func testCreatedAtDate() async throws {
		let initialCreatedAt = try await self.storage.createdAt(forKey: Self.testCacheKey)

		XCTAssertNil(initialCreatedAt)

		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let firstWriteDate = try await self.storage.createdAt(forKey: Self.testCacheKey)

		try await Task.sleep(nanoseconds: 1_000_000)

		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let secondWriteDate = try await self.storage.createdAt(forKey: Self.testCacheKey)

		XCTAssertEqual(firstWriteDate, secondWriteDate)
	}
}

// MARK: DiskBackedObjectStorageTests

final class DiskBackedObjectStorageTests: ObjectStorageTests {
	override func setUp() async throws {
		self.storage = ObjectStorage(
			storage: DiskStorageEngine(directory: .temporary(appendingPath: "DiskStorageTests"))
		)

		try await self.storage.removeAllObjects()
	}

	func testCreatedAtDate() async throws {
		let initialCreatedAt = try await self.storage.createdAt(forKey: Self.testCacheKey)

		XCTAssertNil(initialCreatedAt)

		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let firstWriteDate = try await self.storage.createdAt(forKey: Self.testCacheKey)

		try await Task.sleep(nanoseconds: 1_000_000)

		try await self.storage.store(Self.testObject, forKey: Self.testCacheKey)
		let secondWriteDate = try await self.storage.createdAt(forKey: Self.testCacheKey)

		XCTAssertNotEqual(firstWriteDate, secondWriteDate)
	}
}

// MARK: CodableObject

private struct CodableObject: Codable, Equatable {
	let value: String
}
