//! A read-only mapping per open segment file, kept for as long as the file is
//! open, so that a resident blob can be sent without being read into a buffer
//! first.
//!
//! A page of a mapping that cannot be read from disk kills the process that
//! touches it, but only fails the call when the kernel does. So nothing may
//! look at the bytes of a slice from here: they are only for passing to a
//! socket write. Whoever needs to look at them finds the file with
//! [`mapped_source`] and reads it.

#[cfg(unix)]
use std::{
    collections::BTreeMap,
    os::{fd::AsRawFd as _, unix::fs::FileExt as _},
    sync::{RwLock, Weak},
};
use std::{io, sync::Arc};

use bytes::Bytes;

use crate::{io::PersistentFile, memory::MmapMemoryPermit};

/// Marks a request whose response may carry bytes straight from a mapped
/// segment. Only the plaintext Linux HTTP/2 writer installs it, because it
/// hands response bytes to the kernel without looking at them. A TLS
/// connection encrypts every byte in this process first, which reads a page
/// that cannot be read, so it maps nothing.
#[derive(Clone, Copy)]
pub struct MappedWrites;

/// Address space reserved per file. Segments grow while they are mapped, and
/// a mapping covers the growth as long as it lies within this length.
#[cfg(unix)]
const MAPPING_BYTES: usize = 4 * crate::constants::MAX_SEGMENT_BYTES as usize;

/// The mapping of one open file, which keeps it in the [`PersistentFile`].
#[cfg(unix)]
pub struct Mapping {
    base: usize,
}

/// This platform maps no segments.
#[cfg(not(unix))]
pub struct Mapping;

/// The mappings there are, by address.
#[cfg(unix)]
static MAPPINGS: RwLock<BTreeMap<usize, Weak<PersistentFile>>> = RwLock::new(BTreeMap::new());

/// The file behind a slice that came from a mapping.
#[cfg_attr(not(unix), allow(dead_code))]
pub struct MappedSource {
    file: Arc<PersistentFile>,
    /// Where the mapping starts in memory.
    base: usize,
}

impl MappedSource {
    /// Reads what `slice`, a part of this mapping, stands for from the file.
    pub fn read(&self, slice: &[u8], dst: &mut [u8]) -> io::Result<()> {
        #[cfg(unix)]
        {
            let offset = slice.as_ptr() as usize - self.base;
            self.file.as_std().read_exact_at(dst, offset as u64)
        }
        #[cfg(not(unix))]
        {
            let _ = (slice, dst);
            unreachable!("no segment is mapped on this platform")
        }
    }
}

/// Where `slice` is mapped from, or `None` when it is ordinary memory.
#[cfg(unix)]
pub fn mapped_source(slice: &[u8]) -> Option<MappedSource> {
    let address = slice.as_ptr() as usize;
    let mappings = MAPPINGS.read().expect("mappings lock poisoned");
    let (base, file) = mappings.range(..=address).next_back()?;
    if address - base >= MAPPING_BYTES {
        return None;
    }
    // A slice keeps its file, so this only fails for a file that is gone.
    let file = file.upgrade()?;
    Some(MappedSource { file, base: *base })
}

/// This platform maps no segments.
#[cfg(not(unix))]
pub fn mapped_source(_slice: &[u8]) -> Option<MappedSource> {
    None
}

#[cfg(unix)]
impl Mapping {
    fn new(file: &Arc<PersistentFile>) -> Option<Self> {
        // SAFETY: a fresh shared read-only mapping. Segments are append-only
        // and never truncated, and nothing looks at a page past the file's
        // end (see `resident_slice`).
        let base = unsafe {
            libc::mmap(
                std::ptr::null_mut(),
                MAPPING_BYTES,
                libc::PROT_READ,
                libc::MAP_SHARED | libc::MAP_NORESERVE,
                file.as_std().as_raw_fd(),
                0,
            )
        };
        if base == libc::MAP_FAILED {
            return None;
        }
        let base = base as usize;
        MAPPINGS
            .write()
            .expect("mappings lock poisoned")
            .insert(base, Arc::downgrade(file));
        Some(Self { base })
    }
}

