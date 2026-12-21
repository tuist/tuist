#!/usr/bin/env python3
"""Zero to Bazel pipeline, run inside a migration's executors.

  pipeline.py reference <repo> <work>   agent sandbox: inspect the original project
  pipeline.py collect   <repo> <work>   agent sandbox: the agent's changes, for the server to check
  pipeline.py validate  <repo> <work>   validation sandbox: Tuist's checks of the files it accepted

<repo> is a git checkout of the consented commit (ZTB_BASE_SHA) and <work>
scratch space outside it. Progress is printed as one `ZTB {json}` line per
step change; the server persists those and nothing else from this output.

Once the agent ran, nothing in its sandbox is trusted, this script included:
collect only writes <work>/changes.json, which the server checks itself. The
files it accepts go to <work>/migration.json in a second, fresh sandbox that
the agent never touched, where validate builds its own reference,
writes the files into fresh checkouts and runs every Bazel action in Bazel's
Linux sandbox (no network, read-only home, no inherited environment), so the
agent's files reach neither this script, its output nor its credentials.

Remote cache settings for validate: ZTB_REMOTE_CACHE, ZTB_INSTANCE_NAME and
ZTB_REMOTE_HEADERS (one `name=value` header per line).
"""
import json, os, re, shutil, subprocess, sys, time

SKILL = os.environ.get("ZTB_SKILL_DIR", "/opt/any2bazel")
BAZEL = os.environ.get("ZTB_BAZEL", "bazel")
SCRATCH = re.compile(
    r"(^|/)(bazel-[^/]+|model\.[^/]*\.json|aquery[^/]*\.json|diff[^/]*\.json|MODULE\.bazel\.lock|\.claude/|\.agent[^/]*)"
)
# Every action runs sandboxed; these come after the files' own flags, so they win.
SANDBOXED = ["--spawn_strategy=linux-sandbox", "--sandbox_default_allow_network=false",
             "--incompatible_strict_action_env"]


def emit(step, state, **detail):
    print("ZTB " + json.dumps({"step": step, "state": state, **detail}), flush=True)


def sh(cmd, log, cwd=None, timeout=3600, env=None):
    started = time.time()
    with open(log, "w") as f:
        try:
            rc = subprocess.run(cmd, cwd=cwd, stdout=f, stderr=subprocess.STDOUT, timeout=timeout,
                                env={**os.environ, **(env or {})}).returncode
        except subprocess.TimeoutExpired:
            rc = 124
    return rc, round(time.time() - started, 1)


def git(repo, *args):
    return subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True)


def cmake_root(repo):
    if os.path.exists(f"{repo}/CMakeLists.txt"):
        return "."
    if any(os.path.isfile(f"{repo}/{name}") for name in (
            "Makefile", "Cargo.toml", "package.json", "pom.xml", "go.mod", "pyproject.toml",
            "build.gradle", "build.gradle.kts", "Package.swift", "meson.build")):
        return None
    subs = [d for d in sorted(os.listdir(repo)) if os.path.exists(f"{repo}/{d}/CMakeLists.txt")]
    return subs[0] if len(subs) == 1 else None


def source_files(repo):
    tracked = git(repo, "ls-files", "-z")
    tracked.check_returncode()
    return [p for p in tracked.stdout.split("\0")
            if re.search(r"\.(c|cc|cpp|cxx|m|mm|swift|go|rs|java|kt|scala|py|[cm]?[jt]sx?|cs|ex|exs|rb|zig|s|f90|dart|hs|ml|lua|php|sh)$", p, re.I)
            and os.path.isfile(f"{repo}/{p}") and not os.path.islink(f"{repo}/{p}")]


