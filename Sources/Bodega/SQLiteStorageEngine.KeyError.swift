public extension SQLiteStorageEngine {
	enum KeyError: Error, Equatable {
		/// The key contains a U+0000 character that SQLite.swift would truncate.
		case embeddedNUL
	}
}
