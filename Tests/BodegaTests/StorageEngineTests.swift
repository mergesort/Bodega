#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import XCTest
@testable import Bodega

final class StorageEngineTests: XCTestCase {
	func testSingleWriteOverwritesOneRecord() async {
		await self.testBothEngines { _, storage in
			let key = CacheKey(verbatim: "first")
			let original = Data("original".utf8)
			let replacement = Data("replacement".utf8)

			let missing = try await storage.read(key: key)
			XCTAssertNil(missing)

			try await storage.write(original, key: key)
			let saved = try await storage.read(key: key)
			XCTAssertEqual(saved, original)

			try await storage.write(replacement, key: key)
			let updated = try await storage.read(key: key)
			XCTAssertEqual(updated, replacement)

			let count = try await storage.keyCount()
			XCTAssertEqual(count, 1)
		}
	}

	func testBatchReadsPreserveKeyAndDataPairs() async {
		await self.testBothEngines { engine, storage in
			let rows = self.rows(count: 4)
			let missing = CacheKey(verbatim: "missing")
			let subset = [rows[3], rows[1]]
			let keys = subset.map(\.key) + [missing]

			try await storage.write([])
			let emptyCount = try await storage.keyCount()
			XCTAssertEqual(emptyCount, 0)

			try await storage.write(rows)
			let count = try await storage.keyCount()
			XCTAssertEqual(count, rows.count)

			let allKeys = try await storage.allKeys()
			XCTAssertEqual(allKeys.map(\.value).sorted(), rows.map(\.key.value))

			let selected = try await storage.read(keys: keys)
			let selectedRecords = try await storage.readDataAndKeys(keys: keys)
			if engine == .disk {
				XCTAssertEqual(selected, subset.map(\.data))
				XCTAssertEqual(selectedRecords.map(\.key), subset.map(\.key))
			}
			XCTAssertEqual(self.sorted(selected), self.sorted(subset.map(\.data)))
			let allData = try await storage.readAllData()
			XCTAssertEqual(self.sorted(allData), self.sorted(rows.map(\.data)))
			self.assertRecords(selectedRecords, equalTo: subset)
			self.assertRecords(try await storage.readAllDataAndKeys(), equalTo: rows)

			let replacements = self.rows(count: rows.count, byteCount: 2)

			try await storage.write(replacements)
			let updatedCount = try await storage.keyCount()
			XCTAssertEqual(updatedCount, rows.count)
			self.assertRecords(try await storage.readAllDataAndKeys(), equalTo: replacements)
		}
	}

	func testRemovalsLeaveUnrelatedRecordsIntact() async {
		await self.testBothEngines { _, storage in
			let rows = self.rows(count: 4)
			let key = rows[0].key
			let missing = CacheKey(verbatim: "missing")

			let exists = try await storage.keyExists(key)
			XCTAssertFalse(exists)
			let initiallyPresent = try await storage.keysExist([key, missing])
			XCTAssertTrue(initiallyPresent.isEmpty)

			try await storage.write(rows)
			let existsAfterWrite = try await storage.keyExists(key)
			XCTAssertTrue(existsAfterWrite)
			let present = try await storage.keysExist([key, missing])
			XCTAssertEqual(present, [key])

			try await storage.remove(key: missing)
			self.assertRecords(try await storage.readAllDataAndKeys(), equalTo: rows)

			try await storage.remove(key: key)
			let existsAfterRemoval = try await storage.keyExists(key)
			XCTAssertFalse(existsAfterRemoval)
			let removed = try await storage.read(key: key)
			XCTAssertNil(removed)

			try await storage.remove(keys: [rows[1].key, rows[2].key])
			self.assertRecords(try await storage.readAllDataAndKeys(), equalTo: [rows[3]])

			try await storage.removeAllData()
			let remaining = try await storage.readAllDataAndKeys()
			XCTAssertTrue(remaining.isEmpty)
			let emptyCount = try await storage.keyCount()
			XCTAssertEqual(emptyCount, 0)
		}
	}