/// Pages one residency probe asks about.
#[cfg(unix)]
const PROBE_PAGES: usize = 256;

/// Whether every page under `slice`, which comes from a mapping, is in the
/// page cache right now. The kernel can take one back at any time after.
pub fn is_resident(slice: &[u8]) -> bool {
    #[cfg(unix)]
    {
        let Some(page_bytes) = crate::mmap::page_size() else {
            return false;
        };
        let end = slice.as_ptr() as usize + slice.len();
        let mut start = slice.as_ptr() as usize / page_bytes * page_bytes;
        let mut pages = [0_u8; PROBE_PAGES];
        while start < end {
            let bytes = (end - start).min(PROBE_PAGES * page_bytes);
            let used = bytes.div_ceil(page_bytes);
            // SAFETY: the pages belong to the mapping `slice` keeps alive, and
            // `pages` has a byte for each of them.
            let status = unsafe {
                libc::mincore(start as *mut libc::c_void, bytes, pages.as_mut_ptr().cast())
            };
            if status != 0 || pages[..used].iter().any(|page| page & 1 == 0) {
                return false;
            }
            start += bytes;
        }
        true
    }
    #[cfg(not(unix))]
    {
        let _ = slice;
        unreachable!("no segment is mapped on this platform")
    }
}

#[cfg(unix)]
impl Drop for Mapping {
    fn drop(&mut self) {
        MAPPINGS
            .write()
            .expect("mappings lock poisoned")
            .remove(&self.base);
        // SAFETY: slices keep the file, and so this mapping, alive.
        unsafe { libc::munmap(self.base as *mut libc::c_void, MAPPING_BYTES) };
    }
}

/// A range of a mapping, for as long as its file and memory permit are kept.
#[cfg(unix)]
struct MappedRange {
    _file: Arc<PersistentFile>,
    _permit: MmapMemoryPermit,
    address: usize,
    len: usize,
}

#[cfg(unix)]
impl AsRef<[u8]> for MappedRange {
    fn as_ref(&self) -> &[u8] {
        // SAFETY: `resident_slice` checks the range against the file's
        // extent, a committed range never changes or shrinks, and `_file`
        // keeps the mapping alive.
        unsafe { std::slice::from_raw_parts(self.address as *const u8, self.len) }
    }
}

/// The range `offset..offset + len` of the file, when all of it is in the
/// page cache, as a slice of the file's mapping. Such a slice is only for a
/// transport that passes it to a socket write (see [`MappedWrites`]).
#[cfg(unix)]
pub async fn resident_slice(
    file: &Arc<PersistentFile>,
    offset: u64,
    len: usize,
    permit: MmapMemoryPermit,
) -> Option<Bytes> {
    let offset = usize::try_from(offset).ok()?;
    let end = offset.checked_add(len)?;
    // Pages past the end of the file hold nothing, and reading one fails as
    // a page that cannot be read from disk does.
    if len == 0 || end > MAPPING_BYTES || end as u64 > file.as_std().metadata().ok()?.len() {
        return None;
    }
    let mapping = file.mapping.get_or_init(|| Mapping::new(file)).as_ref()?;
    let range = MappedRange {
        address: mapping.base + offset,
        _file: file.clone(),
        _permit: permit,
        len,
    };
    // The client chooses the length, so a long probe gives way to other tasks.
    for part in range
        .as_ref()
        .chunks(PROBE_PAGES * crate::mmap::page_size()?)
    {
        tokio::task::consume_budget().await;
        if !is_resident(part) {
            return None;
        }
    }
    Some(Bytes::from_owner(range))
}

/// This platform maps no segments.
#[cfg(not(unix))]
pub async fn resident_slice(
    _file: &Arc<PersistentFile>,
    _offset: u64,
    _len: usize,
    _permit: MmapMemoryPermit,
) -> Option<Bytes> {
    None
}
