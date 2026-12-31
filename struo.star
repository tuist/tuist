# Tuist's own checks (server/priv/docs/en/guides/features/checks.md).
# Atlas and Luft still build with the Struo release and
# the struo.toml they pin, which ignore this file.
infrastructure(name = "tuist", kind = "tuist", account = "tuist", project = "tuist")

use_infrastructure(cache = {"provider": "tuist"})

LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}
MACOS = {"os": "macos", "arch": "aarch64", "tokens": []}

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

# A real build on Linux and macOS: two of our Mix projects, step by step.
genrule(
    name = "toolchain",
    srcs = ["mise.toml", "checks-real.sh", "sandbox/checks-prepare", ".github/actions/mise/action.yml"],
    outs = ["toolchain.out"],
    cmd_bash = "bash checks-real.sh toolchain install $@",
)

def mix_step(project, step, needs):
    genrule(
        name = step,
        srcs = glob(["lib/**", "test/**", "c_src/**", "credo/**", "config/**"]) + ["mix.exs", "mix.lock", ".formatter.exs"],
        tools = needs,
        outs = [step + ".out"],
        cmd_bash = "bash checks-real.sh " + project + " " + step + " $@",
    )

def real_mldsa():
    mix_step("mldsa", "deps", ["toolchain"])
    mix_step("mldsa", "format", ["mldsa/deps"])
    mix_step("mldsa", "compile", ["mldsa/deps"])
    mix_step("mldsa", "test", ["mldsa/compile"])

directory("mldsa", real_mldsa)

def real_tuist_common():
    mix_step("tuist_common", "deps", ["toolchain"])
    mix_step("tuist_common", "format", ["tuist_common/deps"])
    mix_step("tuist_common", "compile", ["tuist_common/deps"])
    mix_step("tuist_common", "test", ["tuist_common/compile"])

directory("tuist_common", real_tuist_common)

genrule(
    name = "real",
    tools = [
        "mldsa/format", "mldsa/test",
        "tuist_common/format", "tuist_common/test",
    ],
    outs = ["real.out"],
    cmd_bash = "echo 'mldsa and tuist_common pass' | tee $@",
)

trigger(
    id = "real",
    on = {"event": "manual", "refs": ["refs/heads/checks-linux-macos"]},
    invoke = [{"target": "real", "verb": "build", "configuration": system} for system in [LINUX, MACOS]],
)
