import Bodega
import Foundation
import SQLite
import Testing

/// Runs random operations against each ``StorageEngine`` and compares every answer with a dictionary-sized model.
///
/// A failure is reduced to the fewest operations that still reproduce it, and printed with its seed.
/// Set `BODEGA_TORTURE_SEED` to replay one seed, or `BODEGA_TORTURE_RUNS` to search further than the default.
struct StorageEngineTortureTests {
	@Test(arguments: Engine.allCases)
	func randomOperationsMatchTheModel(_ engine: Engine) async throws {
		for seed in Self.seeds {
			var generator = SeededGenerator(seed: seed)
			let operations = (0..<40).map({ _ in Operation.random(using: &generator) })

			guard let failure = await Self.failure(running: operations, on: engine) else { continue }

			let reduced = await Self.reduce(operations, failure: failure, on: engine)
			let steps = reduced.operations.map({ "  \($0)" }).joined(separator: "\n")

			Issue.record("Seed \(seed) on \(engine): \(reduced.failure)\n\(steps)")
			return
		}
	}

	/// Engines that share a database see each batch completely or not at all, as an app reopening after a crash would.
	@Test
	func racingEnginesNeverSeePartOfABatch() async throws {
		let directory = FileManager.Directory.temporary(appendingPath: "BodegaTorture-\(UUID())")

		defer { try? FileManager.default.removeItem(at: directory.url) }

		let keys = Model.keys

		try await withThrowingTaskGroup(of: Void.self) { group in
			for writer in 0..<3 {
				let storage = try Engine.sqlite.open(in: directory)

				group.addTask {
					for round in 0..<30 {
						let data = Data([UInt8(writer), UInt8(round)])
						try await storage.write(keys.map({ (key: $0, data: data) }))

						if round.isMultiple(of: 5) {
							try await storage.remove(keys: keys)
						}
					}
				}
			}

			let storage = try Engine.sqlite.open(in: directory)

			group.addTask {
				for _ in 0..<100 {
					let records = try await storage.readAllDataAndKeys()
					let selected = try await storage.read(keys: keys)

					#expect(records.isEmpty || records.count == keys.count)
					#expect(Set(records.map(\.data)).count <= 1)
					#expect(selected.isEmpty || selected.count == keys.count)
					#expect(Set(selected).count <= 1)
				}
			}

			try await group.waitForAll()
		}
	}
}

// MARK: StorageEngineTortureTests.Engine

extension StorageEngineTortureTests {
	enum Engine: CaseIterable, Sendable {
		case disk
		case sqlite

		func open(in directory: FileManager.Directory) throws -> any StorageEngine {
			switch self {
			case .disk: DiskStorageEngine(directory: directory)
			case .sqlite: try #require(SQLiteStorageEngine(directory: directory))
			}
		}

		/// Makes every later write of ``Model/rejectedKey`` fail, standing in for a disk that fails partway through a batch.
		func rejectWrites(in directory: FileManager.Directory) throws {
			guard self == .sqlite else { return }

			let connection = try Connection(directory.url.appendingPathComponent("data.sqlite3").path)
			try connection.execute("""
			CREATE TRIGGER rejectWrites BEFORE INSERT ON data WHEN NEW.key = '\(Model.rejectedKey.value)'
			BEGIN SELECT RAISE(ABORT, 'rejected'); END
			""")
		}
	}
}

// MARK: StorageEngineTortureTests.Operation

extension StorageEngineTortureTests {
	enum Operation: Sendable {
		case write(key: Int, value: UInt8)
		case writeBatch([(key: Int, value: UInt8)])
		case failedBatch([(key: Int, value: UInt8)])
		case remove(key: Int)
		case removeBatch(keys: [Int])
		case removeAll
		case readBatch(keys: [Int])
		case reopen

		static func random(using generator: inout SeededGenerator) -> Operation {
			let key = Int.random(in: 0..<Model.keys.count, using: &generator)
			let value = UInt8.random(in: 0...9, using: &generator)
			let count = Int.random(in: 0...4, using: &generator)
			let keys = (0..<count).map({ _ in Int.random(in: 0..<Model.keys.count, using: &generator) })

			switch Int.random(in: 0..<20, using: &generator) {
			case 0..<5: return .write(key: key, value: value)
			case 5: return .failedBatch(keys.map({ ($0, UInt8.random(in: 0...9, using: &generator)) }))
			case 6..<10: return .writeBatch(keys.map({ ($0, UInt8.random(in: 0...9, using: &generator)) }))
			case 10..<12: return .remove(key: key)
			case 12..<14: return .removeBatch(keys: keys)
			case 14: return .removeAll
			case 15..<18: return .readBatch(keys: keys)
			default: return .reopen
			}
		}
	}
}

// MARK: StorageEngineTortureTests.Model

