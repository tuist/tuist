# Kura volume keys

Parent: `../AGENTS.md`. This boundary owns deterministic volume
passphrases and key-service sealing. The account keys they derive from are in
`../../account_keys/AGENTS.md`.

- Issuance must stay independent of TLS terminators: TokenReview only for the
  audience derived from the request key, and seal with the pinned transport key
  plus volume id and key version as AAD. Never accept a key-independent audience.
- The hybrid v3 transport (`mlkem_public_key` in the request) is the only
  transport in both issuers. It must keep the ML-KEM key inside the audience
  hash and the combiner pinned to the vector the Go clients share. `MLKEM768`
  is encapsulate-only pure Elixir because the image's OpenSSL 3.0 has no
  ML-KEM; keep its Go-generated fixtures passing.
- A request without `mlkem_public_key` is refused after authentication with
  400 `v2_transport_refused`, never 401: older clients retried over v2 on 401
  (infra/kura-volumes-csi/security/key-management.md).
- An already-mounted LUKS volume remains accessible after key-service denial.
  Never promise immediate revocation or protection against a privileged node.
- `Tuist.Sandboxes.NodeKeys` wraps Linux sandbox node keys
  (`sandbox_node_keys`) with the same `tuist_root` roots and transport keys.
  `Rotation` does not rewrap them yet: rewrap them before retiring a root, or
  every encrypted sandbox node loses its data on its next restart.
