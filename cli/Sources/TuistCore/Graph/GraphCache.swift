import Foundation
import TuistSupport
import TuistThreadSafe
import XcodeGraph

final class GraphCache<Key: Hashable, Value> {
    private let storage = ThreadSafe<[Key: Value]>([:])

    subscript(_ key: Key) -> Value? {
        get {
            storage.withValue { $0[key] }
        }
        set {
            storage.mutate { $0[key] = newValue }
        }
    }
}

/// A `GraphCache` keyed by integers and split into independently locked shards, for caches that many threads read and
/// write at once.
final class ShardedGraphCache<Value> {
    private static var shardCount: Int { 64 }
    private let shards = (0 ..< ShardedGraphCache.shardCount).map { _ in ThreadSafe<[Int: Value]>([:]) }

    subscript(_ key: Int) -> Value? {
        get {
            shards[shard(key)].withValue { $0[key] }
        }
        set {
            shards[shard(key)].mutate { $0[key] = newValue }
        }
    }

    private func shard(_ key: Int) -> Int {
        Int((UInt(bitPattern: key) &* 0x9E37_79B9_7F4A_7C15) >> 58)
    }
}