extension StorageEngineTortureTests {
	/// The behavior every engine promises, written as plainly as possible.
	struct Model {
		struct Record {
			let key: Int
			var data: Data
			let created: ClosedRange<Date>
			var updated: ClosedRange<Date>
		}

		/// Keys made in each public way, with characters that file names and SQL could mistreat.
		static let keys: [CacheKey] = [
			CacheKey("hashed"),
			CacheKey("another"),
			CacheKey(verbatim: "verbatim"),
			CacheKey(verbatim: "it's 100% \"quoted\"; DROP TABLE data"),
			CacheKey(url: URL(string: "https://redpanda.club/post?id=1#top")!),
			CacheKey("emoji 🐼 and spaces"),
			CacheKey("")
		]

		static let rejectedKey = CacheKey(verbatim: "rejected")

		/// Records in the order that SQLite reads them back.
		private(set) var records: [Record] = []

		subscript(key: Int) -> Record? {
			self.records.first(where: { $0.key == key })
		}

		mutating func write(_ value: UInt8, key: Int, during time: ClosedRange<Date>) {
			let data = Self.data(for: value)

			if let index = self.records.firstIndex(where: { $0.key == key }) {
				self.records[index].data = data
				self.records[index].updated = time
			} else {
				self.records.append(Record(key: key, data: data, created: time, updated: time))
			}
		}

		/// A batch moves the records it overwrites to the end, in the order of the batch.
		mutating func writeBatch(_ records: [(key: Int, value: UInt8)], during time: ClosedRange<Date>) {
			for (key, value) in records {
				self.write(value, key: key, during: time)

				if let index = self.records.firstIndex(where: { $0.key == key }) {
					self.records.append(self.records.remove(at: index))
				}
			}
		}

		mutating func remove(_ keys: [Int]) {
			self.records.removeAll(where: { keys.contains($0.key) })
		}

		mutating func removeAll() {
			self.records = []
		}

		static func data(for value: UInt8) -> Data {
			// Zero is empty data, which an engine could confuse with a missing record.
			Data(repeating: value, count: Int(value))
		}
	}
}

// MARK: Private

private extension StorageEngineTortureTests {
	static var seeds: [UInt64] {
		let environment = ProcessInfo.processInfo.environment

		if let seed = environment["BODEGA_TORTURE_SEED"].flatMap({ UInt64($0) }) {
			return [seed]
		}

		let count = environment["BODEGA_TORTURE_RUNS"].flatMap({ UInt64($0) }) ?? 25
		return Array(1...max(count, 1))
	}

	/// Returns a description of the first answer that disagrees with the model, or `nil` if they all agree.
	static func failure(running operations: [Operation], on engine: Engine) async -> String? {
		let directory = FileManager.Directory.temporary(appendingPath: "BodegaTorture-\(UUID())")

		defer { try? FileManager.default.removeItem(at: directory.url) }

		do {
			var storage = try engine.open(in: directory)
			var model = Model()

			try engine.rejectWrites(in: directory)

			for operation in operations {
				if let mismatch = try await self.apply(operation, to: &storage, model: &model, engine: engine, directory: directory) {
					return "\(operation): \(mismatch)"
				}

				if let mismatch = try await self.mismatch(between: storage, and: model, engine: engine) {
					return "after \(operation): \(mismatch)"
				}
			}

			return nil
		} catch {
			return "threw \(error)"
		}
	}

	/// Removes operations for as long as the remaining ones still fail.
	static func reduce(
		_ operations: [Operation],
		failure: String,
		on engine: Engine
	) async -> (operations: [Operation], failure: String) {
		var operations = operations
		var failure = failure
		var chunk = operations.count / 2

		while chunk > 0 {
			var index = 0
			var removedAny = false

			while index < operations.count {
				var candidate = operations
				candidate.removeSubrange(index..<min(index + chunk, operations.count))

				if let candidateFailure = await self.failure(running: candidate, on: engine) {
					operations = candidate
					failure = candidateFailure
					removedAny = true
				} else {
					index += chunk
				}
			}

			if chunk > 1 || !removedAny {
				chunk /= 2
			}
		}

		return (operations, failure)
	}

