# Tuist's own checks (server/priv/docs/en/guides/features/checks.md).
# Atlas and Luft still build with the Struo release and
# the struo.toml they pin, which ignore this file.
infrastructure(name = "tuist", kind = "tuist", url = "https://staging.tuist.dev", account = "tuist", project = "tuist")

use_infrastructure(cache = {"provider": "tuist"})

LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}

# The versions the mldsa checks run with, so that a new one runs them again.
# A target inside a directory can't name a file at the root as a source.
genrule(
    name = "beam-versions",
    srcs = ["mise.toml"],
    outs = ["beam-versions.txt"],
    cmd_bash = "grep -E '^ *.?(elixir|erlang).? *=' $(location mise.toml) > $@",
)

def mldsa():
    # Cached on its inputs, so a change elsewhere doesn't run it again.
    genrule(
        name = "checks",
        srcs = glob(["lib/**", "c_src/**", "test/**"]) + [
            ".formatter.exs",
            "Makefile",
            "checks.sh",
            "mix.exs",
            "mix.lock",
        ],
        # The bare name: Struo ignores `//:beam-versions` here.
        tools = ["beam-versions"],
        outs = ["checks.log"],
        cmd_bash = "bash $(location checks.sh) && touch $@",
    )

directory("mldsa", mldsa)

MLDSA = [{"target": "mldsa/checks", "verb": "build", "configuration": LINUX}]

trigger(
    id = "mldsa",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/main"]},
    invoke = MLDSA,
)

trigger(
    id = "mldsa-main",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = MLDSA,
)

def e2e_tools_targets():
    genrule(name = "mise", srcs = ['mise.txt', 'run.sh'], outs = ["mise.out"], cmd_bash = "bash $(location run.sh) mise 1 $@ 0 $(location mise.txt)")
    genrule(name = "protoc", srcs = ['protoc.txt', 'run.sh'], outs = ["protoc.out"], cmd_bash = "bash $(location run.sh) protoc 1 $@ 0 $(location protoc.txt)")
directory("checks-e2e/tools", e2e_tools_targets)

def e2e_noora_targets():
    genrule(name = "tokens", srcs = ['tokens.txt', 'run.sh'], outs = ["tokens.out"], cmd_bash = "bash $(location run.sh) tokens 3 $@ 0 $(location tokens.txt)")
    genrule(name = "lib", srcs = ['lib.txt', 'run.sh', 'checks-e2e/tuist_common/lib', 'checks-e2e/noora/tokens'], outs = ["lib.out"], cmd_bash = "bash $(location run.sh) lib 4 $@ 0 $(location lib.txt)")
    genrule(name = "js", srcs = ['js.txt', 'run.sh', 'checks-e2e/noora/tokens'], outs = ["js.out"], cmd_bash = "bash $(location run.sh) js 4 $@ 0 $(location js.txt)")
directory("checks-e2e/noora", e2e_noora_targets)

def e2e_proto_targets():
    genrule(name = "events", srcs = ['events.txt', 'run.sh', 'checks-e2e/tools/protoc'], outs = ["events.out"], cmd_bash = "bash $(location run.sh) events 3 $@ 0 $(location events.txt)")
    genrule(name = "cache", srcs = ['cache.txt', 'run.sh', 'checks-e2e/tools/protoc'], outs = ["cache.out"], cmd_bash = "bash $(location run.sh) cache 2 $@ 0 $(location cache.txt)")
directory("checks-e2e/proto", e2e_proto_targets)

def e2e_tuist_common_targets():
    genrule(name = "lib", srcs = ['lib.txt', 'run.sh', 'checks-e2e/tools/mise'], outs = ["lib.out"], cmd_bash = "bash $(location run.sh) lib 2 $@ 0 $(location lib.txt)")
directory("checks-e2e/tuist_common", e2e_tuist_common_targets)

def e2e_mldsa_targets():
    genrule(name = "nif", srcs = ['nif.txt', 'run.sh', 'checks-e2e/tools/mise'], outs = ["nif.out"], cmd_bash = "bash $(location run.sh) nif 2 $@ 0 $(location nif.txt)")
directory("checks-e2e/mldsa", e2e_mldsa_targets)