	func testOverwritesUpdateTimestamps() async {
		await self.testBothEngines { engine, storage in
			let key = CacheKey(verbatim: "record")

			let initialCreation = try await storage.createdAt(key: key)
			XCTAssertNil(initialCreation)
			let initialUpdate = try await storage.updatedAt(key: key)
			XCTAssertNil(initialUpdate)

			try await storage.write(Data("original".utf8), key: key)
			let createdDate = try await storage.createdAt(key: key)
			let created = try XCTUnwrap(createdDate)
			let updatedDate = try await storage.updatedAt(key: key)
			let updated = try XCTUnwrap(updatedDate)

			// SQLite stores dates at millisecond precision.
			try await Task.sleep(nanoseconds: 10_000_000)
			try await storage.write(Data("replacement".utf8), key: key)
			let newCreationDate = try await storage.createdAt(key: key)
			let newCreation = try XCTUnwrap(newCreationDate)
			let newUpdateDate = try await storage.updatedAt(key: key)
			let newUpdate = try XCTUnwrap(newUpdateDate)
			XCTAssertGreaterThan(newUpdate, updated)

			switch engine {
			case .disk:
				XCTAssertGreaterThan(newCreation, created)
			case .sqlite:
				XCTAssertEqual(newCreation, created)
			}
		}
	}

	func testClearingSQLiteReclaimsSpace() async throws {
		try await self.withStorage(.sqlite) { storage, directory in
			let database = directory.url.appendingPathComponent("data.sqlite3")
			try await storage.write(self.rows(count: 100, byteCount: 4_096))
			let filledSize = try self.fileSize(at: database)

			try await storage.removeAllData()
			let clearedSize = try self.fileSize(at: database)
			XCTAssertLessThan(clearedSize, filledSize)
		}
	}

	func testDiskExposesLastAccessDate() async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "BodegaTests-\(UUID())")
		defer { try? FileManager.default.removeItem(at: directory.url) }
		let storage = DiskStorageEngine(directory: directory)
		let key = CacheKey(verbatim: "record")
		let file = directory.url.appendingPathComponent(key.value)
		let bytes = Data("saved".utf8)

		let missing = try await storage.lastAccessed(key: key)
		XCTAssertNil(missing)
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
		XCTAssertEqual(initialAccess, knownAccessTime)

		let accessAfterQuery = try URL(fileURLWithPath: file.path)
			.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate
		XCTAssertEqual(accessAfterQuery, knownAccessTime)

		let saved = try await storage.read(key: key)
		XCTAssertEqual(saved, bytes)

		let filesystemDate = try URL(fileURLWithPath: file.path)
			.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate
		let afterRead = try await storage.lastAccessed(key: key)
		XCTAssertNotNil(afterRead)
		XCTAssertEqual(afterRead, filesystemDate)

		let repeatedAccess = try await storage.lastAccessed(key: key)
		XCTAssertEqual(repeatedAccess, afterRead)
	}
}

private extension StorageEngineTests {
	enum Engine: CaseIterable {
		case disk
		case sqlite
	}

	func testBothEngines(_ verify: (Engine, any StorageEngine) async throws -> Void) async {
		for engine in Engine.allCases {
			do {
				try await self.withStorage(engine) { storage, _ in
					try await verify(engine, storage)
				}
			} catch {
				XCTFail("\(engine): \(error)")
			}
		}
	}

	func withStorage(_ engine: Engine, operation: (any StorageEngine, FileManager.Directory) async throws -> Void) async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "BodegaTests-\(UUID())")
		defer { try? FileManager.default.removeItem(at: directory.url) }

		switch engine {
		case .disk:
			try await operation(DiskStorageEngine(directory: directory), directory)
		case .sqlite:
			let storage = try XCTUnwrap(SQLiteStorageEngine(directory: directory))
			try await operation(storage, directory)
		}
	}

	func rows(count: Int, byteCount: Int = 1) -> [(key: CacheKey, data: Data)] {
		(0 ..< count).map({ index in
			(key: CacheKey(verbatim: "key-\(index)"), data: Data(repeating: UInt8(index), count: byteCount))
		})
	}

	func sorted(_ values: [Data]) -> [Data] {
		values.sorted(by: { $0.lexicographicallyPrecedes($1) })
	}

	func fileSize(at url: URL) throws -> Int64 {
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)

		return try XCTUnwrap(attributes[.size] as? NSNumber).int64Value
	}

	func assertRecords(_ actual: [(key: CacheKey, data: Data)], equalTo expected: [(key: CacheKey, data: Data)], file: StaticString = #filePath, line: UInt = #line) {
		let actual = actual.sorted(by: { $0.key.value < $1.key.value })
		let expected = expected.sorted(by: { $0.key.value < $1.key.value })
		XCTAssertEqual(actual.map(\.key), expected.map(\.key), file: file, line: line)
		XCTAssertEqual(actual.map(\.data), expected.map(\.data), file: file, line: line)
	}
}