def reference(repo, work):
    emit("reference", "running")
    sub = cmake_root(repo)
    if sub is None:
        sources = source_files(repo)
        with open(f"{work}/reference.json", "w") as f:
            json.dump({"sources": sources}, f)
        emit("reference", "pass", sources=len(sources))
        return 0
    build = f"{work}/cmake-build"
    os.makedirs(f"{build}/.cmake/api/v1/query", exist_ok=True)
    open(f"{build}/.cmake/api/v1/query/codemodel-v2", "w").close()
    args = ["-DCMAKE_BUILD_TYPE=Release", "-DBUILD_TESTING=ON"]
    rc, _ = sh(["cmake", "-S", f"{repo}/{sub}", "-B", build, *args], f"{work}/cmake-configure.log")
    if rc == 0:
        rc, _ = sh(["cmake", "--build", build, "-j", str(os.cpu_count() or 4)], f"{work}/cmake-build.log")
    if rc != 0:
        emit("reference", "fail", reason="cmake_build_failed")
        return 1
    sh(["ctest", "--output-on-failure", "-j", str(os.cpu_count() or 4)], f"{work}/ctest.log", cwd=build)
    tests = re.search(r"(\d+) tests? failed out of (\d+)", open(f"{work}/ctest.log").read())
    rc, _ = sh(["python3", f"{SKILL}/scripts/extract_cmake.py", build, repo, f"{work}/model.cmake.json"],
               f"{work}/extract.log")
    if rc != 0:
        emit("reference", "fail", reason="reference_extraction_failed")
        return 1
    targets = len(json.load(open(f"{work}/model.cmake.json")).get("targets", {}))
    json.dump({"cmake_root": sub, "ctest_total": int(tests.group(2)) if tests else 0},
              open(f"{work}/reference.json", "w"))
    emit("reference", "pass", cmake_root=sub, targets=targets, tests=int(tests.group(2)) if tests else 0)
    return 0


def spawns(path):
    if not os.path.exists(path):
        return []
    text, dec, i, items = open(path).read(), json.JSONDecoder(), 0, []
    while i < len(text):
        while i < len(text) and text[i].isspace():
            i += 1
        if i >= len(text):
            break
        obj, i = dec.raw_decode(text, i)
        items.append(obj)
    return items


def collect(repo, work):
    """The working tree's changes against the consented commit, so an agent's commits count too.

    A path that isn't a regular text file (a symlink, a submodule, binary) is
    reported with no content, which the server rejects.
    """
    git(repo, "add", "-A", "-N", ".")
    fields = git(repo, "diff", "-z", "--raw", "--no-renames", "--no-ext-diff", "--no-textconv",
                 os.environ["ZTB_BASE_SHA"]).stdout.split("\0")
    changed, deleted = {}, []
    for meta, path in zip(fields[0::2], fields[1::2]):
        if not meta.startswith(":") or SCRATCH.search(path):
            continue
        parts = meta.split()
        if parts[-1] == "D":
            deleted.append(path)
            continue
        full, content = os.path.join(repo, path), None
        if parts[1] in ("100644", "100755") and os.path.isfile(full) and not os.path.islink(full):
            try:
                content = open(full, encoding="utf-8").read()
            except (OSError, UnicodeDecodeError):
                pass
        changed[path] = content
    with open(f"{work}/changes.json", "w") as f:
        json.dump({"changed": changed, "deleted": deleted}, f)
    return 0


