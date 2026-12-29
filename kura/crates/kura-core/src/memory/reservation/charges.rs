/// Use at most the bytes held by the first pool, and charge the remainder separately.
pub(super) fn split(requested: usize, held_first: usize) -> (usize, usize) {
    let first = if requested < held_first {
        requested
    } else {
        held_first
    };
    (first, requested - first)
}
