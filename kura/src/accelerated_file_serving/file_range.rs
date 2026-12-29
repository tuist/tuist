/// Translate an artifact-relative range into offsets the kernel can represent.
pub(super) fn bounds(base: u64, start: u64, length: u64, max_offset: u64) -> Option<(u64, u64)> {
    if base > max_offset || start > max_offset - base {
        return None;
    }
    let first = base + start;
    if length > max_offset - first {
        return None;
    }
    Some((first, first + length))
}

pub(super) fn chunk(offset: u64, end: u64, limit: u64) -> u64 {
    let remaining = end - offset;
    if remaining < limit { remaining } else { limit }
}
