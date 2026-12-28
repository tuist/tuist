# Account keys

`Tuist.AccountKeys` owns every account's key: its wrapped shares, their
providers and rotation. Kura volumes, sandbox archives and account secrets
derive their keys from it, each with a salt of its own.

- Never change a salt, an info string or the share AAD: they are part of
  what is already stored. The `kura-tenant-key/v1|` prefix, the
  `kura_tenant_keys` table and `TUIST_KURA_VOLUME_ROOT_KEYS` keep Kura's name
  for that reason.
- `tuist_root` is the only provider. A server without root keys must fail
  rather than wrap with its encryption key, which the processors hold too. Do
  not conflate a Tuist-managed root with organization-controlled CMEK.
- Authenticate/bind tenant, version and share position in every provider and
  verify exactly 32 plaintext bytes. Never put plaintext shares, roots or
  provider errors containing key material in telemetry/errors.
- Rewrap preserves shares byte-for-byte and commits with compare-and-swap only
  after verification. Do not hold DB locks during provider calls. Preserve existing
  versions for volumes and retain source roots for backup recovery.
- Adding/removing a share or rotating a compromised share requires a separate
  volume/keyslot migration. Rewrap alone does not remediate leaked plaintext.
