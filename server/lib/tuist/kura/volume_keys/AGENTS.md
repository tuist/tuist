# Kura volume keys

Parent: `../AGENTS.md`. This boundary owns tenant-share envelopes, deterministic
volume passphrases and key-service sealing.

- Only `tuist_root` is implemented. Do not conflate a Tuist-managed root with
  organization-controlled CMEK.
- Authenticate/bind tenant, version and share position in every provider and
  verify exactly 32 plaintext bytes. Never put plaintext shares, roots or
  provider errors containing key material in telemetry/errors.
- Rewrap preserves shares byte-for-byte and commits with compare-and-swap only
  after verification. Do not hold DB locks during provider calls. Preserve existing
  versions for volumes and retain source roots for backup recovery.
- Adding/removing a share or rotating a compromised share requires a separate
  volume/keyslot migration. Rewrap alone does not remediate leaked plaintext.
- Issuance must stay independent of TLS terminators: TokenReview only for the
  audience derived from the request key, and seal with the pinned transport key
  plus volume id and key version as AAD. Never accept a key-independent audience.
- The hybrid v3 transport (`mlkem_public_key` in the request) must keep the
  ML-KEM key inside the audience hash and the combiner pinned to the vector the
  Go clients share. `MLKEM768` is encapsulate-only pure Elixir because the
  image's OpenSSL 3.0 has no ML-KEM; keep its Go-generated fixtures passing.
  The clients switch to v3 per environment (`KEY_TRANSPORT` from an
  unrendered ConfigMap); keep accepting
  v2 until every client in every environment runs strict `v3`
  (infra/kura-volumes-csi/security/key-management.md).
- Step 5 refuses v2 in both issuers through `TUIST_KEY_TRANSPORT_REQUIRE_V3`
  (`Environment.key_transport_require_v3?/0`), off by default and read only
  from the `<release>-server-overrides` ConfigMap, never a Helm value, so it
  reverts without a deploy. Refuse after authentication with 400
  `v2_transport_refused`, never 401: `v3-fallback` clients repeat over v2 only
  on 401.
- An already-mounted LUKS volume remains accessible after key-service denial.
  Never promise immediate revocation or protection against a privileged node.
- `Tuist.Sandboxes.NodeKeys` wraps Linux sandbox node keys
  (`sandbox_node_keys`) with the same `tuist_root` roots and transport keys.
  `Rotation` does not rewrap them yet: rewrap them before retiring a root, or
  every encrypted sandbox node loses its data on its next restart.
