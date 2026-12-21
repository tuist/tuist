"""Runs the sandbox-side kernel and client with the local Python, as the sandbox does."""

import json
import os
import subprocess
import sys
import tempfile
import time

import pytest

from tuist_smolagents._executor import _CLIENT_SOURCE, _KERNEL_SOURCE


@pytest.fixture
def run():
    socket_path = os.path.join(tempfile.mkdtemp(), "kernel.sock")
    kernel = subprocess.Popen(
        [sys.executable, "-u", "-c", _KERNEL_SOURCE, socket_path],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )

    def run(code):
        client = subprocess.run(
            [sys.executable, "-c", _CLIENT_SOURCE, socket_path],
            env={**os.environ, "SMOLAGENTS_CODE": code},
            capture_output=True,
            timeout=20,
        )
        assert client.returncode == 0, client.stderr
        return json.loads(client.stdout)

    yield run
    kernel.kill()


def test_keeps_variables_between_snippets(run):
    run("a = 2")
    assert run("a + 1")["output"] == "3"


def test_captures_output_of_child_processes(run):
    result = run(
        "import os, subprocess\n"
        "print('from python')\n"
        "subprocess.run(['sh', '-c', 'echo from child; echo child error >&2'])\n"
        "os.system('echo from system')"
    )
    assert result["logs"].splitlines() == ["from python", "from child", "child error", "from system"]
    # The next snippet's logs hold only its own output.
    assert run("print('next')")["logs"] == "next\n"


@pytest.mark.skipif(sys.platform == "win32", reason="needs fork")
def test_answers_while_forked_workers_hold_the_connection(run):
    start = time.monotonic()
    result = run("import multiprocessing as mp\npool = mp.get_context('fork').Pool(2)\npool.map(str, [1, 2])")
    assert result["output"] == "['1', '2']"
    assert time.monotonic() - start < 10
    run("pool.terminate()")


def test_reports_errors_with_the_snippets_lines(run):
    error = run("def f():\n    return 1 / 0\nf()")["error"]
    assert error["name"] == "ZeroDivisionError"
    assert "return 1 / 0" in error["traceback"]
    assert "kernel" not in error["traceback"]
