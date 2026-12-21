Migrate this repository to Bazel. Inspect its manifests, CI and tests to identify the build system, languages, targets and required toolchains. Reproduce the existing build and test suite. If a platform or dependency is unavailable, report the blocker instead of substituting a sample target or a trivial test.

When `ReportProgress` is available, call it before your first task and whenever the goal changes. The user sees your task and illustration until the next update. Report experiments, builds, comparisons and fixes as you start them, even within a larger task. Choose each update from the repository and your latest results. Group related commands together. Tuist takes over for verification.

Setup you can rely on:
- EngFlow's any2bazel skill lives at `{{skill_dir}}` (`$SKILL_DIR`). Read `SKILL.md`, the matching reference guide if available, and `docs/BAZEL-RULES.md`. If the skill lacks a frontend, use the project's own build instructions and the appropriate Bazel rules directly. Do not edit the skill.
- Pin `.bazelversion` to `9.1.1`. Keep scratch files under `{{work_dir}}/scratch`.
- {{reference}}
- Run `bazel shutdown` when you finish.

What done means:
1. `bazel build //...` and `bazel test //...` succeed from a clean checkout. Port the existing tests with their fixtures and working directories.
2. Preserve the original targets and build flags. When a reference model is available, iterate until `diff.py` reports `converged: true` with the aquery flags recorded in `any2bazel.json` `bazel_args`. Never ignore correctness flags.
3. Only add build files: `BUILD.bazel`, `MODULE.bazel`, `.bazelrc`, `.bazelversion`, `any2bazel.json`, `.bzl` files and a local registry if needed. Do not modify existing source files. Reproduce `configure_file` headers with `expand_template` (preferred) or a genrule.
4. Do not add Tuist or CI configuration. Tuist adds `tuist.toml`, the `.bazelrc` import of the generated `.bazelrc.tuist`, and a CI workflow that runs `tuist bazel setup` before Bazel.
5. Tuist validates in a separate sandbox where every action runs in Bazel's Linux sandbox without network, and it rejects files that could escape that: no `repository_rule`, `module_extension`, `use_repo_rule`, module overrides or `patch_cmds`; no `local = True` or `no-sandbox`/`requires-network`/`local` tags; no `startup`, `import`, `try-import`, strategy, sandbox, remote, cache, registry or credential flags in `.bazelrc` or in `any2bazel.json` `bazel_args`; and a plain version number in `.bazelversion`. Depend only on modules from the Bazel Central Registry.
6. Delete scratch outputs (`aquery.json`, `model.bazel.json`, `diff.json`) from the repository. Do not commit.

Stop when all of that holds, or after about 20 minutes of work. Then reply with one JSON object: `rounds` (diff iterations), `converged` (your last diff), `tests_ported`, `tests_passing`, `suppressions` (each with its rationale), `generated_headers`, `blockers` and `notes`.