	static func apply(
		_ operation: Operation,
		to storage: inout any StorageEngine,
		model: inout Model,
		engine: Engine,
		directory: FileManager.Directory
	) async throws -> String? {
		let start = Date()

		switch operation {
		case .write(let key, let value):
			try await storage.write(Model.data(for: value), key: Model.keys[key])
			model.write(value, key: key, during: start...Date())

		case .writeBatch(let records):
			try await storage.write(records.map({ (key: Model.keys[$0.key], data: Model.data(for: $0.value)) }))
			model.writeBatch(records, during: start...Date())

		case .failedBatch(let records):
			// Disk saves a batch one file at a time, so only SQLite promises to undo the part before a failure.
			guard engine == .sqlite else { return nil }

			let batch = records.map({ (key: Model.keys[$0.key], data: Model.data(for: $0.value)) })

			do {
				try await storage.write(batch + [(key: Model.rejectedKey, data: Data())])
				return "the rejected batch was saved"
			} catch {
				// Checking the engine against the unchanged model shows that nothing was saved.
			}

		case .remove(let key):
			try await storage.remove(key: Model.keys[key])
			model.remove([key])

		case .removeBatch(let keys):
			try await storage.remove(keys: keys.map({ Model.keys[$0] }))
			model.remove(keys)

		case .removeAll:
			try await storage.removeAllData()
			model.removeAll()

		case .readBatch(let keys):
			let cacheKeys = keys.map({ Model.keys[$0] })
			let found = keys.filter({ model[$0] != nil })
			let expectedKeys = found.map({ Model.keys[$0] })
			let expectedData = found.compactMap({ model[$0]?.data })

			let data = try await storage.read(keys: cacheKeys)
			guard data == expectedData else { return "read(keys:) returned \(data), expected \(expectedData)" }

			let records = try await storage.readDataAndKeys(keys: cacheKeys)
			guard records.map(\.key) == expectedKeys, records.map(\.data) == expectedData else {
				return "readDataAndKeys(keys:) returned \(records.map(\.key.value)), expected \(expectedKeys.map(\.value))"
			}

			let existing = try await storage.keysExist(cacheKeys)
			guard existing == expectedKeys else {
				return "keysExist(_:) returned \(existing.map(\.value)), expected \(expectedKeys.map(\.value))"
			}

		case .reopen:
			storage = try engine.open(in: directory)
		}

		return nil
	}

	static func mismatch(between storage: any StorageEngine, and model: Model, engine: Engine) async throws -> String? {
		// SQLite stores dates at millisecond precision.
		func contains(_ range: ClosedRange<Date>, _ date: Date) -> Bool {
			(range.lowerBound - 0.01...range.upperBound + 0.002).contains(date)
		}

		for (index, key) in Model.keys.enumerated() {
			let expected = model[index]

			let data = try await storage.read(key: key)
			guard data == expected?.data else { return "read(\(index)) returned \(String(describing: data)), expected \(String(describing: expected?.data))" }

			let exists = try await storage.keyExists(key)
			guard exists == (expected != nil) else { return "keyExists(\(index)) returned \(exists)" }

			let updated = try await storage.updatedAt(key: key)
			guard (updated != nil) == (expected != nil) else { return "updatedAt(\(index)) returned \(String(describing: updated))" }

			if let updated, let expected, !contains(expected.updated, updated) {
				return "updatedAt(\(index)) was \(updated.timeIntervalSince(expected.updated.lowerBound))s from the last write"
			}

			// A file's creation date belongs to the file system, which replaces the file on every atomic write.
			guard engine == .sqlite else { continue }

			let created = try await storage.createdAt(key: key)
			guard (created != nil) == (expected != nil) else { return "createdAt(\(index)) returned \(String(describing: created))" }

			if let created, let expected, !contains(expected.created, created) {
				return "createdAt(\(index)) was \(created.timeIntervalSince(expected.created.lowerBound))s from the first write"
			}
		}

		let count = try await storage.keyCount()
		guard count == model.records.count else { return "keyCount() returned \(count), expected \(model.records.count)" }

		let keys = try await storage.allKeys()
		guard keys.count == count else { return "allKeys() returned \(keys.count) keys, expected \(count)" }

		// Keys come back in their stored form, so check that they still find their data.
		let records = try await storage.readAllDataAndKeys()

		for record in records {
			let data = try await storage.read(key: record.key)
			guard data == record.data, keys.contains(record.key) else { return "\(record.key.value) doesn't find its own data" }
		}

		let data = records.map(\.data)
		let allData = try await storage.readAllData()
		let expected = model.records.map(\.data)

		switch engine {
		case .disk:
			guard self.sorted(data) == self.sorted(expected), self.sorted(allData) == self.sorted(expected) else { return "the stored data doesn't match" }
		case .sqlite:
			guard data == expected, allData == expected else { return "records are out of order: \(data), expected \(expected)" }
		}

		return nil
	}

	static func sorted(_ values: [Data]) -> [Data] {
		values.sorted(by: { $0.lexicographicallyPrecedes($1) })
	}
}

// MARK: SeededGenerator

/// SplitMix64, so that a seed always produces the same operations.
struct SeededGenerator: RandomNumberGenerator {
	private var state: UInt64

	init(seed: UInt64) {
		self.state = seed
	}

	mutating func next() -> UInt64 {
		self.state &+= 0x9E37_79B9_7F4A_7C15
		var value = self.state
		value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
		value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB

		return value ^ (value >> 31)
	}
}
