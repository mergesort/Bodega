# Using ObjectStorage

``ObjectStorage`` serves as a unified layer over ``StorageEngine``, allowing you to work with type-safe Swift models rather than `Data`.

## Overview

The ``StorageEngine`` protocol defines operations such as `read(key:)`, `write(_:key:)`, and `remove(key:)`. See <doc:Using-StorageEngines> for details.

As Swift developers we're used to interacting with higher-level types rather than `Data`. Our apps include types such as `String`, `URL`, or custom models such as `Note` or `Article`. ``ObjectStorage`` allows you to read, store, and delete Swift objects, that way you don't have to think about the underlying data.

## Setting Up ObjectStorage

The relationship between ``ObjectStorage`` and ``StorageEngine`` is that an ``ObjectStorage`` is initialized with a ``StorageEngine``, but the API you'll be interacting does not change no matter which ``StorageEngine`` you choose. This is very powerful because it gives us one API to work with no matter if we're saving files to disk, reading objects from a database, or even downloading models from CloudKit. To achieve this we have only one requirement for our model, it must conform to `Codable`. ``ObjectStorage`` requires `Codable` conformance so we can serialize items to their data storage, or even send them over the network.

```swift
let articlesStorage = ObjectStorage<Article>(
	storage: SQLiteStorageEngine.default(appendingPath: "Articles")
)
```

Use `try await` when you read an object. If the key is missing, `object(forKey:)` returns `nil`. If the storage engine can't read the data or the decoder can't turn it into an `Article`, the method throws. Collection reads such as `allObjects()` also throw if any object fails to decode.

```swift
let key = CacheKey("how-to-learn-swift")
let article = Article(title: "How To Learn Swift", text: "... and then you practice for years")

try await articlesStorage.store(article, forKey: key)

let savedArticle = try await articlesStorage.object(forKey: key)
```
