pub(crate) fn version_key(version: u64) -> u64 {
    u64::MAX - version
}

/// The exclusive version-key ceiling. Zero starts above the entire prefix.
pub(crate) fn ascending_ceiling(from: u64) -> Option<u64> {
    if from == 0 {
        None
    } else {
        Some(version_key(from - 1))
    }
}

/// RocksDB's reverse seek includes the start key. Resume strictly below it.
pub(crate) fn before_cursor(order: Option<std::cmp::Ordering>) -> bool {
    matches!(order, None | Some(std::cmp::Ordering::Less))
}
