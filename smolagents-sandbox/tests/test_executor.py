import json
from unittest.mock import MagicMock, patch

import pytest
from requests.exceptions import ChunkedEncodingError
from smolagents.utils import AgentError

from tuist_smolagents import TuistExecutor


def _response(status_code=200, payload=None, lines=None, fail_after=None):
    response = MagicMock()
    response.status_code = status_code
    response.ok = status_code < 400
    response.json.return_value = payload or {}
    response.text = json.dumps(payload or {})
    response.headers = {}

    def iter_lines():
        for line in lines or []:
            yield json.dumps(line).encode()
        if fail_after:
            raise fail_after

    response.iter_lines.side_effect = iter_lines
    return response


def _command(stdout="", exit_code=0, complete=True):
    return {
        "id": "command-id",
        "status": "exited" if complete else "running",
        "exit_code": exit_code if complete else None,
        "stdout": stdout,
        "stderr": "",
        "stdout_offset": len(stdout),
        "stderr_offset": 0,
        "complete": complete,
    }


def _result(**fields):
    return _response(202, _command(json.dumps({"logs": "", "output": None, "error": None, **fields})))


@pytest.fixture
def session():
    with patch("requests.Session") as session_class:
        session = session_class.return_value
        session.headers = {}
        session.post.return_value = _response(201, {"id": "sandbox-id"})
        session.delete.return_value = _response(204)
        session.request.return_value = _response(202, _command())
        yield session


def _executor(**kwargs):
    return TuistExecutor(logger=MagicMock(), token="token", account_handle="acme", **kwargs)


def test_requires_credentials(monkeypatch):
    monkeypatch.delenv("TUIST_TOKEN", raising=False)
    monkeypatch.delenv("TUIST_ACCOUNT_HANDLE", raising=False)
    with pytest.raises(ValueError, match="TUIST_TOKEN"):
        TuistExecutor(logger=MagicMock())


def test_creates_sandbox_and_starts_kernel(session):
    executor = _executor(platform="darwin", url="https://tuist.example/", create_kwargs={"lifetime_seconds": 600})

    assert executor.sandbox_id == "sandbox-id"
    assert session.headers["Authorization"] == "Bearer token"
    url = session.post.call_args.args[0]
    assert url == "https://tuist.example/api/accounts/acme/sandboxes"
    assert session.post.call_args.kwargs["json"] == {"platform": "darwin", "lifetime_seconds": 600}
    kernel_start = session.request.call_args_list[1]
    assert kernel_start.args[1] == f"{url}/sandbox-id/commands"
    assert "SMOLAGENTS_KERNEL" in kernel_start.kwargs["json"]["env"]


def test_retries_create_while_fleet_is_busy(session):
    busy = _response(503, {"code": "fleet_busy"})
    busy.headers = {"retry-after": "0"}
    session.post.side_effect = [busy, _response(201, {"id": "sandbox-id"})]

    with patch("time.sleep"):
        executor = _executor()

    assert executor.sandbox_id == "sandbox-id"
    assert session.post.call_count == 2


def test_returns_output_and_final_answer(session):
    executor = _executor()
    session.request.return_value = _result(logs="hi\n", output="3")
    code_output = executor.run_code_raise_errors("print('hi'); 1 + 2")
    assert (code_output.output, code_output.logs, code_output.is_final_answer) == ("3", "hi\n", False)
    assert session.request.call_args.kwargs["json"]["env"]["SMOLAGENTS_CODE"] == "print('hi'); 1 + 2"

    final = {"name": "FinalAnswerException", "value": 'safe:{"k": [1, 2]}', "traceback": ""}
    session.request.return_value = _result(error=final)
    code_output = executor.run_code_raise_errors("final_answer({'k': [1, 2]})")
    assert code_output.is_final_answer is True
    assert code_output.output == {"k": [1, 2]}


def test_raises_agent_error(session):
    executor = _executor()
    session.request.return_value = _result(
        error={"name": "ZeroDivisionError", "value": "division by zero", "traceback": "Traceback ..."}
    )
    with pytest.raises(AgentError, match="ZeroDivisionError"):
        executor.run_code_raise_errors("1 / 0")


def test_resumes_a_log_stream_that_drops(session):
    executor = _executor()
    answer = json.dumps({"logs": "", "output": "'done'", "error": None})
    session.request.side_effect = [
        _response(202, _command(answer[:10], complete=False)),
        _response(
            200,
            lines=[{"type": "stdout", "data": answer[10:20], "offset": 20}],
            fail_after=ChunkedEncodingError("connection dropped"),
        ),
        _response(
            200,
            lines=[
                {"type": "stdout", "data": answer[20:], "offset": len(answer)},
                {"type": "exit", "status": "exited", "exit_code": 0},
            ],
        ),
    ]
    with patch("time.sleep"):
        assert executor.run_code_raise_errors("slow()").output == "'done'"
    first, second = session.request.call_args_list[-2:]
    assert first.kwargs["params"] == {"stdout_offset": 10, "stderr_offset": 0}
    assert second.kwargs["params"] == {"stdout_offset": 20, "stderr_offset": 0}


def test_large_code_goes_through_a_file(session):
    executor = _executor()
    session.request.side_effect = [_response(200), _result()]
    executor.run_code_raise_errors("x = '" + "a" * 100_000 + "'")
    upload, command = session.request.call_args_list[-2:]
    assert upload.args[0] == "PUT"
    assert upload.kwargs["params"]["path"] == command.kwargs["json"]["env"]["SMOLAGENTS_CODE_FILE"]
    assert "SMOLAGENTS_CODE" not in command.kwargs["json"]["env"]


def test_install_skips_standard_library_modules(session):
    executor = _executor()
    executor.install_packages(["subprocess", "numpy", "os.path"])
    script = session.request.call_args.kwargs["json"]["args"][1]
    assert script.endswith("pip install --disable-pip-version-check -q numpy")


def test_install_uses_the_top_level_package_of_authorized_import_patterns(session):
    executor = _executor()
    executor.install_packages(["numpy.*", "matplotlib.pyplot", "numpy", "*"])
    script = session.request.call_args.kwargs["json"]["args"][1]
    assert script.endswith("pip install --disable-pip-version-check -q numpy matplotlib")


def test_cleanup_deletes_sandbox_once(session):
    executor = _executor()
    executor.cleanup()
    executor.cleanup()
    session.delete.assert_called_once()
    assert session.delete.call_args.args[0].endswith("/sandboxes/sandbox-id")