def cmake_parity(a, ou_a, work, model, cfg, bazel_args, ref):
    with open(f"{work}/aquery.json", "w") as f:
        rc = subprocess.run([BAZEL, f"--output_user_root={ou_a}", "aquery",
                             'mnemonic("CppCompile|ObjcCompile|CppLink|CppArchive", //...)',
                             "--features=-compiler_param_file", *bazel_args, "--output=jsonproto"],
                            cwd=a, stdout=f, stderr=open(f"{work}/aquery.log", "w")).returncode
    converged, errors = False, None
    if rc == 0:
        subprocess.run(["python3", f"{SKILL}/scripts/extract_bazel.py", f"{work}/aquery.json", a,
                        f"{work}/model.bazel.json"], capture_output=True)
        cfg_args = [f"{a}/any2bazel.json"] if cfg else []
        d = subprocess.run(["python3", f"{SKILL}/scripts/diff.py", model, f"{work}/model.bazel.json", *cfg_args],
                           capture_output=True, text=True)
        try:
            dj = json.loads(d.stdout)
            converged = dj.get("converged") is True
            errors = sum(1 for x in dj.get("discrepancies", []) if x.get("severity") == "error")
        except ValueError:
            pass
    emit("parity", "pass" if converged else "fail", differences=errors)
    if not converged:
        return None
    pre = "" if ref["cmake_root"] == "." else ref["cmake_root"].rstrip("/") + "/"
    lib_srcs = sorted({i for t in json.load(open(model))["targets"].values() if t.get("kind", "").endswith("library")
                       for x in t.get("actions", []) if x.get("mnemonic") == "CppCompile"
                       for i in x.get("inputs", []) if re.search(r"\.(c|cc|cpp)$", i)})
    return next((pre + s for s in lib_srcs if not os.path.isabs(s) and os.path.exists(f"{a}/{pre}{s}")
                 and not re.search(r"test|fuzz|example|bench", s, re.I)), None)


def source_parity(sources, actions):
    inputs = {i["path"] for action in actions for i in action.get("inputs", [])}
    missing = set(sources) - inputs
    emit("parity", "pass" if sources and not missing else "fail", sources=len(sources), missing=len(missing))
    if missing:
        return None
    return next((s for s in sources if not re.search(
        r"(^|[./_-])(tests?|specs?|examples?|bench|fuzz)([./_-]|$)|Test\.", s)), None)


