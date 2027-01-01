# Tuist's own workflows (server/priv/docs/en/guides/features/workflows.md).
# Atlas and Luft still build with the Struo release and
# the struo.toml they pin, which ignore this file.
infrastructure(name = "tuist", kind = "tuist", account = "tuist", project = "tuist")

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