def e2e_server_targets():
    genrule(name = "deps", srcs = ['deps.txt', 'run.sh', 'checks-e2e/tools/mise'], outs = ["deps.out"], cmd_bash = "bash $(location run.sh) deps 3 $@ 0 $(location deps.txt)")
    genrule(name = "format", srcs = ['format.txt', 'run.sh', 'checks-e2e/server/deps'], outs = ["format.out"], cmd_bash = "bash $(location run.sh) format 2 $@ 0 $(location format.txt)")
    genrule(name = "assets", srcs = ['assets.txt', 'run.sh', 'checks-e2e/noora/js', 'checks-e2e/noora/tokens'], outs = ["assets.out"], cmd_bash = "bash $(location run.sh) assets 6 $@ 0 $(location assets.txt)")
    genrule(name = "compile", srcs = ['compile.txt', 'run.sh', 'checks-e2e/server/deps', 'checks-e2e/proto/events', 'checks-e2e/proto/cache', 'checks-e2e/noora/lib', 'checks-e2e/mldsa/nif', 'checks-e2e/tuist_common/lib'], outs = ["compile.out"], cmd_bash = "bash $(location run.sh) compile 9 $@ 0 $(location compile.txt)")
    genrule(name = "credo", srcs = ['credo.txt', 'run.sh', 'checks-e2e/server/compile'], outs = ["credo.out"], cmd_bash = "bash $(location run.sh) credo 5 $@ 0 $(location credo.txt)")
    genrule(name = "unit", srcs = ['unit.txt', 'run.sh', 'checks-e2e/server/compile'], outs = ["unit.out"], cmd_bash = "bash $(location run.sh) unit 12 $@ 0 $(location unit.txt)")
    genrule(name = "boundary", srcs = ['boundary.txt', 'run.sh', 'checks-e2e/server/compile'], outs = ["boundary.out"], cmd_bash = "bash $(location run.sh) boundary 4 $@ 0 $(location boundary.txt)")
    genrule(name = "docs", srcs = ['docs.txt', 'run.sh', 'checks-e2e/server/compile'], outs = ["docs.out"], cmd_bash = "bash $(location run.sh) docs 4 $@ 0 $(location docs.txt)")
    genrule(name = "live", srcs = ['live.txt', 'run.sh', 'checks-e2e/server/compile', 'checks-e2e/server/assets'], outs = ["live.out"], cmd_bash = "bash $(location run.sh) live 13 $@ 0 $(location live.txt)")
directory("checks-e2e/server", e2e_server_targets)

def e2e_kura_targets():
    genrule(name = "proto", srcs = ['proto.txt', 'run.sh', 'checks-e2e/proto/cache'], outs = ["proto.out"], cmd_bash = "bash $(location run.sh) proto 2 $@ 0 $(location proto.txt)")
    genrule(name = "build", srcs = ['build.txt', 'run.sh', 'checks-e2e/kura/proto'], outs = ["build.out"], cmd_bash = "bash $(location run.sh) build 8 $@ 0 $(location build.txt)")
    genrule(name = "test", srcs = ['test.txt', 'run.sh', 'checks-e2e/kura/build'], outs = ["test.out"], cmd_bash = "bash $(location run.sh) test 6 $@ 0 $(location test.txt)")
directory("checks-e2e/kura", e2e_kura_targets)

def e2e_checks_targets():
    genrule(name = "lint", srcs = ['lint.txt', 'run.sh', 'checks-e2e/server/format', 'checks-e2e/server/credo', 'checks-e2e/server/boundary'], outs = ["lint.out"], cmd_bash = "bash $(location run.sh) lint 1 $@ 0 $(location lint.txt)")
    genrule(name = "tests", srcs = ['tests.txt', 'run.sh', 'checks-e2e/server/unit', 'checks-e2e/server/live', 'checks-e2e/kura/test'], outs = ["tests.out"], cmd_bash = "bash $(location run.sh) tests 1 $@ 0 $(location tests.txt)")
    genrule(name = "all", srcs = ['all.txt', 'run.sh', 'checks-e2e/checks/lint', 'checks-e2e/checks/tests', 'checks-e2e/server/docs'], outs = ["all.out"], cmd_bash = "bash $(location run.sh) all 1 $@ 0 $(location all.txt)")
directory("checks-e2e/checks", e2e_checks_targets)

# Started through the API, to test Checks on staging.
trigger(
    id = "e2e",
    on = {"event": "manual", "refs": ["refs/heads/checks-e2e", "refs/heads/checks-e2e-failing"]},
    invoke = [{"target": "checks-e2e/checks/all", "verb": "build", "configuration": LINUX}],
)

trigger(
    id = "e2e-pull-request",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/checks-e2e"]},
    invoke = [{"target": "checks-e2e/checks/all", "verb": "build", "configuration": LINUX}],
)
