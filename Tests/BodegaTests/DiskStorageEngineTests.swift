@testable import Bodega
import XCTest

final class DiskStorageEngineTests: XCTestCase {
	private var storage: DiskStorageEngine!

	override func setUp() async throws {
		self.storage = DiskStorageEngine(directory: .temporary(appendingPath: "Tests"))

		try await self.storage.removeAllData()
	}

	func testWritingDataSucceeds() async throws {
		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let readData = try await self.storage.read(key: Self.testCacheKey)

		XCTAssertEqual(readData, Self.testData)

		let updatedTestData = Data("updated-data".utf8)

		try await self.storage.write(updatedTestData, key: Self.testCacheKey)
		let updatedData = try await self.storage.read(key: Self.testCacheKey)

		XCTAssertNotEqual(readData, updatedData)
	}

	func testWritingDataAndKeysSucceeds() async throws {
		try await self.storage.write(Self.storedKeysAndData)

		let itemCount = try await self.storage.keyCount()

		XCTAssertEqual(itemCount, 4)

		let readKeysAndObjects = try await self.storage.readAllDataAndKeys()
			.sorted(by: { $0.data.lexicographicallyPrecedes($1.data) })

		XCTAssertEqual(Self.storedKeysAndData.map(\.key), readKeysAndObjects.map(\.key))
		XCTAssertEqual(Self.storedKeysAndData.map(\.data), readKeysAndObjects.map(\.data))
	}

	func testWritingEmptyDataAndKeys() async throws {
		// This test ensures that writing an empty array does not throw an error as it did in previous versions
		try await self.storage.write([])

		let itemCount = try await self.storage.keyCount()

		XCTAssertEqual(itemCount, 0)
	}

	func testReadingDataSucceeds() async throws {
		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let readData = try await self.storage.read(key: Self.testCacheKey)

		XCTAssertEqual(readData, Self.testData)
	}

	func testReadingArrayOfDataSucceeds() async throws {
		try await self.writeItemsToDisk(count: 10)
		let keyCount = try await self.storage.keyCount()

		XCTAssertEqual(keyCount, 10)

		let firstTwoValues = try await self.storage.read(keys: [CacheKey(verbatim: "0"), CacheKey(verbatim: "1")])

		let firstTwoStrings = firstTwoValues.map({ String(data: $0, encoding: .utf8) })

		XCTAssertEqual(firstTwoStrings, ["Value 0", "Value 1"])
	}

	func testReadingDataAndKeysSucceeds() async throws {
		try await self.writeItemsToDisk(count: 10)
		let allKeys = try await self.storage.allKeys().sorted(by: { $0.value < $1.value })

		let lastTwoKeys = Array(allKeys.suffix(2))

		let lastTwoKeysAndData = try await self.storage.readDataAndKeys(keys: lastTwoKeys)

		XCTAssertEqual(lastTwoKeysAndData.map(\.key), [CacheKey(verbatim: "8"), CacheKey(verbatim: "9")])

		XCTAssertEqual(lastTwoKeysAndData.map(\.data).map({ String(data: $0, encoding: .utf8) }), ["Value 8", "Value 9"])
	}

	func testReadingDataAndNonExistentKeys() async throws {
		try await self.writeItemsToDisk(count: 5)
		let allDataAndKeys = try await self.storage.readAllDataAndKeys()
			.sorted(by: { $0.key.value > $1.key.value })

		let goodAndBadKeys = (0..<10).reversed().map({ CacheKey(verbatim: "\($0)") })

		let validDataAndKeys = try await self.storage.readDataAndKeys(keys: goodAndBadKeys)
			.sorted(by: { $0.key.value > $1.key.value })

		XCTAssertEqual(allDataAndKeys.map(\.key), validDataAndKeys.map(\.key))
		XCTAssertEqual(allDataAndKeys.map(\.data), validDataAndKeys.map(\.data))
	}

	func testReadingAllDataSucceeds() async throws {
		try await self.writeItemsToDisk(count: 10)

		let allData = try await self.storage.readAllData()

		let allStrings = try allData
			.map({ try XCTUnwrap(String(data: $0, encoding: .utf8)) })
			.sorted()

		XCTAssertEqual(allData.count, 10)
		XCTAssertEqual(
			[
				allStrings[0],
				allStrings[3],
				allStrings[6],
				allStrings[9]
			],
			[
				"Value 0",
				"Value 3",
				"Value 6",
				"Value 9"
			]
		)
	}

