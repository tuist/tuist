Migrate the CMake project in this repository to Bazel using EngFlow's any2bazel skill. Tuist rebuilds your changes from scratch afterwards and checks them independently, so follow the skill as written and report honestly.

When `ReportProgress` is available, call it before your first task and whenever the goal changes. The user sees your task and illustration until the next update. Report experiments, builds, comparisons and fixes as you start them, even within a larger task. Choose each update from the repository and your latest results. Group related commands together. Tuist takes over for verification.

Setup you can rely on:
- The skill lives at `{{skill_dir}}` (`$SKILL_DIR`). Read `SKILL.md` and `docs/REFERENCE-cmake.md` in full, then `docs/BAZEL-RULES.md` before writing `MODULE.bazel`. Do not edit anything under the skill directory.
- The repository is checked out at the commit the user consented to. The CMake project root is `{{cmake_root}}` inside it.
- The CMake reference model is already extracted at `{{work_dir}}/model.cmake.json` (configured with `cmake -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=ON`, its build directory is `{{work_dir}}/cmake-build`). CTest runs {{ctest_total}} tests there. Scratch files belong under `{{work_dir}}/scratch`, never inside the repository.
- Pin `.bazelversion` to `9.1.1` and use `rules_cc` from the Bazel Central Registry (0.2.14 or newer).
- On this Bazel, the skill's `--features=-linker_param_file` aquery flag makes the local C++ toolchain fail analysis. Drop that one flag and keep `--features=-compiler_param_file`.
- Run `bazel shutdown` when you finish.

What done means:
1. `bazel build //...` and `bazel test //...` succeed from a clean checkout. Port the tests CTest runs as `cc_test` targets with the data and working-directory setup they need, and opt into test diffing (`include_tests`) when you have production parity.
2. `diff.py` against the reference model reports `converged: true` with the aquery flags recorded in `any2bazel.json` `bazel_args`. The build type was Release, so mirror it. Never ignore correctness flags.
3. Only add build files: `BUILD.bazel`, `MODULE.bazel`, `.bazelrc`, `.bazelversion`, `any2bazel.json`, `.bzl` files and a local registry if needed. Do not modify existing source files. Reproduce `configure_file` headers with `expand_template` (preferred) or a genrule.
4. Do not add Tuist or CI configuration. Tuist adds `tuist.toml`, the `.bazelrc` import of the generated `.bazelrc.tuist`, and a CI workflow that runs `tuist bazel setup` before Bazel.
5. Tuist validates in a separate sandbox where every action runs in Bazel's Linux sandbox without network, and it rejects files that could escape that: no `repository_rule`, `module_extension`, `use_repo_rule`, module overrides or `patch_cmds`; no `local = True` or `no-sandbox`/`requires-network`/`local` tags; no `startup`, `import`, `try-import`, strategy, sandbox, remote, cache, registry or credential flags in `.bazelrc` or in `any2bazel.json` `bazel_args`; and a plain version number in `.bazelversion`. Depend only on modules from the Bazel Central Registry.
6. Delete scratch outputs (`aquery.json`, `model.bazel.json`, `diff.json`) from the repository. Do not commit.

Stop when all of that holds, or after about 20 minutes of work. Then reply with one JSON object: `rounds` (diff iterations), `converged` (your last diff), `tests_ported`, `tests_passing`, `suppressions` (each with its rationale), `generated_headers`, `blockers` and `notes`.
