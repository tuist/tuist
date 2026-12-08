# MLDSA

ML-DSA-65 (FIPS 204) sign and verify for the server and Atlas, as a NIF over
[mldsa-native](https://github.com/pq-code-package/mldsa-native) v2.1.0. It
signs and verifies air-gapped license files (`Tuist.License`,
`Atlas.Licenses.Issuer`).

- It exists because `:crypto` offers `:mldsa65` only on OpenSSL 3.5+, which
  the bookworm images and mise's Ubuntu 24.04 Erlang lack. Once every image
  and CI runner links OpenSSL 3.5+, `:crypto` can replace it: keys are FIPS 204
  seeds and signatures use the empty context, as `:crypto` does.
- `c_src/vendor/` is upstream's `mldsa/` directory without `src/native`,
  `src/fips202/native` or `mldsa_native_asm.S` (the portable C backend only).
  Never edit it; to update, replace it with a release's files the same way.
- A failed NIF load must never stop a release from booting (embedded mode runs
  every `@on_load` at boot): `MLDSA.NIF` records the failure and `MLDSA`
  degrades (`available?/0` false, `{:error, :nif_not_loaded}`, `verify/4`
  false). Callers decide what that means for them.
- `test/mldsa_test.exs` checks against a signature OpenSSL 3.5 made from a
  fixed seed. Keep it when updating the vendored sources.
