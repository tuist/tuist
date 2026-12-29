# Translations

`workflows/translations.yml` runs the released [tuist/l10n](https://github.com/tuist/l10n)
action after pushes to main and on manual dispatch from main. It translates the
sources declared in the existing `L10N.md` files and opens a single
`l10n/translations` PR when translations or locks change. Review and merge that PR;
the workflow never merges it automatically.

## Access

- Create a dedicated Atlas inference token bound to a profile that supports
  non-streaming OpenAI-compatible Chat Completions and strict JSON-schema array responses. Do not
  use Atlas's internal `inference` role token: its 1,200-token output cap is too
  small for whole gettext, Apple strings, and Android catalogs.
- Store that token as the GitHub repository secret `L10N_ATLAS_API_KEY`. Never put
  it in `L10N.md`, workflow inputs, artifacts, or logs.
- The workflow calls `https://atlas.tuist.dev/inference/v1/models` with bearer
  authentication to discover the token's allowed profile name. It writes that
  model into root `L10N.md` frontmatter for this run only; the action stages only
  generated translations and locks, not that temporary configuration change.
  Completions use the same base URL with `/chat/completions`.
- Enable **Allow GitHub Actions to create and approve pull requests** in the
  repository Actions settings. The job uses `GITHUB_TOKEN` with contents and
  pull-request write permissions. PRs created with this token do not trigger
  ordinary push/pull-request workflows; run review checks explicitly if needed.
- Disable the Glossia app's translation automation for this repository before
  enabling this workflow so two engines cannot write the same catalogs.

Atlas is only the inference relay. Translation memory comes from the
`l10n/translations-checkpoints` branch, which only the Tuist Translations App can
push; completed files remain reusable if another file later fails. The job sets
`cache-mode: none`, so the action's Actions cache steps do nothing: any job of a
main run can save that cache, and a restored archive can write any file on the
runner that holds the App's key. An unfinished file therefore starts over.

Translations reach main without review, so the server never trusts them as HTML.
Render one that carries markup or links with `TuistWeb.Helpers.TranslatedHTML`,
never with `raw/1`.
Optional translation caching through Struo is disabled in this workflow; root
`struo.toml` remains the Atlas application's build-cache configuration and is not
reused for translations. The completion timeout defaults to 600 seconds and can
be overridden with `L10N_REQUEST_TIMEOUT_SECONDS`.

The workflow enables `L10N_STRUCTURED_OUTPUT=true` for Atlas to constrain each
response to the requested batch length. l10n still validates the response and
catalog before accepting it; existing validated memory remains reusable.

On translation failure, the workflow retains the plan and validated unit-cache
JSON as a seven-day diagnostic artifact. These contain only translations of this
public repository's sources, not provider credentials. Together with the checked
out commit and logged restored-cache key, they allow reproducing the missing-unit
batches without discarding successful translation memory.

## Lock migration and manual edits

The original `.glossia/` locks move byte-for-byte to `.10n/`. Their output hashes,
protection state, provenance, and unknown metadata remain intact. No translation
is accepted as a new baseline merely because its lock moved. `.l10n/` contains
disposable local memory and reports and is ignored by Git.

l10n's engine fingerprint differs from Glossia's, so the first run invalidates
the old inputs and can retranslate every configured output. It refuses to replace
an output whose bytes differ from the recorded hash when inputs are stale, or
whose protection state is active. Reconcile such a conflict explicitly; do not
delete locks or replace their hashes just to make CI pass. Locks for removed
sources remain in the migration so l10n can check ownership and manual edits
before pruning their outputs.

## Reruns

Each successful workflow run repeats `l10n translate` in a fresh worktree of the
generated branch without an API credential or local memory, and asserts zero
changed paths, translated units, and cached units. This checks lock reuse, not
just a warm translation cache.

After a successful run, dispatch the full workflow with `verified_model` set to
the resolved Atlas alias (currently `Translator`). This mode supplies no provider
credential to either profile resolution or translation, makes no model-discovery
request, and requires the first pass to report zero changed paths, translated
units, and cached units too. A stale or incorrect alias fails rather than making
completions. Leave this input empty for normal translation runs.

The l10n action restores an open translation PR's outputs and locks before
translating. Its isolated three-way merge preserves newer main changes and
rejects ownership changes or conflicts without modifying the checkout. Restored
paths, including deletions, are included when updating the PR. An unchanged fresh
rerun can therefore reuse pending locks without new completion calls, even before
the PR is merged. Keep terminology and voice corrections in `L10N.md` or
`L10N/<locale>.md`; the action maintains the translation branch.