	func testReadingAllDataAndKeysSucceeds() async throws {
		try await self.writeItemsToDisk(count: 10)

		let allKeysAndData = try await self.storage.readAllDataAndKeys()

		XCTAssertEqual(allKeysAndData.count, 10)

		let keysDerivedFromKeysAndData = allKeysAndData
			.map(\.key)
			.sorted(by: { $0.value < $1.value })

		let stringsDerivedFromKeysAndData = try allKeysAndData.map(\.data)
			.map({ try XCTUnwrap(String(data: $0, encoding: .utf8)) })
			.sorted()

		XCTAssertEqual(
			[
				keysDerivedFromKeysAndData[0],
				keysDerivedFromKeysAndData[5],
				keysDerivedFromKeysAndData[9]
			],
			[
				CacheKey(verbatim: "0"),
				CacheKey(verbatim: "5"),
				CacheKey(verbatim: "9")
			]
		)

		XCTAssertEqual(
			[
				stringsDerivedFromKeysAndData[1],
				stringsDerivedFromKeysAndData[4],
				stringsDerivedFromKeysAndData[7]
			],
			[
				"Value 1",
				"Value 4",
				"Value 7"
			]
		)
	}

	func testReadingMissingData() async throws {
		let readData = try await self.storage.read(key: CacheKey(verbatim: "fake-key"))

		XCTAssertNil(readData)
	}

	func testRemoveDataSucceeds() async throws {
		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let readData = try await self.storage.read(key: Self.testCacheKey)

		XCTAssertNotNil(readData)

		try await self.storage.remove(key: Self.testCacheKey)
		let updatedData = try await self.storage.read(key: Self.testCacheKey)

		XCTAssertNil(updatedData)

		let storedKeysAndData = Self.storedKeysAndData

		try await self.storage.write(storedKeysAndData)

		try await self.storage.remove(keys: storedKeysAndData.prefix(3).map(\.key))

		let allData = try await self.storage.readAllDataAndKeys()

		XCTAssertEqual(allData[0].key, storedKeysAndData[3].key)
		XCTAssertEqual(allData[0].data, storedKeysAndData[3].data)
	}

	func testRemoveAllData() async throws {
		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let keyCount = try await self.storage.keyCount()

		XCTAssertEqual(keyCount, 1)

		try await self.storage.removeAllData()
		let updatedKeyCount = try await self.storage.keyCount()

		XCTAssertEqual(updatedKeyCount, 0)
	}

	func testRemovingNonExistentObjectDoesNotError() async throws {
		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		try await self.storage.remove(key: CacheKey(verbatim: "alternative-test-key"))

		let readData = try await self.storage.read(key: Self.testCacheKey)

		XCTAssertEqual(readData, Self.testData)
	}

	func testKeyCount() async throws {
		let keyCount = try await self.storage.keyCount()

		XCTAssertEqual(keyCount, 0)

		try await self.writeItemsToDisk(count: 10)
		let updatedKeyCount = try await self.storage.keyCount()

		XCTAssertEqual(updatedKeyCount, 10)

		try await self.writeItemsToDisk(count: 10)
		let overwrittenKeyCount = try await self.storage.keyCount()

		XCTAssertEqual(overwrittenKeyCount, 10)
	}

	func testKeyExists() async throws {
		let cacheKeyExistsBeforeAddingData = try await self.storage.keyExists(Self.testCacheKey)

		XCTAssertFalse(cacheKeyExistsBeforeAddingData)

		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let cacheKeyExistsAfterAddingData = try await self.storage.keyExists(Self.testCacheKey)

		XCTAssertTrue(cacheKeyExistsAfterAddingData)

		try await self.storage.remove(key: Self.testCacheKey)
		let cacheKeyExistsAfterRemovingData = try await self.storage.keyExists(Self.testCacheKey)

		XCTAssertFalse(cacheKeyExistsAfterRemovingData)
	}

