//! What the eviction cascade does with one reverse row (`blob_ref/{blob}\0{entry}`)
//! of a blob it is evicting. Kept free of I/O so `laws/` can prove that each
//! entry kept for on-demand backfill is read at most once per eviction chunk, and
//! that the cascade removes exactly the entries it removed when it re-read them for
//! every row. The row itself is deleted whatever this decides.

/// What the cascade already decided about an entry since its last commit.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub(crate) enum Memo {
    Unseen,
    Cascaded,
    Kept,
}

/// The entry a reverse row names, as one read of its manifest and bytes found it.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub(crate) enum EntryRead {
    /// No manifest: the row was stale.
    Missing,
    /// Not a REAPI action-cache entry.
    NotActionCache,
    /// Another region wrote it and a module lookup may backfill it.
    OtherRegion,
    /// Written here, or never backfilled, but its inline bytes are gone.
    LocalWithoutBytes,
    /// Written here, or never backfilled, with bytes to decode.
    Local,
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub(crate) enum RowStep {
    /// Delete only the row.
    RowOnly,
    /// Leave the entry for the read-time gate and remember it until the next commit.
    Keep,
    /// Decode the entry and cascade it if it still references the evicted blob.
    Decode,
}

/// Only an entry the cascade has not decided on since its last commit is read.
pub(crate) fn needs_read(memo: Memo) -> bool {
    matches!(memo, Memo::Unseen)
}

/// An entry a module lookup may backfill stays whether or not it still references
/// this blob, so it is kept before its bytes are decoded.
pub(crate) fn step(entry: EntryRead) -> RowStep {
    match entry {
        EntryRead::Missing | EntryRead::NotActionCache | EntryRead::LocalWithoutBytes => {
            RowStep::RowOnly
        }
        EntryRead::OtherRegion => RowStep::Keep,
        EntryRead::Local => RowStep::Decode,
    }
}
