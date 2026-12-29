// Shared-ring prototype arithmetic, extracted by hax. The dispatcher checks
// the completion count before applying it to the transfer's own state.
pub fn bounded_count(available: u64, limit: u64) -> u64 {
    if available < limit { available } else { limit }
}

pub fn apply_drain(sent: u64, pending: u64, drained: u64) -> (u64, u64) {
    (sent + drained, pending - drained)
}
