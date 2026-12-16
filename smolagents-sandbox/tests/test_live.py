"""Runs the executor against real Tuist sandboxes. Needs TUIST_TOKEN and TUIST_ACCOUNT_HANDLE;
TUIST_PLATFORM picks linux (default) or darwin."""

import io
import os
from textwrap import dedent

import PIL.Image
import pytest
from rich.console import Console
from smolagents.default_tools import FinalAnswerTool
from smolagents.monitoring import AgentLogger, LogLevel
from smolagents.utils import AgentError

from tuist_smolagents import TuistExecutor


pytestmark = [
    pytest.mark.live,
    pytest.mark.skipif(not os.getenv("TUIST_TOKEN"), reason="needs TUIST_TOKEN and TUIST_ACCOUNT_HANDLE"),
]


@pytest.fixture(scope="module")
def executor():
    platform = os.getenv("TUIST_PLATFORM", "linux")
    executor = TuistExecutor(
        additional_imports=["pillow", "numpy", "subprocess"],
        logger=AgentLogger(LogLevel.INFO, Console(force_terminal=False, file=io.StringIO())),
        platform=platform,
        create_kwargs={"lifetime_seconds": 1800, **({"workspace_gb": 5} if platform == "linux" else {})},
    )
    executor.send_tools({"final_answer": FinalAnswerTool()})
    yield executor
    executor.delete()
    assert executor.sandbox_id is None


def test_state_persists(executor):
    executor("import numpy as np; a = 2")
    assert "1.41421" in executor("print(np.sqrt(a))").logs


def test_variables_are_sent(executor):
    executor.send_variables({"greeting": "hi", "n": 3})
    assert executor("greeting * n").output == "'hihihi'"


def test_final_answer(executor):
    output = executor('final_answer("""This is\na multiline\nfinal answer""")')
    assert output.is_final_answer is True
    assert output.output == "This is\na multiline\nfinal answer"


def test_image_final_answer(executor):
    code = dedent("""
        from PIL import Image
        final_answer(Image.new("RGB", (10, 10), (255, 0, 0)))
    """)
    assert isinstance(executor(code).output, PIL.Image.Image)


def test_syntax_error(executor):
    with pytest.raises(AgentError, match="SyntaxError"):
        executor('print("Missing Parenthesis')


def test_child_process_output(executor):
    logs = executor("import subprocess\nsubprocess.run(['uname', '-s'])").logs
    assert logs.strip() in ("Linux", "Darwin")


def test_forked_pool(executor):
    output = executor("import multiprocessing as mp\npool = mp.get_context('fork').Pool(2)\npool.map(str, [1, 2])")
    assert output.output == "['1', '2']"
    executor("pool.terminate()")


def test_large_input_and_output(executor):
    assert executor("s = '" + "z" * 200_000 + "'\nlen(s)").output == "200000"
    assert len(executor("print('y' * 3_000_000)").logs) == 3_000_001


def test_command_longer_than_the_wait(executor):
    assert executor("import time; time.sleep(15); 'slept'").output == "'slept'"
