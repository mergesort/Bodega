import Foundation

/// Stores and retrieves `Codable` objects using a ``StorageEngine``.
///
/// Pass a storage engine to ``init(storage:)`` to choose where to persist your objects.
/// ```swift
/// let storage = ObjectStorage<String>(storage: SQLiteStorageEngine.default)
/// let title = try await storage.object(forKey: CacheKey("title"))
/// ```
///
/// A missing key returns `nil`. Collection reads skip missing keys. If the engine fails
/// or any stored value can't be decoded, the entire read throws.
public actor ObjectStorage<Object: Codable> {
	private let storage: StorageEngine

	// A property for performance reasons, to avoid creating a new encoder on every write, N times for array-based methods.
	private let encoder = JSONEncoder()

	// A property for performance reasons, to avoid creating a new decoder on every read, N times for array-based methods.
	private let decoder = JSONDecoder()

	/// Initializes a new ``ObjectStorage`` object for persisting `Object`s.
	/// - Parameter storage: A ``StorageEngine`` to initialize an ``ObjectStorage`` instance with.
	public init(storage: StorageEngine) {
		self.storage = storage
	}

	/// Writes an `Object` based on the associated ``CacheKey``.
	/// - Parameters:
	///   - object: The object being stored.
	///   - key: A ``CacheKey`` for matching an `Object`.
	public func store(_ object: Object, forKey key: CacheKey) async throws {
		let data = try self.encoder.encode(object)

		try await self.storage.write(data, key: key)
	}

	/// Writes an array of `[Object]`s based on the associated ``CacheKey`` passed in the tuple.
	/// - Parameters:
	///   - objectsAndKeys: An array of `[(CacheKey, Object)]` to store
	///   multiple objects with their associated keys at once.
	public func store(_ objectsAndKeys: [(key: CacheKey, object: Object)]) async throws {
		let dataAndKeys = try objectsAndKeys.map({ try ($0.key, self.encoder.encode($0.object)) })

		try await self.storage.write(dataAndKeys)
	}

	/// Returns the object for the given key, or `nil` if the key is missing.
	/// - Throws: The underlying storage or decoding error if the read fails.
	public func object(forKey key: CacheKey) async throws -> Object? {
		guard let data = try await self.storage.read(key: key) else { return nil }

		return try self.decoder.decode(Object.self, from: data)
	}

	/// Returns the objects for the requested keys, skipping missing keys.
	/// - Throws: The underlying storage or decoding error if the read fails.
	public func objects(forKeys keys: [CacheKey]) async throws -> [Object] {
		let dataItems = try await self.storage.read(keys: keys)

		return try dataItems.map({ try self.decoder.decode(Object.self, from: $0) })
	}

	/// Returns each matching object with its key, skipping missing keys.
	/// - Throws: The underlying storage or decoding error if the read fails.
	public func objectsAndKeys(keys: [CacheKey]) async throws -> [(key: CacheKey, object: Object)] {
		var objectsAndKeys: [(key: CacheKey, object: Object)] = []

		for key in keys {
			if let object = try await self.object(forKey: key) {
				objectsAndKeys.append((key, object))
			}
		}

		return objectsAndKeys
	}

	/// Returns every object in storage.
	/// - Throws: The underlying storage or decoding error if the read fails.
	public func allObjects() async throws -> [Object] {
		let dataItems = try await self.storage.readAllData()

		return try dataItems.map({ try self.decoder.decode(Object.self, from: $0) })
	}

	/// Returns every object in storage with its key.
	/// - Throws: The underlying storage or decoding error if the read fails.
	public func allObjectsAndKeys() async throws -> [(key: CacheKey, object: Object)] {
		let records = try await self.storage.readAllDataAndKeys()

		return try records.map({ record in
			(key: record.key, object: try self.decoder.decode(Object.self, from: record.data))
		})
	}

	/// Removes an `Object` based on the associated ``CacheKey``.
	/// - Parameters:
	///   - key: A ``CacheKey`` for matching an `Object`.
	public func removeObject(forKey key: CacheKey) async throws {
		try await self.storage.remove(key: key)
	}

	/// Removes the objects for the given keys.
	/// - Parameters:
	///   - keys: A `[CacheKey]` for matching multiple `Object`s.
	public func removeObject(forKeys keys: [CacheKey]) async throws {
		for key in keys {
			try await self.storage.remove(key: key)
		}
	}

	/// Removes all of the `Object`s.
	public func removeAllObjects() async throws {
		try await self.storage.removeAllData()
	}

	/// Iterates through a directory to find the total number of objects.
	/// - Returns: The object/key count.
	public func keyCount() async throws -> Int {
		return try await self.storage.keyCount()
	}

	/// Iterates through the ``ObjectStorage`` to find all of the `Object`s keys.
	/// - Returns: An array of the keys contained in a directory.
	public func allKeys() async throws -> [CacheKey] {
		return try await self.storage.allKeys()
	}

	/// Returns the date of creation for the object represented by the ``CacheKey``, if it exists.
	/// - Parameters:
	///   - key: A ``CacheKey`` for matching an `Object`.
	/// - Returns: The creation date, or `nil` if the key is missing.
	public func createdAt(forKey key: CacheKey) async throws -> Date? {
		return try await self.storage.createdAt(key: key)
	}

	/// Returns the modification date for the object represented by the ``CacheKey``, if it exists.
	/// - Parameters:
	///   - key: A ``CacheKey`` for matching an `Object`.
	/// - Returns: The modification date, or `nil` if the key is missing.
	public func updatedAt(forKey key: CacheKey) async throws -> Date? {
		return try await self.storage.updatedAt(key: key)
	}
}
