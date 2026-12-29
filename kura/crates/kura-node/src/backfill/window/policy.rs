pub(super) fn horizon_slot(
    count: usize,
    ring_total: usize,
    margin_percent: usize,
) -> Option<usize> {
    if count == 0 || count < ring_total {
        return None;
    }
    // The configured margin is at most 100%. Widen before multiplying so a
    // valid percentage cannot overflow even when the count fits only in usize.
    let margin_segments = (count as u128 * margin_percent as u128 / 100) as usize;
    // Clamp a zero-sized margin to the newest segment's slot.
    let boundary = count - margin_segments;
    let last = count - 1;
    Some(if boundary < last { boundary } else { last })
}

pub(super) fn lower_bound(horizon: Option<u64>, watermark: Option<u64>) -> Option<u64> {
    match (horizon, watermark) {
        (Some(h), Some(w)) => Some(if h < w { w } else { h }),
        (bound, None) | (None, bound) => bound,
    }
}

pub fn capacity_complete(
    segment_count: usize,
    ring_total_segments: usize,
    next_evictee_stat_ms: Option<u64>,
    cursor_version_ms: u64,
) -> bool {
    if segment_count < ring_total_segments {
        return false;
    }
    match next_evictee_stat_ms {
        Some(evictee_stat) => evictee_stat >= cursor_version_ms,
        None => false,
    }
}