def validate(repo, work):
    if reference(repo, work) != 0:
        return 1
    ref = json.load(open(f"{work}/reference.json"))
    model = f"{work}/model.cmake.json"
    files = json.load(open(f"{work}/migration.json"))
    base = os.environ["ZTB_BASE_SHA"]

    def fresh(dst, ou):
        # A retried validation must not reuse local actions from its previous attempt.
        if os.path.isdir(ou):
            shutdown(dst, ou)
            shutil.rmtree(ou)
        shutil.rmtree(dst, ignore_errors=True)
        subprocess.run(["git", "clone", "-q", "--no-local", repo, dst], check=True)
        subprocess.run(["git", "checkout", "-q", base], cwd=dst, check=True)
        for path, content in files.items():
            full = os.path.join(dst, path)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w", encoding="utf-8") as f:
                f.write(content)

    def bazel(root, ou, *args, log):
        return sh([BAZEL, f"--output_user_root={ou}", *args], f"{work}/{log}", cwd=root)

    def shutdown(root, ou):
        subprocess.run([BAZEL, f"--output_user_root={ou}", "shutdown"], cwd=root, capture_output=True)

    a, ou_a = f"{work}/a", f"{work}/ou-a"
    fresh(a, ou_a)
    cfg = json.load(open(f"{a}/any2bazel.json")) if os.path.exists(f"{a}/any2bazel.json") else {}
    bazel_args = cfg.get("bazel_args", [])
    nocache = ["--noremote_accept_cached", "--disk_cache=", "--remote_cache=", *SANDBOXED]

    emit("build", "running")
    generic = "sources" in ref
    record = [f"--execution_log_json_file={work}/build.json"] if generic else []
    rc, s = bazel(a, ou_a, "build", "//...", *bazel_args, *nocache, *record, log="build.log")
    emit("build", "pass" if rc == 0 else "fail", seconds=s)
    if rc != 0:
        return 1

    emit("test", "running")
    rc, _ = bazel(a, ou_a, "test", "//...", *bazel_args, *nocache, "--test_output=errors", log="test.log")
    log = open(f"{work}/test.log").read()
    m = re.search(r"Executed (\d+) out of (\d+) tests?", log)
    passed = re.search(r"(\d+) tests? pass", log)
    executed = int(m.group(1)) if m else 0
    tests_ok = rc == 0 and executed > 0
    emit("test", "pass" if tests_ok else "fail",
         passed=int(passed.group(1)) if passed else 0, total=int(m.group(2)) if m else 0,
         cmake_tests=ref.get("ctest_total", 0))
    if not tests_ok:
        shutdown(a, ou_a)
        return 1

    emit("parity", "running")
    if generic:
        control = source_parity(ref["sources"], spawns(f"{work}/build.json"))
    else:
        control = cmake_parity(a, ou_a, work, model, cfg, bazel_args, ref)

    # A broken source must break the build, not just appear in an input list.
    emit("control", "running")
    if control:
        original = open(f"{a}/{control}", "rb").read()
        open(f"{a}/{control}", "ab").write(b"\nztb_control !!!\n" if generic else b"\n#error ztb_control\n")
        rc, _ = bazel(a, ou_a, "build", "//...", "--keep_going", *bazel_args, *nocache, log="control.log")
        broke = rc not in (0, 124) and (os.path.basename(control) if generic else "ztb_control") in open(f"{work}/control.log").read()
        open(f"{a}/{control}", "wb").write(original)
        if broke:
            emit("control", "pass", file=control)
        else:
            emit("control", "fail", reason="broken_source_did_not_break_build")
    else:
        emit("control", "fail", reason="no_production_source")
    shutdown(a, ou_a)
    if not control or not broke:
        return 1

    # Remote cache: producer uploads, a fresh consumer at another path with an empty
    # output root and uploads off must get every action from the cache, and a
    # changed library source must miss for that compile.
    emit("cache", "running", phase="producer")
    remote = [f"--remote_cache={os.environ['ZTB_REMOTE_CACHE']}",
              f"--remote_instance_name={os.environ['ZTB_INSTANCE_NAME']}", "--disk_cache=",
              "--remote_cache_compression=true", *SANDBOXED]
    remote += [f"--remote_header={h}" for h in os.environ.get("ZTB_REMOTE_HEADERS", "").splitlines() if h]
    p, ou_p = f"{work}/producer", f"{work}/ou-p"
    fresh(p, ou_p)
    rc, _ = bazel(p, ou_p, "build", "//...", *bazel_args, *remote, log="producer.log")
    shutdown(p, ou_p)
    if rc != 0:
        emit("cache", "fail", reason="producer_failed")
        return 1

    emit("cache", "running", phase="consumer")
    c, ou_c = f"{work}/consumer", f"{work}/ou-c"
    fresh(c, ou_c)
    consumer = [*remote, "--remote_upload_local_results=false"]
    rc, _ = bazel(c, ou_c, "build", "//...", *bazel_args, *consumer,
                  f"--execution_log_json_file={work}/consumer.json", log="consumer.log")
    cons = spawns(f"{work}/consumer.json") if rc == 0 else []
    hits = sum(1 for x in cons if x.get("runner") == "remote cache hit")
    missed = False
    if rc == 0 and control:
        emit("cache", "running", phase="mutation", hits=hits, actions=len(cons))
        open(f"{c}/{control}", "a").write("\n\n" if generic else "\n/* ztb cache probe */\n")
        rc2, _ = bazel(c, ou_c, "build", "//...", *bazel_args, *consumer,
                       f"--execution_log_json_file={work}/mutated.json", log="mutated.log")
        changed = [x for x in (spawns(f"{work}/mutated.json") if rc2 == 0 else [])
                   if (generic or x.get("mnemonic") == "CppCompile")
                   and any(i.get("path") == control for i in x.get("inputs", []))]
        missed = bool(changed) and all(x.get("runner") != "remote cache hit" for x in changed)
    shutdown(c, ou_c)
    ok = rc == 0 and cons and hits == len(cons) and missed
    emit("cache", "pass" if ok else "fail", hits=hits, actions=len(cons), changed_file_missed=missed)
    return 0 if ok else 1


if __name__ == "__main__":
    command, repo, work = sys.argv[1], os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3])
    os.makedirs(work, exist_ok=True)
    sys.exit({"reference": reference, "collect": collect, "validate": validate}[command](repo, work))