	func testKeysExist() async throws {
		let allKeys = Self.storedKeysAndData.map(\.key) + [Self.testCacheKey]

		let noKeysExistBeforeAddingData = try await self.storage.keysExist(allKeys)

		XCTAssertTrue(noKeysExistBeforeAddingData.isEmpty)

		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let someKeysExist = try await self.storage.keysExist(allKeys)

		XCTAssertEqual(someKeysExist, [Self.testCacheKey])
	}

	func testAllKeys() async throws {
		try await self.writeItemsToDisk(count: 10)
		let allKeys = try await self.storage.allKeys().sorted(by: { $0.value < $1.value })

		XCTAssertEqual(allKeys[0].value, "0")
		XCTAssertEqual(allKeys[3].value, "3")
		XCTAssertEqual(allKeys.count, 10)
	}

	func testCreatedAtDate() async throws {
		let initialCreatedAt = try await self.storage.createdAt(key: Self.testCacheKey)

		XCTAssertNil(initialCreatedAt)

		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let firstWriteDate = try await self.storage.createdAt(key: Self.testCacheKey)

		try await Task.sleep(nanoseconds: 1_000_000)

		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let secondWriteDate = try await self.storage.createdAt(key: Self.testCacheKey)

		XCTAssertNotEqual(firstWriteDate, secondWriteDate)
	}

	func testUpdatedAtDate() async throws {
		let initialUpdatedAt = try await self.storage.updatedAt(key: Self.testCacheKey)

		XCTAssertNil(initialUpdatedAt)

		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let firstWriteDate = try await self.storage.updatedAt(key: Self.testCacheKey)

		try await Task.sleep(nanoseconds: 1_000_000)

		try await self.storage.write(Self.testData, key: Self.testCacheKey)
		let secondWriteDate = try await self.storage.updatedAt(key: Self.testCacheKey)

		XCTAssertNotEqual(firstWriteDate, secondWriteDate)
	}

	func testLastAccessDate() async throws {
		let initialAccessDate = try await self.storage.lastAccessed(key: Self.testCacheKey)

		XCTAssertNil(initialAccessDate)

		let beforeWrite = Date()

		try await self.storage.write(Self.testData, key: Self.testCacheKey)

		let afterWrite = Date()

		let writeDate = try await self.storage.lastAccessed(key: Self.testCacheKey)
		let writeAccessDate = try XCTUnwrap(writeDate)

		XCTAssertLessThanOrEqual(beforeWrite, writeAccessDate)
		XCTAssertLessThanOrEqual(writeAccessDate, afterWrite)

		try await Task.sleep(nanoseconds: 1_000_000)

		let beforeRead = Date()

		let data = try await self.storage.read(key: Self.testCacheKey)

		let afterRead = Date()

		let readDate = try await self.storage.lastAccessed(key: Self.testCacheKey)
		let readAccessDate = try XCTUnwrap(readDate)

		XCTAssertEqual(data, Self.testData)
		XCTAssertLessThanOrEqual(beforeRead, readAccessDate)

		// The file system may record the access time slightly after the read completes.
		XCTAssertLessThanOrEqual(readAccessDate, afterRead.addingTimeInterval(0.001))

		try await Task.sleep(nanoseconds: 1_000_000)

		let repeatedAccessDate = try await self.storage.lastAccessed(key: Self.testCacheKey)

		XCTAssertEqual(readAccessDate, repeatedAccessDate)
	}
}

// MARK: Private

private extension DiskStorageEngineTests {
	static let testData = Data("Test".utf8)
	static let testCacheKey = CacheKey(verbatim: "test-key")

	static let storedKeysAndData: [(key: CacheKey, data: Data)] = [
		(CacheKey(verbatim: "1"), Data("Value 1".utf8)),
		(CacheKey(verbatim: "2"), Data("Value 2".utf8)),
		(CacheKey(verbatim: "3"), Data("Value 3".utf8)),
		(CacheKey(verbatim: "4"), Data("Value 4".utf8))
	]

	func writeItemsToDisk(count: Int) async throws {
		for index in 0..<count {
			try await self.storage.write(Data("Value \(index)".utf8), key: CacheKey(verbatim: "\(index)"))
		}
	}
}
