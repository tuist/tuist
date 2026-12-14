# RustFS image

`ghcr.io/tuist/rustfs:<tag>-tuist.<n>` is upstream's `rustfs/rustfs` image for
the tag in `source.env` with `/usr/bin/rustfs` rebuilt from that tag plus
`patches/`. Everything else (user, entrypoint, bundled `rc`) is upstream's.
`.github/workflows/rustfs-image.yml` builds it, runs the patched quota
module's tests, and publishes from `main`. Tags are immutable: bump
`TUIST_BUILD` for any change.

## Patches

- `0001-quota-refill-recheck.patch`: under the sharded quota protocol (v2),
  concurrent first uploads to one shard could each refill its credit, and
  the extra grants stranded part of the limit, so a bucket under its quota
  answered "Bucket quota exceeded". The refill now rechecks, under the
  allocator lock, that the shard's grants are still the ones the caller saw.
  Upstream's fix is rustfs commit 82b98976 ("reclaim stranded v2 shard
  credits"), which also reclaims credit already stranded; drop this patch and
  this image for the first upstream release that contains it. Until then, up
  to one shard's share of the limit can stay unusable until a restart when a
  bucket is nearly full.

`infra/helm/shard-storage-rustfs` uses the image where `snapshots.shardedQuota`
is set (see its README).
