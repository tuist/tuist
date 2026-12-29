# RustFS image

`ghcr.io/tuist/rustfs:<tag>-tuist.<n>` is upstream's `rustfs/rustfs` image for
the tag in `source.env` with `/usr/bin/rustfs` rebuilt from that tag plus
`patches/`. Everything else (user, entrypoint, bundled `rc`) is upstream's.
`.github/workflows/rustfs-image.yml` builds it, runs the patches' tests,
and publishes from `main`. Tags are immutable: bump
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

- `0002-tls-second-listener.patch`: `RUSTFS_TLS_LISTENER_ADDRESS` (such as
  `:9443`) and `RUSTFS_TLS_LISTENER_PATH` (a directory holding
  `rustfs_cert.pem` and `rustfs_key.pem`) start a second S3 listener that
  serves TLS, while the main listener keeps serving plaintext. Clients move
  to TLS one at a time, with no extra proxy hop, and the main port closes
  later. Unset, nothing changes. Startup refuses only one of the two
  variables, or a TLS address that overlaps the S3 or console port. The
  listener reloads its certificate like `RUSTFS_TLS_PATH` does, and rustls
  (aws-lc-rs, `prefer-post-quantum`) offers X25519MLKEM768 first. Upstream has
  no equivalent; keep this patch until RustFS can serve both on one port or
  every client uses TLS.

`infra/helm/shard-storage-rustfs` uses the image where `snapshots.shardedQuota`
is set (see its README).
