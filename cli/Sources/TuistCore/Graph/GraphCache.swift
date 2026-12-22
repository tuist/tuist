import Foundation
import TuistSupport
import TuistThreadSafe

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
