"""Live checks against a real Tuist server, on Linux and macOS sandboxes.

Needs `TUIST_TOKEN` (an account token with `account:sandboxes:write`),
`TUIST_ACCOUNT_HANDLE` and optionally `TUIST_URL`. Set
`TUIST_SANDBOX_IDS=<linux id>,<darwin id>` to reuse running sandboxes
instead of creating (and deleting) new ones.
"""

from __future__ import annotations

import os

import pytest

from langchain_tuist import TuistSandbox

pytestmark = pytest.mark.skipif(not os.environ.get("TUIST_TOKEN"), reason="needs TUIST_TOKEN")

_REUSE = dict(zip(("linux", "darwin"), filter(None, os.environ.get("TUIST_SANDBOX_IDS", "").split(","))))


@pytest.fixture(scope="module", params=["linux", "darwin"])
def sandbox(request):
    platform = request.param
    if platform in _REUSE:
        yield TuistSandbox.connect(_REUSE[platform])
        return
    backend = TuistSandbox.create(platform=platform, lifetime_seconds=1800)
    try:
        yield backend
    finally:
        backend.kill()


@pytest.fixture
def root(sandbox):
    path = f"/tmp/deepagents-live-{os.getpid()}"
    sandbox.execute(f"rm -rf {path}")
    return path


def test_execute_combines_output_and_keeps_exit_code(sandbox):
    result = sandbox.execute("echo out; echo err >&2; exit 3")
    assert result.exit_code == 3
    assert result.output == "out\nerr\n"


def test_execute_times_out(sandbox):
    result = sandbox.execute("sleep 30", timeout=2)
    assert result.exit_code == 124


def test_execute_streams_a_command_longer_than_one_start_wait(sandbox):
    # The start request waits 10 s; the rest comes from the log stream.
    result = sandbox.execute("for i in 1 2 3; do echo $i; sleep 6; done")
    assert result.exit_code == 0
    assert result.output.split() == ["1", "2", "3"]


def test_execute_runs_a_script_over_the_argument_limit(sandbox):
    # 200 KiB of script, above the 128 KiB a single environment string holds.
    lines = "\n".join(f": {'x' * 100}" for _ in range(2000))
    result = sandbox.execute(f"{lines}\necho done; exit 7")
    assert (result.output.strip(), result.exit_code) == ("done", 7)


def test_upload_and_download_round_trip_binary(sandbox, root):
    payload = bytes(range(256)) * 4096  # 1 MiB, every byte value
    up = sandbox.upload_files([(f"{root}/nested/blob.bin", payload), ("relative.txt", b"x")])
    assert [r.error for r in up] == [None, "invalid_path"]
    down = sandbox.download_files([f"{root}/nested/blob.bin", f"{root}/missing", root])
    assert down[0].content == payload
    assert [r.error for r in down[1:]] == ["file_not_found", "is_directory"]


def test_file_tools(sandbox, root):
    assert sandbox.write(f"{root}/src/app.py", "def main():\n    return 'hello'\n").error is None
    assert sandbox.write(f"{root}/src/b.txt", "hello\n").error is None

    read = sandbox.read(f"{root}/src/app.py", offset=1, limit=1)
    assert read.error is None and "return 'hello'" in read.file_data["content"]

    edit = sandbox.edit(f"{root}/src/app.py", "'hello'", "'bye'")
    assert (edit.error, edit.occurrences) == (None, 1)
    assert sandbox.download_files([f"{root}/src/app.py"])[0].content == b"def main():\n    return 'bye'\n"

    # Over Deep Agents' inline edit budget, so it uploads both strings.
    big_old = "a" * 30_000
    sandbox.write(f"{root}/big.txt", f"start {big_old} end")
    assert sandbox.edit(f"{root}/big.txt", big_old, "b" * 30_000).error is None

    entries = sandbox.ls(f"{root}/src").entries
    assert sorted(e["path"] for e in entries) == [f"{root}/src/app.py", f"{root}/src/b.txt"]

    matches = sandbox.grep("bye", path=root).matches
    assert [(m["path"], m["line"]) for m in matches] == [(f"{root}/src/app.py", 2)]
    assert [m["path"] for m in sandbox.grep("hello", path=root, glob="*.txt").matches] == [f"{root}/src/b.txt"]

    globbed = sandbox.glob("**/*.py", path=root).matches
    assert [m["path"] for m in globbed] == [f"{root}/src/app.py"]

    assert sandbox.delete(f"{root}/src/b.txt").error is None
    assert sandbox.delete(f"{root}/src/b.txt").error is not None


def test_capture_offload_keeps_large_output_in_the_sandbox(sandbox, root):
    result = sandbox.execute_with_offload(
        "seq 1 100000; exit 5", f"{root}/out.log", max_inline_bytes=10_000
    )
    assert result.offloaded and result.response.exit_code == 5
    assert sandbox.execute(f"wc -l < {root}/out.log").output.strip() == "100000"


def test_offload_to_deep_agents_artifact_path_reads_back(sandbox):
    # The path FilesystemMiddleware uses. macOS's `/` is read-only, so it must
    # still be writable there and readable through `read` and `download_files`.
    path = f"/large_tool_results/live-{os.getpid()}"
    result = sandbox.execute_with_offload("echo small; exit 4", path, max_inline_bytes=10_000)
    assert (result.response.output, result.response.exit_code) == ("small\n", 4)
    result = sandbox.execute_with_offload("seq 1 5000", path, max_inline_bytes=1_000)
    assert result.offloaded
    read = sandbox.read(path, offset=4999, limit=1)
    assert read.error is None and "5000" in read.file_data["content"]
    assert any(e["path"].endswith(path) for e in sandbox.ls("/large_tool_results").entries)
    assert [m["line"] for m in sandbox.grep("4321", path="/large_tool_results").matches if m["path"].endswith(path)] == [4321]
    assert sandbox.upload_files([(f"/conversation_history/live-{os.getpid()}.md", b"hi")])[0].error is None
    assert sandbox.download_files([f"/conversation_history/live-{os.getpid()}.md"])[0].content == b"hi"


def test_pause_is_idempotent_and_the_next_command_resumes(sandbox):
    # The server also pauses idle sandboxes on its own, so a second pause
    # (or one racing the server's) answers with the paused record.
    assert sandbox.pause()["state"] in ("paused", "archived")
    assert sandbox.pause()["state"] in ("paused", "archived")
    assert sandbox.execute("echo back").output == "back\n"
