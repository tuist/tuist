/*
 * ML-DSA-65 (FIPS 204) for the BEAM, backed by the vendored mldsa-native
 * sources in vendor/mldsa. The Makefile builds them in this compilation unit
 * with the parameter set fixed to 65, every mldsa-native symbol static, and
 * the randomized API compiled out: callers pass the signing randomness, so
 * the library needs no RNG of its own.
 */
#include <string.h>

#include <erl_nif.h>

#include "vendor/mldsa/mldsa_native.c"
#include "vendor/mldsa/mldsa_native.h"

#define PK_BYTES MLDSA_PUBLICKEYBYTES(65)
#define SK_BYTES MLDSA_SECRETKEYBYTES(65)
#define SIG_BYTES MLDSA_BYTES(65)

static ERL_NIF_TERM error(ErlNifEnv *env, const char *reason)
{
  return enif_make_tuple2(env, enif_make_atom(env, "error"),
                          enif_make_atom(env, reason));
}

static ERL_NIF_TERM ok(ErlNifEnv *env, ERL_NIF_TERM value)
{
  return enif_make_tuple2(env, enif_make_atom(env, "ok"), value);
}

/* keypair_from_seed(Seed) -> {ok, {PublicKey, SecretKey}} | {error, Reason} */
static ERL_NIF_TERM keypair_from_seed(ErlNifEnv *env, int argc,
                                      const ERL_NIF_TERM argv[])
{
  ErlNifBinary seed;
  ERL_NIF_TERM pk_term, sk_term;
  unsigned char *pk, *sk;
  (void)argc;

  if (!enif_inspect_binary(env, argv[0], &seed) ||
      seed.size != MLDSA_SEEDBYTES)
  {
    return error(env, "invalid_seed");
  }

  pk = enif_make_new_binary(env, PK_BYTES, &pk_term);
  sk = enif_make_new_binary(env, SK_BYTES, &sk_term);
  if (pk == NULL || sk == NULL)
  {
    return error(env, "out_of_memory");
  }

  if (mldsa_keypair_internal(pk, sk, seed.data) != 0)
  {
    return error(env, "keygen_failed");
  }

  return ok(env, enif_make_tuple2(env, pk_term, sk_term));
}

/* sign(SecretKey, Message, Context, Rnd) -> {ok, Signature} | {error, Reason}
 *
 * Pure ML-DSA.Sign (FIPS 204 Algorithm 2) with the 32-byte randomness `Rnd`
 * supplied by the caller: fresh random bytes give the hedged variant. */
static ERL_NIF_TERM sign(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
  ErlNifBinary sk, message, context, rnd;
  uint8_t prefix[MLD_DOMAIN_SEPARATION_MAX_BYTES];
  size_t prefix_len;
  ERL_NIF_TERM sig_term;
  unsigned char *sig;
  (void)argc;

  if (!enif_inspect_binary(env, argv[0], &sk) || sk.size != SK_BYTES)
  {
    return error(env, "invalid_secret_key");
  }
  if (!enif_inspect_binary(env, argv[1], &message) ||
      !enif_inspect_binary(env, argv[2], &context) ||
      !enif_inspect_binary(env, argv[3], &rnd) || rnd.size != MLDSA_RNDBYTES)
  {
    return enif_make_badarg(env);
  }

  prefix_len = mldsa_prepare_domain_separation_prefix(
      prefix, NULL, 0, context.data, context.size, MLD_PREHASH_NONE);
  if (prefix_len == 0)
  {
    return error(env, "invalid_context");
  }

  sig = enif_make_new_binary(env, SIG_BYTES, &sig_term);
  if (sig == NULL)
  {
    return error(env, "out_of_memory");
  }

  if (mldsa_signature_internal(sig, message.data, message.size, prefix,
                               prefix_len, rnd.data, sk.data, 0) != 0)
  {
    return error(env, "sign_failed");
  }

  return ok(env, sig_term);
}

/* verify(PublicKey, Message, Signature, Context) -> boolean()
 *
 * Pure ML-DSA.Verify (FIPS 204 Algorithm 3). Anything malformed, including a
 * key or signature of the wrong length, is a failed verification. */
static ERL_NIF_TERM verify(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[])
{
  ErlNifBinary pk, message, sig, context;
  (void)argc;

  if (!enif_inspect_binary(env, argv[0], &pk) ||
      !enif_inspect_binary(env, argv[1], &message) ||
      !enif_inspect_binary(env, argv[2], &sig) ||
      !enif_inspect_binary(env, argv[3], &context) || pk.size != PK_BYTES ||
      sig.size != SIG_BYTES)
  {
    return enif_make_atom(env, "false");
  }

  if (mldsa_verify(sig.data, message.data, message.size, context.data,
                   context.size, pk.data) == 0)
  {
    return enif_make_atom(env, "true");
  }

  return enif_make_atom(env, "false");
}

static ErlNifFunc nif_funcs[] = {
    {"keypair_from_seed", 1, keypair_from_seed, ERL_NIF_DIRTY_JOB_CPU_BOUND},
    {"sign_nif", 4, sign, ERL_NIF_DIRTY_JOB_CPU_BOUND},
    {"verify_nif", 4, verify, ERL_NIF_DIRTY_JOB_CPU_BOUND},
};

ERL_NIF_INIT(Elixir.MLDSA.NIF, nif_funcs, NULL, NULL, NULL, NULL)
